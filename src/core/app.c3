// Application logic and command implementations.
module temppath::core;

import libc;
import std::io;
import std::io::path;
import std::os::env;
import std::collections::list;
import std::collections::object;
import std::sort;
import temppath::err;
import temppath::platform;
import temppath::environment;
import temppath::symlink;
import temppath::config;
import temppath::shell;

struct Context
{
	String root;
	String state_dir;
	String state_path;
	bool no_hardlinks;
}

fn Context context()
{
	return {
		.root = platform::root_dir(mem),
		.state_dir = platform::state_dir(mem),
		.state_path = platform::state_file(mem),
		.no_hardlinks = false,
	};
}

fn void lock_or_die(Context* ctx)
{
	if (catch platform::acquire_lock(ctx.state_dir))
	{
		io::eprintfn("error: cannot acquire shared lock in %s", ctx.state_dir);
		libc::exit(1);
	}
}

// Load state while holding the lock, unless the environment is not initialized.
fn environment::State? load_state(Context* ctx)
{
	environment::State? state = environment::load(mem, ctx.state_path);
	if (catch e = state)
	{
		if (e == err::NOT_INITIALIZED) return err::NOT_INITIALIZED~;
		if (e == err::INVALID_CONFIG) return err::INVALID_CONFIG~;
		return err::IO_ERROR~;
	}
	return state;
}

// Avoid creating lock/metadata files for commands that need an existing environment.
fn bool check_initialized(Context* ctx)
{
	if (!path::exists((Path)ctx.state_path))
	{
		io::eprintn("error: temporary environment is not initialized; run 'temppath init' first");
		return false;
	}
	return true;
}

fn bool require_init(Context* ctx, environment::State* state)
{
	if (!state.active)
	{
		io::eprintn("error: temporary environment is deactivated; run 'temppath init' first");
		return false;
	}
	return true;
}

fn String[] sorted_keys(Allocator allocator, environment::State* state)
{
	List{String} keys;
	keys.init(allocator);
	state.links.@each_entry(; String key, Object* value)
	{
		keys.push(key.copy(allocator));
	};
	if (keys.size > 1)
	{
		sort::quicksort(&keys);
	}
	return keys.entries[:keys.size];
}

fn String fault_detail(String name, fault f)
{
	if (f == err::SYMLINK_PERMISSION)
	{
		$if env::WIN32:
			return string::format(mem, "%s: symlink creation denied; enable Developer Mode or run with SeCreateSymbolicLinkPrivilege", name);
		$else
			return string::format(mem, "%s: permission denied creating symlink", name);
		$endif
	}
	if (f == err::ALREADY_EXISTS)
	{
		return string::format(mem, "%s: an entry already exists at that path (not overwritten)", name);
	}
	if (f == err::NOT_A_SYMLINK || f == err::TARGET_MISMATCH)
	{
		return string::format(mem, "%s: entry is not a temppath-managed link; refusing to touch it", name);
	}
	if (f == err::EXEC_NOT_FOUND)
	{
		return string::format(mem, "%s: executable not found in PATH or not executable", name);
	}
	if (f == err::INVALID_NAME)
	{
		return string::format(mem, "%s: invalid link name", name);
	}
	if (f == err::INVALID_CONFIG)
	{
		return string::format(mem, "%s: invalid JSON configuration", name);
	}
	if (f == err::NOT_INITIALIZED)
	{
		return string::format(mem, "%s: temporary environment is not initialized; run 'temppath init' first", name);
	}
	if (f == err::NOT_FOUND)
	{
		return string::format(mem, "%s: no such file or managed link", name);
	}
	if (f == err::LOCK_FAILED)
	{
		return string::format(mem, "%s: cannot acquire shared lock", name);
	}
	if (f == err::IO_ERROR)
	{
		return string::format(mem, "%s: filesystem operation failed", name);
	}
	return string::format(mem, "%s: %s", name, f);
}

fn void print_fault_detail(String name, fault f)
{
	io::eprintfn("error: %s", fault_detail(name, f));
}

fn int cmd_init(Context* ctx, String config_file)
{
	if (catch platform::ensure_dirs(ctx.root, ctx.state_dir))
	{
		io::eprintfn("error: cannot create shared directory %s", ctx.root);
		return 1;
	}
	lock_or_die(ctx);
	defer platform::release_lock();

	environment::State state;
	if (try environment::State existing = load_state(ctx))
	{
		state = existing;
	}
	else
	{
		state = environment::new_state(mem);
	}
	// CLI flag overrides stored preference for this environment.
	if (ctx.no_hardlinks) state.allow_hardlinks = false;

	// Parse and resolve the whole configuration before modifying any symlinks.
	List{config::LinkSpec} resolved;
	resolved.init(mem);
	String config_name = "";
	if (config_file.len > 0)
	{
		config::Config? cfg = config::load(mem, config_file);
		if (catch e = cfg)
		{
			print_fault_detail(config_file, e);
			return 1;
		}
		config_name = cfg.name;
		foreach (spec : cfg.links)
		{
			// "auto" discovers an executable named after the link itself.
			String wanted = spec.value == "auto" ? spec.name : spec.value;
			String? target = platform::find_executable(mem, wanted, ctx.root);
			if (catch e = target)
			{
				io::eprintfn("error: config link '%s': target '%s' could not be found or is not executable",
					spec.name, spec.value);
				return 1;
			}
			resolved.push({ .name = spec.name, .value = target });
		}
	}

	// Pre-flight: refuse to create any link if a conflicting entry exists.
	foreach (spec : resolved)
	{
		String? p = symlink::link_path(mem, ctx.root, spec.name);
		if (catch e = p)
		{
			print_fault_detail(spec.name, e);
			return 1;
		}
		if (path::exists((Path)p) || path::is_link((Path)p))
		{
			io::eprintfn("error: init conflict: '%s' already exists in %s (not overwritten)", spec.name, ctx.root);
			return 1;
		}
	}

	List{config::LinkSpec} created;
	created.init(mem);
	foreach (spec : resolved)
	{
		String? kind = symlink::create(ctx.root, spec.name, spec.value, state.allow_hardlinks);
		if (catch e = kind)
		{
			print_fault_detail(spec.name, e);
			// Roll back links created during this init attempt.
			foreach (done : created)
			{
				String done_kind = environment::get_kind(&state, done.name);
				(void)symlink::remove_managed(ctx.root, done.name, done.value, done_kind);
			}
			return 1;
		}
		created.push(spec);
		environment::set_link(&state, spec.name, spec.value, kind);
	}

	state.active = true;
	state.generation++;
	if (config_name.len > 0) state.config_name = config_name;

	if (catch environment::save(mem, ctx.state_path, &state))
	{
		io::eprintfn("error: cannot write shared state %s", ctx.state_path);
		return 1;
	}
	if (catch shell::write_integrations(mem, ctx.state_dir, ctx.root, true, state.generation))
	{
		io::eprintn("error: cannot write shell integration files");
		return 1;
	}

	io::printfn("temppath initialized");
	io::printfn("  root:       %s", ctx.root);
	io::printfn("  metadata:   %s", ctx.state_dir);
	io::printfn("  config:     %s", config_name.len > 0 ? config_name : "(none)");
	io::printfn("  generation: %d", state.generation);
	print_shell_hint(ctx);
	return 0;
}

fn void print_shell_hint(Context* ctx)
{
	shell::ShellKind kind = shell::detect();
	String rc = shell::rc_line(mem, kind, ctx.state_dir);
	io::printn("");
	io::printn("Shell integration (does not modify permanent PATH settings):");
	io::printfn("  For this shell now: %s", rc);
	if (kind == shell::ShellKind.POWERSHELL)
	{
		io::printfn("  For new shells, add to your PowerShell profile: %s", rc);
	}
	else if (kind == shell::ShellKind.CMD)
	{
		io::printfn("  For new cmd.exe sessions, call the generated integration.cmd from your startup script.");
	}
	else
	{
		io::printfn("  For new shells, add to your shell startup file: %s", rc);
	}
	io::printn("  Already-running shells cannot have their inherited PATH changed; start a new shell or source the line above.");
}

fn int cmd_install(Context* ctx, String program, String link_name_opt)
{
	if (!check_initialized(ctx)) return 1;
	lock_or_die(ctx);
	defer platform::release_lock();

	environment::State? state = load_state(ctx);
	if (catch e = state)
	{
		print_fault_detail("install", e);
		return 1;
	}
	if (!require_init(ctx, &state)) return 1;

	String name = link_name_opt.len > 0 ? link_name_opt : platform::basename(program);
	if (!platform::is_valid_link_name(name))
	{
		io::eprintfn("error: '%s' is not a valid link name", name);
		return 1;
	}

	String? target = platform::find_executable(mem, program, ctx.root);
	if (catch e = target)
	{
		io::eprintfn("error: cannot install '%s': executable not found or not executable", program);
		return 1;
	}

	String? kind = symlink::create(ctx.root, name, target, state.allow_hardlinks);
	if (catch e = kind)
	{
		print_fault_detail(name, e);
		return 1;
	}
	environment::set_link(&state, name, target, kind);
	if (catch environment::save(mem, ctx.state_path, &state))
	{
		io::eprintfn("error: cannot write shared state %s", ctx.state_path);
		return 1;
	}
	io::printfn("installed %s -> %s (%s)", name, target, kind);
	return 0;
}

fn int cmd_remove(Context* ctx, String name)
{
	if (!check_initialized(ctx)) return 1;
	lock_or_die(ctx);
	defer platform::release_lock();

	environment::State? state = load_state(ctx);
	if (catch e = state)
	{
		print_fault_detail("remove", e);
		return 1;
	}
	if (!require_init(ctx, &state)) return 1;

	String? target = environment::get_link(&state, name);
	if (catch e = target)
	{
		io::eprintfn("error: '%s' is not managed by temppath", name);
		return 1;
	}
	String kind = environment::get_kind(&state, name);
	if (catch e = symlink::remove_managed(ctx.root, name, target, kind))
	{
		print_fault_detail(name, e);
		return 1;
	}
	environment::remove_link(&state, name);
	if (catch environment::save(mem, ctx.state_path, &state))
	{
		io::eprintfn("error: cannot write shared state %s", ctx.state_path);
		return 1;
	}
	io::printfn("removed %s", name);
	return 0;
}

fn int cmd_list(Context* ctx)
{
	if (!check_initialized(ctx)) return 1;
	lock_or_die(ctx);
	defer platform::release_lock();

	environment::State? state = load_state(ctx);
	if (catch e = state)
	{
		print_fault_detail("list", e);
		return 1;
	}
	String[] names = sorted_keys(mem, &state);
	if (!names.len)
	{
		io::printn("No managed links.");
		return 0;
	}
	io::printfn("Managed links (%d):", names.len);
	foreach (name : names)
	{
		String? target = environment::get_link(&state, name);
		if (catch target) continue;
		String kind = environment::get_kind(&state, name);
		String p = platform::join(mem, ctx.root, name);
		bool present = kind == "hardlink" ? path::exists((Path)p) : path::is_link((Path)p);
		io::printfn("  %s -> %s [%s]%s", name, target, kind, present ? "" : "  [missing]");
	}
	return 0;
}

fn int cmd_status(Context* ctx)
{
	io::printfn("platform:       %s", platform::name());
	io::printfn("root:           %s", ctx.root);
	io::printfn("metadata:       %s", ctx.state_dir);
	io::printfn("state file:     %s", ctx.state_path);
	io::printfn("in current PATH: %s", platform::current_path_contains(mem, ctx.root) ? "yes" : "no");

	if (!path::exists((Path)ctx.state_path))
	{
		io::printn("status:         not initialized (run 'temppath init')");
		return 0;
	}
	lock_or_die(ctx);
	defer platform::release_lock();

	environment::State? state = load_state(ctx);
	if (catch e = state)
	{
		io::printn("status:         not initialized (run 'temppath init')");
		return 0;
	}
	io::printfn("status:         %s", state.active ? "active" : "deactivated");
	io::printfn("generation:     %d", state.generation);
	io::printfn("config:         %s", state.config_name.len > 0 ? state.config_name : "(none)");
	io::printfn("hardlinks:      %s", state.allow_hardlinks ? "enabled (symlink fallback)" : "disabled (--no-hardlinks)");
	io::printfn("managed links:  %d", state.links.len());
	if (!state.active) io::printn("Run 'temppath init' to reactivate shell integration.");
	return 0;
}

fn int cmd_clear(Context* ctx)
{
	if (!path::exists((Path)ctx.state_path))
	{
		io::printn("Temporary environment is not initialized; nothing to clear.");
		return 0;
	}
	lock_or_die(ctx);
	defer platform::release_lock();

	environment::State? state = load_state(ctx);
	if (catch e = state)
	{
		io::printn("Temporary environment is not initialized; nothing to clear.");
		return 0;
	}

	int removed = 0;
	int failed = 0;
	String[] names = sorted_keys(mem, &state);
	foreach (name : names)
	{
		String? target = environment::get_link(&state, name);
		if (catch target) continue;
		String kind = environment::get_kind(&state, name);
		if (catch e = symlink::remove_managed(ctx.root, name, target, kind))
		{
			io::eprintfn("warning: %s", fault_detail(name, e));
			failed++;
			continue;
		}
		environment::remove_link(&state, name);
		removed++;
	}

	state.active = false;
	state.generation++;
	state.config_name = "";
	if (catch environment::save(mem, ctx.state_path, &state))
	{
		io::eprintfn("error: cannot write shared state %s", ctx.state_path);
		return 1;
	}
	shell::remove_integrations(mem, ctx.state_dir);

	io::printfn("cleared %d managed link(s), generation %d", removed, state.generation);
	if (failed > 0)
	{
		io::eprintfn("%d entry/entries were left untouched because they are not managed symlinks.", failed);
	}
	io::printfn("Shell integration is deactivated; new shells will not add %s to PATH.", ctx.root);
	io::printfn("Existing shells retain their inherited PATH entry, but all managed links are gone, so managed commands no longer resolve through %s.", ctx.root);
	return 0;
}

fn int cmd_shell(Context* ctx, String shell_name)
{
	shell::ShellKind kind = shell::parse(shell_name);
	if (kind == shell::ShellKind.UNKNOWN)
	{
		io::eprintfn("error: unknown shell '%s' (supported: sh, bash, zsh, fish, powershell, cmd)", shell_name);
		return 1;
	}
	String rc = shell::rc_line(mem, kind, ctx.state_dir);
	io::printn(rc);
	return 0;
}
