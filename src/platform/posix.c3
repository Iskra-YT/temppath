// POSIX implementation: Linux, FreeBSD, macOS.
module temppath::platform;

import libc;
import std::io;
import std::io::file;
import std::io::path;
import std::os::posix;
import temppath::err;

extern fn CInt posix_open(ZString path, CInt flags, CInt mode) @cname("open") @feat(!WIN32);
extern fn CInt posix_link(ZString oldpath, ZString newpath) @cname("link") @feat(!WIN32);
extern fn CInt posix_symlink(ZString target, ZString linkpath) @cname("symlink") @feat(!WIN32);
extern fn sz posix_readlink(ZString pathname, char* buf, int bufsize) @cname("readlink") @feat(!WIN32);
extern fn CInt flock(CInt fd, CInt operation) @feat(!WIN32);

const CInt O_WRONLY = 1;
const CInt O_CREAT = 0o100;
const CInt O_EXCL = 0o200;
const CInt O_RDWR = 2;
const CInt LOCK_EX = 2;
const CInt LOCK_UN = 8;
const CInt X_OK = 1;

CInt lock_fd = -1;

fn bool is_executable(String target_path) @feat(!WIN32) => @pool()
{
	if (!path::is_file((Path)target_path)) return false;
	return posix::access(target_path.zstr_tcopy(), X_OK) == 0;
}

// O_EXCL + 0600 prevents following a pre-existing symlink at the temp path.
fn void? atomic_write(Allocator allocator, String dest_path, String contents) @feat(!WIN32) => @pool()
{
	String tmp = string::format(allocator, "%s.tmp.%d", dest_path, posix::getpid());
	CInt fd = posix_open(tmp.zstr_tcopy(), O_WRONLY | O_CREAT | O_EXCL, 0o600);
	if (fd < 0) return err::IO_ERROR~;
	usz offset = 0;
	while (offset < contents.len)
	{
		sz written = libc::write((Fd)fd, contents.ptr + offset, contents.len - offset);
		if (written <= 0)
		{
			(void)libc::close(fd);
			(void)path::delete((Path)tmp);
			return err::IO_ERROR~;
		}
		offset += (usz)written;
	}
	if (libc::close(fd) != 0)
	{
		(void)path::delete((Path)tmp);
		return err::IO_ERROR~;
	}
	if (libc::rename(tmp.zstr_tcopy(), dest_path.zstr_tcopy()) != 0)
	{
		(void)path::delete((Path)tmp);
		return err::IO_ERROR~;
	}
}

fn void? acquire_lock(String dir) @feat(!WIN32) => @pool()
{
	if (lock_fd >= 0) return;
	String lock_path = lock_file(tmem);
	CInt fd = posix_open(lock_path.zstr_tcopy(), O_CREAT | O_RDWR, 0o600);
	if (fd < 0) return err::LOCK_FAILED~;
	if (flock(fd, LOCK_EX) != 0)
	{
		libc::close(fd);
		return err::LOCK_FAILED~;
	}
	lock_fd = fd;
}

fn void release_lock() @feat(!WIN32)
{
	if (lock_fd >= 0)
	{
		(void)flock(lock_fd, LOCK_UN);
		(void)libc::close(lock_fd);
		lock_fd = -1;
	}
}

fn void? create_hardlink(Path new_path, Path old_path) @feat(!WIN32) => @pool()
{
	if (posix_link(((String)old_path).zstr_tcopy(), ((String)new_path).zstr_tcopy()) != 0)
	{
		switch (libc::errno())
		{
			case libc::Errno.EEXIST: return io::ALREADY_EXISTS~;
			case libc::Errno.ENOENT: return io::FILE_NOT_FOUND~;
			case libc::Errno.EACCES: case libc::Errno.EPERM: case libc::Errno.EROFS: return io::NO_PERMISSION~;
			case libc::Errno.EXDEV: return io::UNSUPPORTED_OPERATION~;
			default: return io::GENERAL_ERROR~;
		}
	}
}

fn bool same_file(Path a, Path b) @feat(!WIN32) => @pool()
{
	Stat sa;
	Stat sb;
	if (libc::lstat(((String)a).zstr_tcopy(), &sa) != 0) return false;
	if (libc::lstat(((String)b).zstr_tcopy(), &sb) != 0) return false;
	return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino;
}

fn void? make_symlink(String target, String link_path) @feat(!WIN32) => @pool()
{
	if (posix_symlink(target.zstr_tcopy(), link_path.zstr_tcopy()) != 0)
	{
		switch (libc::errno())
		{
			case libc::Errno.EEXIST: return io::ALREADY_EXISTS~;
			case libc::Errno.EACCES:
			case libc::Errno.EPERM:
			case libc::Errno.EROFS: return io::NO_PERMISSION~;
			case libc::Errno.ENOENT: return io::FILE_NOT_FOUND~;
			default: return io::GENERAL_ERROR~;
		}
	}
}

fn String? read_link(Allocator allocator, String link_path) @feat(!WIN32) => @pool()
{
	char[4096] buf;
	sz n = posix_readlink(link_path.zstr_tcopy(), &buf[0], (int)buf.len);
	if (n < 0)
	{
		CInt e = libc::errno();
		if (e == libc::Errno.EINVAL) return io::FILE_NOT_VALID~;
		if (e == libc::Errno.ENOENT) return io::FILE_NOT_FOUND~;
		return io::GENERAL_ERROR~;
	}
	if ((usz)n >= buf.len) return io::NAME_TOO_LONG~;
	return ((String)buf[:(usz)n]).copy(allocator);
}

