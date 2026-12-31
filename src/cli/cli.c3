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
  temppath init [--no-hardlinks] [file.json]         initialize shared environment (and optional config)
  temppath install [--no-hardlinks] <program> [name] discover executable and create a managed link
  temppath remove <name>                              remove a managed link
  temppath list                                       list managed links and targets
  temppath status                                     show environment status
  temppath clear                                      deactivate and remove all managed links
  temppath shell <shell>                              print shell startup line (sh|bash|zsh|fish|powershell|cmd)
  temppath --version                                  print version
  temppath --help                                     show this help

TEMPPATH_DIR overrides the shared directory (default: /tmp/path or %TEMP%\path).
Symlinks are preferred; if symlink creation is denied/unsupported, temppath falls back to hardlinks.
Use --no-hardlinks to require symlinks only (no hardlink fallback).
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
		{
			String cfg = "";
			for (int i = 2; i < args.len; i++)
			{
				if (args[i] == "--no-hardlinks")
				{
					ctx.no_hardlinks = true;
				}
				else if (args[i].len > 0 && args[i][0] == '-')
				{
					io::eprintfn("error: unknown option '%s'", args[i]);
					return 1;
				}
				else if (cfg.len == 0)
				{
					cfg = args[i];
				}
				else
				{
					io::eprintn("error: init takes at most one configuration file");
					return 1;
				}
			}
			return core::cmd_init(&ctx, cfg);
		}
		case "install":
		{
			String program = "";
			String name = "";
			int positional = 0;
			for (int i = 2; i < args.len; i++)
			{
				if (args[i] == "--no-hardlinks")
				{
					ctx.no_hardlinks = true;
				}
				else if (args[i].len > 0 && args[i][0] == '-')
				{
					io::eprintfn("error: unknown option '%s'", args[i]);
					return 1;
				}
				else if (positional == 0)
				{
					program = args[i];
					positional++;
				}
				else if (positional == 1)
				{
					name = args[i];
					positional++;
				}
				else
				{
					io::eprintn("error: usage: temppath install [--no-hardlinks] <program> [link_name]");
					return 1;
				}
			}
			if (program.len == 0)
			{
				io::eprintn("error: usage: temppath install [--no-hardlinks] <program> [link_name]");
				return 1;
			}
			return core::cmd_install(&ctx, program, name);
		}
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
