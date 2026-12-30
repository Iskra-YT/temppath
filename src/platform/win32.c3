// Windows implementation: native Win32 APIs, no POSIX assumptions.
module temppath::platform;

import std::io;
import std::io::file;
import std::io::path;
import std::os::env;
import std::os::win32;
import temppath::err;

extern fn Win32_HANDLE createMutexWin(void* attributes, Win32_BOOL initial_owner, WString name) @cname("CreateMutexW") @feat(WIN32);
extern fn Win32_BOOL releaseMutex(Win32_HANDLE handle) @cname("ReleaseMutex") @feat(WIN32);
extern fn Win32_BOOL moveFileExW(WString existing, WString new_name, Win32_DWORD flags) @cname("MoveFileExW") @feat(WIN32);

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

extern fn Win32_BOOL createHardLinkW(WString new_file, WString existing_file, void* attrs) @cname("CreateHardLinkW") @feat(WIN32);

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
	Win32_HANDLE ha = win32::createFileW(aw, 0, win32::FILE_SHARE_READ | win32::FILE_SHARE_WRITE | win32::FILE_SHARE_DELETE, null, win32::OPEN_EXISTING, win32::FILE_ATTRIBUTE_NORMAL, null);
	if (ha == win32::INVALID_HANDLE_VALUE) return false;
	defer (void)win32::closeHandle(ha);
	Win32_HANDLE hb = win32::createFileW(bw, 0, win32::FILE_SHARE_READ | win32::FILE_SHARE_WRITE | win32::FILE_SHARE_DELETE, null, win32::OPEN_EXISTING, win32::FILE_ATTRIBUTE_NORMAL, null);
	if (hb == win32::INVALID_HANDLE_VALUE) return false;
	defer (void)win32::closeHandle(hb);
	Win32_BY_HANDLE_FILE_INFORMATION ia;
	Win32_BY_HANDLE_FILE_INFORMATION ib;
	if (!win32::getFileInformationByHandle(ha, &ia)) return false;
	if (!win32::getFileInformationByHandle(hb, &ib)) return false;
	return ia.dwVolumeSerialNumber == ib.dwVolumeSerialNumber && ia.nFileIndexHigh == ib.nFileIndexHigh && ia.nFileIndexLow == ib.nFileIndexLow;
}

