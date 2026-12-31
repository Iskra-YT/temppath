// Windows implementation: native Win32 APIs, no POSIX assumptions.
module temppath::platform;

import std::io;
import std::io::file;
import std::io::path;
import std::os::env;
import std::os::win32;
import temppath::err;

extern fn Win32_HANDLE createMutexWin(void* attributes, Win32_BOOL initial_owner, WString name) @cname("CreateMutexW") @feat(WIN32);
extern fn bool releaseMutex(Win32_HANDLE handle) @cname("ReleaseMutex") @feat(WIN32);
extern fn bool moveFileExW(WString existing, WString new_name, Win32_DWORD flags) @cname("MoveFileExW") @feat(WIN32);

const Win32_DWORD MOVEFILE_REPLACE_EXISTING = 1;
const Win32_DWORD WAIT_FAILED = 0xFFFFFFFF;

Win32_HANDLE lock_handle = null;

fn String? pathext(Allocator allocator) @feat(WIN32)
{
	String? ext = env::tget_var("PATHEXT");
	return ext ?? ".COM;.EXE;.BAT;.CMD".copy(allocator);
}

fn bool has_executable_extension(String target_path) @feat(WIN32) => @pool()
{
	String? ext = pathext(tmem);
	if (catch ext) return false;
	String lower_path = target_path.to_lower_tcopy();
	foreach (candidate : ext.tsplit(";", skip_empty: true))
	{
		String suffix = candidate.trim().to_lower_tcopy();
		if (suffix.len && lower_path.ends_with(suffix)) return true;
	}
	return false;
}

fn bool is_executable(String target_path) @feat(WIN32)
{
	if (!path::is_file((Path)target_path)) return false;
	return has_executable_extension(target_path);
}

fn void? atomic_write(Allocator allocator, String dest_path, String contents) @feat(WIN32) => @pool()
{
	String tmp = string::format(tmem, "%s.tmp", dest_path);
	if (path::is_link((Path)tmp)) return err::IO_ERROR~;
	if (catch file::save(tmp, contents)) return err::IO_ERROR~;
	WString? tmp_w = tmp.to_temp_wstring();
	WString? dst_w = dest_path.to_temp_wstring();
	if (catch tmp_w) return err::IO_ERROR~;
	if (catch dst_w) return err::IO_ERROR~;
	if (!moveFileExW(tmp_w, dst_w, MOVEFILE_REPLACE_EXISTING))
	{
		(void)win32::deleteFileW(tmp.to_temp_wstring()!);
		return err::IO_ERROR~;
	}
}

// A per-root named mutex serializes temppath operations across processes.
// Windows releases abandoned mutexes automatically if a process crashes.
fn ulong hash_string(String s) @local @feat(WIN32)
{
	ulong h = 14695981039346656037UL;
	foreach (c : s)
	{
		h ^= (ulong)c;
		h *= 1099511628211UL;
	}
	return h;
}

fn void? acquire_lock(String dir) @feat(WIN32) => @pool()
{
	if (lock_handle != null) return;
	String name = string::format(tmem, "Local\\temppath-%x", hash_string(dir));
	WString? wname = name.to_temp_wstring();
	if (catch wname) return err::LOCK_FAILED~;
	Win32_HANDLE handle = createMutexWin(null, (Win32_BOOL)false, wname);
	if (handle == null) return err::LOCK_FAILED~;
	Win32_DWORD res = win32::waitForSingleObject(handle, win32::INFINITE);
	// WAIT_ABANDONED means the previous owner died; the mutex is still acquired.
	if (res == WAIT_FAILED)
	{
		(void)win32::closeHandle(handle);
		return err::LOCK_FAILED~;
	}
	lock_handle = handle;
}

fn void release_lock() @feat(WIN32)
{
	if (lock_handle != null)
	{
		(void)releaseMutex(lock_handle);
		(void)win32::closeHandle(lock_handle);
		lock_handle = null;
	}
}

extern fn bool createHardLinkW(WString new_file, WString existing_file, void* attrs) @cname("CreateHardLinkW") @feat(WIN32);
extern fn Win32_HANDLE createFileW(WString lpFileName, Win32_DWORD dwDesiredAccess, Win32_DWORD dwShareMode,
	Win32_LPSECURITY_ATTRIBUTES lpSecurityAttributes, Win32_DWORD dwCreationDisposition,
	Win32_DWORD dwFlagsAndAttributes, Win32_HANDLE hTemplateFile) @cname("CreateFileW") @feat(WIN32);

struct Win32ByHandleFileInformation @feat(WIN32)
{
	Win32_DWORD dwFileAttributes;
	Win32_FILETIME ftCreationTime;
	Win32_FILETIME ftLastAccessTime;
	Win32_FILETIME ftLastWriteTime;
	Win32_DWORD dwVolumeSerialNumber;
	Win32_DWORD nFileSizeHigh;
	Win32_DWORD nFileSizeLow;
	Win32_DWORD nNumberOfLinks;
	Win32_DWORD nFileIndexHigh;
	Win32_DWORD nFileIndexLow;
}

extern fn bool getFileInformationByHandle(Win32_HANDLE hFile, Win32ByHandleFileInformation* lpFileInformation) @cname("GetFileInformationByHandle") @feat(WIN32);

const Win32_DWORD FILE_SHARE_READ_WIN = 0x00000001;
const Win32_DWORD FILE_SHARE_WRITE_WIN = 0x00000002;
const Win32_DWORD FILE_SHARE_DELETE_WIN = 0x00000004;
const Win32_DWORD OPEN_EXISTING_WIN = 3;
const Win32_DWORD FILE_ATTRIBUTE_NORMAL_WIN = 0x80;
const Win32_HANDLE INVALID_HANDLE_VALUE_WIN = (Win32_HANDLE)(uptr)-1;

fn void? create_hardlink(Path new_path, Path old_path) @feat(WIN32) => @pool()
{
	WString? new_w = ((String)new_path).to_temp_wstring();
	WString? old_w = ((String)old_path).to_temp_wstring();
	if (catch new_w) return err::IO_ERROR~;
	if (catch old_w) return err::IO_ERROR~;
	if (createHardLinkW(new_w, old_w, null)) return;
	Win32_DWORD err_code = win32::getLastError();
	switch (err_code)
	{
		case win32::ERROR_ALREADY_EXISTS: return io::ALREADY_EXISTS~;
		case win32::ERROR_FILE_NOT_FOUND:
		case win32::ERROR_PATH_NOT_FOUND: return io::FILE_NOT_FOUND~;
		case win32::ERROR_ACCESS_DENIED: return io::NO_PERMISSION~;
		case win32::ERROR_NOT_SAME_DEVICE: return io::UNSUPPORTED_OPERATION~;
		default: return io::GENERAL_ERROR~;
	}
}

fn bool same_file(Path a, Path b) @feat(WIN32) => @pool()
{
	WString? aw = ((String)a).to_temp_wstring();
	WString? bw = ((String)b).to_temp_wstring();
	if (catch aw) return false;
	if (catch bw) return false;
	Win32_HANDLE ha = createFileW(aw, 0, FILE_SHARE_READ_WIN | FILE_SHARE_WRITE_WIN | FILE_SHARE_DELETE_WIN, null, OPEN_EXISTING_WIN, FILE_ATTRIBUTE_NORMAL_WIN, null);
	if (ha == INVALID_HANDLE_VALUE_WIN) return false;
	defer (void)win32::closeHandle(ha);
	Win32_HANDLE hb = createFileW(bw, 0, FILE_SHARE_READ_WIN | FILE_SHARE_WRITE_WIN | FILE_SHARE_DELETE_WIN, null, OPEN_EXISTING_WIN, FILE_ATTRIBUTE_NORMAL_WIN, null);
	if (hb == INVALID_HANDLE_VALUE_WIN) return false;
	defer (void)win32::closeHandle(hb);
	Win32ByHandleFileInformation ia;
	Win32ByHandleFileInformation ib;
	if (!getFileInformationByHandle(ha, &ia)) return false;
	if (!getFileInformationByHandle(hb, &ib)) return false;
	return ia.dwVolumeSerialNumber == ib.dwVolumeSerialNumber && ia.nFileIndexHigh == ib.nFileIndexHigh && ia.nFileIndexLow == ib.nFileIndexLow;
}


extern fn bool createSymbolicLinkW(WString lpSymlinkFileName, WString lpTargetFileName, Win32_DWORD dwFlags) @cname("CreateSymbolicLinkW") @feat(WIN32);
extern fn bool deviceIoControl(Win32_HANDLE hDevice, Win32_DWORD dwIoControlCode,
	void* lpInBuffer, Win32_DWORD nInBufferSize, void* lpOutBuffer, Win32_DWORD nOutBufferSize,
	Win32_DWORD* lpBytesReturned, void* lpOverlapped) @cname("DeviceIoControl") @feat(WIN32);

const Win32_DWORD SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE = 2;
const Win32_DWORD FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
const Win32_DWORD FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
const Win32_DWORD FSCTL_GET_REPARSE_POINT = 0x000900A8;
const Win32_DWORD IO_REPARSE_TAG_SYMLINK = 0xA000000C;

struct Win32ReparseDataBuffer @feat(WIN32)
{
	Win32_DWORD reparse_tag;
	ushort reparse_data_length;
	ushort reserved;
	ushort substitute_name_offset;
	ushort substitute_name_length;
	ushort print_name_offset;
	ushort print_name_length;
	Win32_DWORD flags;
	Win32_WCHAR[1] path_buffer;
}

fn void? make_symlink(String target, String link_path) @feat(WIN32) => @pool()
{
	WString? target_w = target.to_temp_wstring();
	WString? link_w = link_path.to_temp_wstring();
	if (catch target_w) return err::IO_ERROR~;
	if (catch link_w) return err::IO_ERROR~;
	if (createSymbolicLinkW(link_w, target_w, SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE)) return;
	Win32_DWORD code = win32::getLastError();
	if (code == win32::ERROR_INVALID_PARAMETER)
	{
		// Older Windows versions do not recognize the unprivileged flag.
		if (createSymbolicLinkW(link_w, target_w, 0)) return;
		code = win32::getLastError();
	}
	switch (code)
	{
		case win32::ERROR_ALREADY_EXISTS: return io::ALREADY_EXISTS~;
		case win32::ERROR_ACCESS_DENIED:
		case 0x0522: return io::NO_PERMISSION~; // ERROR_PRIVILEGE_NOT_HELD
		case win32::ERROR_FILE_NOT_FOUND:
		case win32::ERROR_PATH_NOT_FOUND: return io::FILE_NOT_FOUND~;
		default: return io::GENERAL_ERROR~;
	}
}

fn String? read_link(Allocator allocator, String link_path) @feat(WIN32) => @pool()
{
	WString? path_w = link_path.to_temp_wstring();
	if (catch path_w) return err::IO_ERROR~;
	Win32_HANDLE h = createFileW(path_w, 0, FILE_SHARE_READ_WIN | FILE_SHARE_WRITE_WIN | FILE_SHARE_DELETE_WIN,
		null, OPEN_EXISTING_WIN, FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS, null);
	if (h == INVALID_HANDLE_VALUE_WIN)
	{
		Win32_DWORD code = win32::getLastError();
		if (code == win32::ERROR_FILE_NOT_FOUND) return io::FILE_NOT_FOUND~;
		return io::FILE_NOT_VALID~;
	}
	defer (void)win32::closeHandle(h);
	char[16 * 1024] raw;
	Win32_DWORD returned = 0;
	if (!deviceIoControl(h, FSCTL_GET_REPARSE_POINT, null, 0, &raw[0], (Win32_DWORD)raw.len, &returned, null))
	{
		return io::FILE_NOT_VALID~;
	}
	if (returned < 20)
	{
		return io::FILE_NOT_VALID~;
	}
	Win32ReparseDataBuffer* data = (Win32ReparseDataBuffer*)&raw[0];
	if (data.reparse_tag != IO_REPARSE_TAG_SYMLINK) return io::FILE_NOT_VALID~;
	Win32_WCHAR* name_ptr = (Win32_WCHAR*)(((char*)&data.path_buffer[0])
		+ data.substitute_name_offset);
	usz name_len = (usz)data.substitute_name_length / 2;
	WString target_w = (WString)name_ptr[:name_len];
	String? target = string::tfrom_wstring(target_w);
	if (catch target) return io::GENERAL_ERROR~;
	// Kernel reparse paths are often prefixed with "\\?\" or "\??\".
	if (target.starts_with("\\\\?\\"))
	{
		target = target[4..];
	}
	else if (target.starts_with("\\??\\"))
	{
		target = target[4..];
	}
	return target.copy(allocator);
}
