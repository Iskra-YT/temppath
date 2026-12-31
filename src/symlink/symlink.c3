// Safe creation/removal of managed links inside the shared root.
module temppath::symlink;

import std::io;
import std::io::path;
import temppath::err;
import temppath::platform;

const String KIND_SYMLINK = "symlink";
const String KIND_HARDLINK = "hardlink";

fn String? link_path(Allocator allocator, String root, String name)
{
	if (!platform::is_valid_link_name(name)) return err::INVALID_NAME~;
	return platform::join(allocator, root, name);
}

fn String? read_target(Allocator allocator, String root, String name)
{
	String p = link_path(allocator, root, name)!;
	String? target = platform::read_link(allocator, p);
	if (catch e = target)
	{
		if (e == io::FILE_NOT_VALID) return err::NOT_A_SYMLINK~;
		if (e == io::FILE_NOT_FOUND) return err::NOT_FOUND~;
		return err::IO_ERROR~;
	}
	return target;
}

// Never overwrites anything. Tries symlink first; on permission/unsupported errors
// falls back to hardlink unless disabled.
fn String? create(String root, String name, String target, bool allow_hardlinks) => @pool()
{
	String p = link_path(tmem, root, name)!;
	if (path::exists((Path)p) || path::is_link((Path)p)) return err::ALREADY_EXISTS~;

	if (catch e = platform::make_symlink(target, p))
	{
		if (e == io::ALREADY_EXISTS) return err::ALREADY_EXISTS~;
		bool symlink_denied = e == io::NO_PERMISSION || e == io::UNSUPPORTED_OPERATION;
		if (!allow_hardlinks || !symlink_denied)
		{
			if (e == io::NO_PERMISSION) return err::SYMLINK_PERMISSION~;
			return err::IO_ERROR~;
		}
		// Fallback: hardlink. Only safe when target is a regular file.
		if (!path::is_file((Path)target)) return err::SYMLINK_PERMISSION~;
		if (catch he = platform::create_hardlink((Path)p, (Path)target))
		{
			if (he == io::ALREADY_EXISTS) return err::ALREADY_EXISTS~;
			if (he == io::NO_PERMISSION) return err::SYMLINK_PERMISSION~;
			return err::IO_ERROR~;
		}
		return KIND_HARDLINK;
	}
	return KIND_SYMLINK;
}

// Removes a managed link only when its type and target identity match the record.
fn void? remove_managed(String root, String name, String expected_target, String kind) => @pool()
{
	String p = link_path(tmem, root, name)!;
	if (kind == KIND_HARDLINK)
	{
		if (path::is_link((Path)p)) return err::NOT_A_SYMLINK~;
		if (!path::exists((Path)p)) return err::NOT_FOUND~;
		if (!path::is_file((Path)p)) return err::NOT_A_SYMLINK~;
		if (!platform::same_file((Path)p, (Path)expected_target)) return err::TARGET_MISMATCH~;
		if (catch path::delete((Path)p)) return err::IO_ERROR~;
		return;
	}

	// Default: symlink.
	if (!path::is_link((Path)p))
	{
		if (path::exists((Path)p)) return err::NOT_A_SYMLINK~;
		return err::NOT_FOUND~;
	}
	String? actual = platform::read_link(tmem, p);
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
