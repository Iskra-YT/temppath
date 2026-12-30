// Command-line parsing and dispatch.
module temppath::cli;

import std::io;
import temppath::core;

const String VERSION = "0.1.0";

fn void usage()
{
	io::printn(
		`temppath - shared temporary PATH manager

Usage:
  temppath init [file.json]         initialize shared environment (and optional config)
  temppath install <program> [name] discover executable and create a symlink
  temppath remove <name>            remove a managed symlink
  temppath list                     list managed links and targets
  temppath status                   show environment status
  temppath clear                    deactivate and remove all managed links
  temppath shell <shell>            print shell startup line (sh|bash|zsh|fish|powershell|cmd)
  temppath --version                print version
  temppath --help                   show this help

TEMPPATH_DIR overrides the shared directory (default: /tmp/path or %TEMP%\path).
No permanent user or system PATH setting is modified.`);
}

fn int run(String[] args)
{
	if (args.len < 2)
	{
		usage();
		return 1;
	}
	String cmd = args[1];
	core::Context ctx = core::context();

	switch (cmd)
	{
		case "--help":
		case "-h":
		case "help":
			usage();
			return 0;
		case "--version":
		case "-V":
			io::printfn("temppath %s", VERSION);
			return 0;
		case "init":
			if (args.len > 3)
			{
				io::eprintn("error: init takes at most one configuration file");
				return 1;
			}
			String cfg = args.len == 3 ? args[2] : "";
			return core::cmd_init(&ctx, cfg);
		case "install":
			if (args.len < 3 || args.len > 4)
			{
				io::eprintn("error: usage: temppath install <program> [link_name]");
				return 1;
			}
			String name = args.len == 4 ? args[3] : "";
			return core::cmd_install(&ctx, args[2], name);
		case "remove":
			if (args.len != 3)
			{
				io::eprintn("error: usage: temppath remove <name>");
				return 1;
			}
			return core::cmd_remove(&ctx, args[2]);
		case "list":
			if (args.len != 2)
			{
				io::eprintn("error: list takes no arguments");
				return 1;
			}
			return core::cmd_list(&ctx);
		case "status":
			if (args.len != 2)
			{
				io::eprintn("error: status takes no arguments");
				return 1;
			}
			return core::cmd_status(&ctx);
		case "clear":
			if (args.len != 2)
			{
				io::eprintn("error: clear takes no arguments");
				return 1;
			}
			return core::cmd_clear(&ctx);
		case "shell":
			if (args.len != 3)
			{
				io::eprintn("error: usage: temppath shell <shell>");
				return 1;
			}
			return core::cmd_shell(&ctx, args[2]);
		default:
			io::eprintfn("error: unknown command '%s'", cmd);
			usage();
			return 1;
	}
}
