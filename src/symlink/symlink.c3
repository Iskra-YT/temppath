// Safe creation/removal of managed symlinks inside the shared root.
module temppath::symlink;

import std::io;
import std::io::path;
import temppath::err;
import temppath::platform;

fn String? link_path(Allocator allocator, String root, String name)
{
	if (!platform::is_valid_link_name(name)) return err::INVALID_NAME~;
	return platform::join(allocator, root, name);
}

fn String? read_target(Allocator allocator, String root, String name)
{
	String p = link_path(allocator, root, name)!;
	String? target = path::readlink(allocator, (Path)p);
	if (catch e = target)
	{
		if (e == io::FILE_NOT_VALID) return err::NOT_A_SYMLINK~;
		if (e == io::FILE_NOT_FOUND) return err::NOT_FOUND~;
		return err::IO_ERROR~;
	}
	return target;
}

// Never overwrites anything: symlink() fails if the entry already exists.
fn void? create(String root, String name, String target) => @pool()
{
	String p = link_path(tmem, root, name)!;
	if (path::exists((Path)p) || path::is_link((Path)p)) return err::ALREADY_EXISTS~;
	if (catch e = path::symlink(target, (Path)p))
	{
		if (e == io::ALREADY_EXISTS) return err::ALREADY_EXISTS~;
		if (e == io::NO_PERMISSION) return err::SYMLINK_PERMISSION~;
		return err::IO_ERROR~;
	}
}

// Removes a link only if it is a symlink whose stored target matches the
// recorded target. Regular files and unmanaged symlinks are never touched.
fn void? remove_managed(String root, String name, String expected_target) => @pool()
{
	String p = link_path(tmem, root, name)!;
	if (!path::is_link((Path)p))
	{
		if (path::exists((Path)p)) return err::NOT_A_SYMLINK~;
		return err::NOT_FOUND~;
	}
	String? actual = path::readlink(tmem, (Path)p);
	if (catch e = actual)
	{
		if (e == io::FILE_NOT_FOUND) return err::NOT_FOUND~;
		return err::IO_ERROR~;
	}
	if (!targets_equal(actual, expected_target)) return err::TARGET_MISMATCH~;
	if (catch path::delete((Path)p)) return err::IO_ERROR~;
}

fn bool targets_equal(String a, String b)
{
	$if env::WIN32:
		return a.replace(tmem, "/", "\\").compare_to_ignore_case(b.replace(tmem, "/", "\\")) == 0;
	$else
		return a == b;
	$endif
}
