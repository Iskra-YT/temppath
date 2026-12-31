// Platform-independent facade. OS-specific primitives live in posix.c3 / win32.c3.
module temppath::platform;

import std::io;
import std::io::path;
import std::os::env;
import temppath::err;

enum PlatformKind
{
	LINUX,
	FREEBSD,
	MACOS,
	WINDOWS,
	UNKNOWN
}

fn PlatformKind current()
{
	$if env::WIN32:
		return PlatformKind.WINDOWS;
	$else
		$if env::LINUX:
			return PlatformKind.LINUX;
		$else
			$if env::FREEBSD:
				return PlatformKind.FREEBSD;
			$else
				$if env::DARWIN:
					return PlatformKind.MACOS;
				$else
					return PlatformKind.UNKNOWN;
				$endif
			$endif
		$endif
	$endif
}

fn String name()
{
	switch (current())
	{
		case PlatformKind.LINUX: return "linux";
		case PlatformKind.FREEBSD: return "freebsd";
		case PlatformKind.MACOS: return "macos";
		case PlatformKind.WINDOWS: return "windows";
		default: return "unknown";
	}
}

fn char separator()
{
	$if env::WIN32:
		return '\\';
	$else
		return '/';
	$endif
}

fn String path_list_separator()
{
	$if env::WIN32:
		return ";";
	$else
		return ":";
	$endif
}

// The shared root can be overridden with TEMPPATH_DIR (useful for isolated tests).
// All sessions that share an environment must use the same value.
fn String root_dir(Allocator allocator)
{
	String? override_dir = env::tget_var("TEMPPATH_DIR");
	if (catch override_dir) return default_root(allocator);
	if (override_dir.len == 0) return default_root(allocator);
	String dir = override_dir.copy(allocator);
	@pool()
	{
		if (try Path abs = path::tnew(dir))
		{
			if (try Path full = abs.absolute(allocator)) return (String)full;
		}
	};
	return dir;
}

fn String default_root(Allocator allocator) @feat(!WIN32) => "/tmp/path".copy(allocator);

fn String default_root(Allocator allocator) @feat(WIN32) => @pool()
{
	Path? temp = path::temp_directory(allocator);
	if (try temp)
	{
		String t = (String)temp;
		while (t.len > 1 && (t[^1] == '\\' || t[^1] == '/')) t = t[:t.len - 1];
		return t.concat(allocator, "\\path");
	}
	return "C:\\Windows\\Temp\\path".copy(allocator);
}

fn String join(Allocator allocator, String base, String child)
{
	@pool()
	{
		if (try Path p = path::tnew(base))
		{
			if (try Path joined = p.tappend(child)) return ((String)joined).copy(allocator);
		}
		return base.concat(allocator, child);
	};
}

fn String state_dir(Allocator allocator) => join(allocator, root_dir(allocator), ".temppath");

fn String state_file(Allocator allocator) => join(allocator, state_dir(allocator), "state.json");

fn String lock_file(Allocator allocator) => join(allocator, state_dir(allocator), ".lock");

fn String integration_file(Allocator allocator)
{
	$if env::WIN32:
		return join(allocator, state_dir(allocator), "integration.ps1");
	$else
		return join(allocator, state_dir(allocator), "integration.sh");
	$endif
}

// A managed link name must be a plain basename: no separators, no "." or "..",
// no control characters, and no Windows-reserved filename characters.
fn bool is_valid_link_name(String name)
{
	if (!name.len || name.len > 128) return false;
	if (name == "." || name == "..") return false;
	foreach (c : name)
	{
		if (c < 32 || c == 127) return false;
		if (c == '/' || c == '\\' || c == ':') return false;
		$if env::WIN32:
			if (c == '<' || c == '>' || c == '"' || c == '|' || c == '?' || c == '*') return false;
		$endif
	}
	return true;
}

fn String basename(String p)
{
	$if env::WIN32:
		foreach_r (i, c : p)
		{
			if (c == '/' || c == '\\')
			{
				return p[i + 1..];
			}
		}
	$else
		foreach_r (i, c : p)
		{
			if (c == '/') return p[i + 1..];
		}
	$endif
	return p;
}

// Ensure the shared root and its private metadata directory exist.
fn void? ensure_dirs(String root, String state_dir)
{
	if (catch path::mkdir((Path)root, true)) return err::IO_ERROR~;
	if (catch path::mkdir((Path)state_dir, true)) return err::IO_ERROR~;
}

fn bool has_separator(String p)
{
	foreach (c : p)
	{
		if (c == '/' || c == '\\') return true;
	}
	return false;
}

fn bool same_dir(String a, String b)
{
	// Trim trailing separators for a simple normalized comparison.
	while (a.len > 1 && is_separator_char(a[^1])) a = a[:a.len - 1];
	while (b.len > 1 && is_separator_char(b[^1])) b = b[:b.len - 1];
	$if env::WIN32:
		return a.compare_to_ignore_case(b) == 0;
	$else
		return a == b;
	$endif
}

fn bool is_separator_char(char c)
{
	$if env::WIN32:
		return c == '/' || c == '\\';
	$else
		return c == '/';
	$endif
}

// Look up a program in PATH (or validate an explicit path). Never returns a
// candidate inside skip_dir, which prevents self-referential resolution.
fn String? find_executable(Allocator allocator, String program, String skip_dir)
{
	if (!program.len) return err::EXEC_NOT_FOUND~;
	if (has_separator(program))
	{
		Path? p = path::tnew(program);
		if (try p)
		{
			if (try Path abs = p.absolute(allocator))
			{
				if (is_executable((String)abs)) return (String)abs;
			}
		}
		return err::EXEC_NOT_FOUND~;
	}

	String? path_var = env::tget_var("PATH");
	if (catch path_var) return err::EXEC_NOT_FOUND~;
	foreach (dir : path_var.tsplit(path_list_separator(), skip_empty: true))
	{
		if (same_dir(dir, skip_dir)) continue;
		String candidate = join(allocator, dir, program);
		if (is_executable(candidate)) return candidate;
		$if env::WIN32:
			if (!has_executable_extension(candidate))
			{
				String? ext_var = pathext(allocator);
				if (try ext_var)
				{
					foreach (ext : ext_var.tsplit(";", skip_empty: true))
					{
						String with_ext = candidate.concat(allocator, ext.trim());
						if (is_executable(with_ext)) return with_ext;
					}
				}
			}
		$endif
	}
	return err::EXEC_NOT_FOUND~;
}

fn bool current_path_contains(Allocator allocator, String dir)
{
	String? path_var = env::tget_var("PATH");
	if (catch path_var) return false;
	foreach (entry : path_var.tsplit(path_list_separator(), skip_empty: true))
	{
		if (same_dir(entry, dir)) return true;
	}
	return false;
}
