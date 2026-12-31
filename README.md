# temppath

A lightweight, cross-platform **temporary PATH manager** written entirely in C3.1 (tested with C3 compiler 0.8.4).
It creates a shared directory of executable symlinks that all terminal sessions can see, without
running a background daemon and without permanently modifying your user or system `PATH`.

Supported targets: **Linux, FreeBSD, macOS, Windows** (x64 / aarch64).
All OS-specific code is confined to `src/platform/posix.c3` and `src/platform/win32.c3`; POSIX
assumptions are never used in the Windows path.

---

## How it works

- **Shared root:** `/tmp/path` on Linux/FreeBSD/macOS, `%TEMP%\path` on Windows.
  Set `TEMPPATH_DIR` to an absolute path to override it (all cooperating sessions must use the same value).
- **Private metadata:** `<root>/.temppath/` holds `state.json`, a kernel lock file (POSIX) or
  a named mutex (Windows), and generated integration scripts.
- **Symlinks:** `install` resolves a program to an absolute executable path and creates
  `<root>/<name>` pointing to it. Only recorded symlinks whose target matches `state.json`
  are ever removed.
- **Shared PATH across sessions:** `init` generates platform-appropriate integration scripts
  and prints the one-line snippet to add to your shell startup file. The snippet prepends
  `<root>` to `PATH` for that shell only, and checks that the environment is still active.
  Nothing is written to `.bashrc`, `.zshrc`, registry, or system environment variables.
- **Concurrency:** all state mutations are serialized with kernel locks (`flock` on POSIX,
  a per-root named mutex on Windows), which are automatically released if a process crashes.
  File updates use atomic temp-file + rename/replace.
- **No daemon:** state lives entirely in the filesystem.

### What `clear` does (and its one honest limitation)

`clear` removes every validated managed symlink, marks the environment deactivated, bumps the
generation counter, and removes the generated integration files. New shells will not add `<root>`
to `PATH` at all. Already-running shells keep whatever `PATH` they inherited when started, but
because all managed symlinks are gone, managed commands no longer resolve through `<root>`.
No process can retroactively edit another process's inherited environment; source the integration
line (or start a new shell) if you want your current shell to drop the empty `<root>` entry.

---

## Build

Requires the C3 compiler (`c3c` 0.8.4 or newer):

```sh
c3c build              # builds build/temppath
c3c build release      # optimized build
```

Cross-target type-check / C generation check:

```sh
for t in linux-x64 freebsd-x64 macos-aarch64 windows-x64; do
    c3c compile -C --target "$t" .
done
```

On Windows, symlink creation works without administrator rights if **Developer Mode** is enabled
(or if the account holds `SeCreateSymbolicLinkPrivilege`). Otherwise, for regular-file targets,
`install` falls back to a hardlink (disable with `--no-hardlinks`) and validates its file identity
on removal; when no fallback is possible it reports a clear permission error instead of failing
obscurely.

---

## Commands

```
temppath init [file.json]         initialize shared environment (and optional config)
temppath install <program> [name] discover executable and create a symlink
temppath remove <name>            remove a managed symlink
temppath list                     list managed links and targets
temppath status                   show environment status
temppath clear                    deactivate and remove all managed links
temppath shell <shell>            print shell startup line (sh|bash|zsh|fish|powershell|cmd)
temppath --version                print version
temppath --help                   show this help
```

Example session:

```sh
c3c build
./build/temppath init
./build/temppath install node
./build/temppath install /usr/bin/python3 py
./build/temppath list
# Add the printed line to ~/.bashrc / ~/.zshrc, or source it now:
eval "$(./build/temppath shell bash)"
node --version
./build/temppath remove node
./build/temppath clear
```

`install <program>` looks up `<program>` in the current `PATH` (skipping the temppath root to
avoid self-referential resolution), or accepts an explicit path. On Windows, `PATHEXT` extensions
are honored. On POSIX, the target must be a regular file with execute permission.

---

## JSON configuration

`temppath init <file.json>` resolves every link before touching the filesystem; if any target is
missing or a conflicting entry exists, `init` fails cleanly (and rolls back links created during
that attempt). See `examples/*.json`.

```json
{
  "name": "dev-tools",
  "links": {
    "node": "auto",
    "python": "/usr/bin/python3",
    "editor": {
      "linux": "/usr/bin/vim",
      "freebsd": "/usr/local/bin/vim",
      "macos": "/usr/bin/vim",
      "windows": "C:\\Windows\\System32\\notepad.exe",
      "default": "auto"
    }
  },
  "platforms": {
    "linux": { "links": { "py": "/usr/bin/python3" } },
    "windows": { "links": { "py": "python.exe" } }
  }
}
```

- `"auto"` discovers an executable named after the link key in `PATH`.
- An explicit string is an absolute path or a program name looked up in `PATH`.
- A platform-keyed object selects the value matching the current platform (`linux`, `freebsd`,
  `macos`, `windows`), falling back to `"default"` or `"auto"`.
- `platforms.<current>.links` entries override or add to top-level `links`.
- Invalid JSON, invalid link names (separators, `.`/`..`, control characters), and missing
  executables produce specific error messages.

---

## Shell integration setup

`init` prints the exact snippet for your current shell. You can also print it at any time:

| Shell | Add to startup file |
| --- | --- |
| bash / zsh / sh | `eval "$(temppath shell bash)"` (or paste the printed `[ -f '...' ] && . '...'` line) |
| fish | `eval (temppath shell fish)` (or paste the printed `test -f '...'; and source '...'` line) |
| PowerShell | `temppath shell powershell` (paste into your `$PROFILE`; uses `Invoke-Expression`) |
| cmd.exe | `temppath shell cmd` (call from your startup script) |

Alternatively, source one of the static helpers in `shell/` from your startup file:
`shell/temppath.sh`, `shell/temppath.fish`, `shell/temppath.ps1`, `shell/temppath.cmd`.
They look up `<root>/.temppath/integration.*` using `TEMPPATH_DIR` and do nothing after `clear`.
For the PowerShell helper, use `Invoke-Expression (Get-Content -Raw -LiteralPath '...shell\temppath.ps1')`
instead of dot-sourcing so `AllSigned` execution policy does not block it.

All integration scripts are idempotent: they avoid adding `<root>` to `PATH` twice. The PowerShell
snippet and helper use `Invoke-Expression` to load the generated script even when the machine's
execution policy is `AllSigned`.

---

## Safety

- Never overwrites an existing file or symlink; conflicting `init`/`install` fails with a clear error.
- Cleanup only removes entries that are symlinks whose `readlink` target matches `state.json`,
  or hardlinks whose file identity (device/inode or volume/file index) matches `state.json`.
  Regular files and unmanaged links are left untouched.
- Link names are validated to be plain basenames before any path is constructed.
- State and integration files are written via atomic temp-file replacement under the shared lock.
- Failures (permission denied, invalid JSON, missing executable, lock failure) return non-zero
  exit codes with descriptive messages; no admin privileges are required on POSIX, and on Windows
  standard unprivileged symlinks are attempted first.

---

## Tests

```sh
c3c test                 # C3 unit tests (config, state, shell scripts, name validation)
./test/run_tests.sh      # end-to-end CLI + shell integration tests (POSIX sh)
```

The integration tests use an isolated `TEMPPATH_DIR` and cover initialization, install/remove/list,
config `"auto"` discovery, invalid JSON, conflict safety, concurrent installs, shell integration,
and `clear` behavior.

---

## Module layout

| Module | Responsibility |
| --- | --- |
| `src/main.c3` | Entry point |
| `src/cli/cli.c3` | Argument parsing and dispatch |
| `src/core/app.c3` | Command implementations and orchestration |
| `src/config/config.c3` | JSON config parsing, `"auto"` specs, platform overrides |
| `src/platform/platform.c3` | OS facade, root dir, link name validation, executable discovery |
| `src/platform/posix.c3` | `flock`, `X_OK`, atomic rename |
| `src/platform/win32.c3` | Named mutex, `PATHEXT`, `MoveFileExW` |
| `src/symlink/symlink.c3` | Safe symlink creation and validated removal |
| `src/environment/state.c3` | `state.json` serialization, parsing, accessors |
| `src/shell/shell.c3` | Shell detection and integration script generation |

## License

MIT — see [LICENSE](LICENSE).
