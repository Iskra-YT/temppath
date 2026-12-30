#!/bin/sh
# End-to-end CLI and shell integration tests (POSIX sh).
set -eu

ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BIN="${TEMPPATH_BIN:-$ROOT_DIR/build/temppath}"
TEST_BASE="${TEMPPATH_TEST_BASE:-$(mktemp -d)}"
export TEMPPATH_DIR="$TEST_BASE/shared"
PASS=0

trap 'rm -rf "$TEST_BASE"' EXIT
cleanup_sandbox() {
	rm -rf "$TEMPPATH_DIR" "$TEST_BASE/other"
}

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

check() {
	PASS=$((PASS + 1))
	printf 'ok %d - %s\n' "$PASS" "$1"
}

assert_contains() {
	case "$2" in
		*"$1"*) return 0 ;;
		*) fail "$3 (expected to contain '$1'; got: $2)" ;;
	esac
}

assert_not_contains() {
	case "$2" in
		*"$1"*) fail "$3 (expected NOT to contain '$1'; got: $2)" ;;
		*) return 0 ;;
	esac
}

assert_symlink() {
	[ -L "$1" ] || fail "$2 (not a symlink: $1)"
}

assert_not_exists() {
	[ ! -e "$1" ] && [ ! -L "$1" ] || fail "$2 (still exists: $1)"
}

cleanup_sandbox

# 1. Uninitialized state
out=$("$BIN" status)
assert_contains "not initialized" "$out" "status before init"
out=$("$BIN" list 2>&1 || true)
assert_contains "not initialized" "$out" "list before init"
assert_not_exists "$TEMPPATH_DIR/.lock" "list before init should not create lock"
check "uninitialized state"

# 2. Init with no config
out=$("$BIN" init)
assert_contains "generation: 1" "$out" "init generation"
[ -f "$TEMPPATH_DIR/.temppath/integration.sh" ] || fail "integration.sh not created"
[ -f "$TEMPPATH_DIR/.temppath/state.json" ] || fail "state.json not created"
check "init creates shared root and integration"

# 3. Install / list / status
out=$("$BIN" install sh)
assert_contains "installed sh ->" "$out" "install sh"
assert_contains "(symlink)" "$out" "install reports kind"
out=$("$BIN" install ls my-ls)
assert_contains "installed my-ls ->" "$out" "install with custom name"
out=$("$BIN" list)
assert_contains "  my-ls ->" "$out" "list my-ls"
assert_contains "[symlink]" "$out" "list shows kind"
assert_contains "  sh ->" "$out" "list sh"
assert_symlink "$TEMPPATH_DIR/sh" "sh symlink"
assert_symlink "$TEMPPATH_DIR/my-ls" "my-ls symlink"
check "install and list"

# 4. Never overwrite existing file or symlink
printf 'sentinel' > "$TEMPPATH_DIR/keepme"
out=$("$BIN" install sh keepme 2>&1 || true)
assert_contains "not overwritten" "$out" "conflict error message"
[ "$(cat "$TEMPPATH_DIR/keepme")" = "sentinel" ] || fail "regular file was overwritten"
ln -s /nonexistent/target "$TEMPPATH_DIR/unmanaged"
out=$("$BIN" install sh unmanaged 2>&1 || true)
assert_contains "not overwritten" "$out" "symlink conflict error"
[ "$(readlink "$TEMPPATH_DIR/unmanaged")" = "/nonexistent/target" ] || fail "unmanaged symlink was overwritten"
check "conflicting entries are never overwritten"

# 5. Remove managed link only
out=$("$BIN" remove my-ls)
assert_contains "removed my-ls" "$out" "remove my-ls"
assert_not_exists "$TEMPPATH_DIR/my-ls" "removed symlink should be gone"
out=$("$BIN" remove keepme 2>&1 || true)
assert_contains "not managed" "$out" "cannot remove unmanaged file"
check "remove validates managed links"

# 6. Shell integration makes installed command available in a new shell
rc_line=$("$BIN" shell bash)
assert_contains "integration.sh" "$rc_line" "shell rc line"
out=$(PATH="/usr/bin:/bin" sh -c "eval \"$rc_line\"; command -v sh; case \":\$PATH:\" in *\":$TEMPPATH_DIR:\"*) echo in-path;; esac")
assert_contains "$TEMPPATH_DIR/sh" "$out" "managed command resolved via integration"
assert_contains "in-path" "$out" "root added to PATH"
check "shell integration resolves managed commands"

# 6b. Static helper script delegates to generated integration
out=$(PATH="/usr/bin:/bin" sh -c ". \"$ROOT_DIR/shell/temppath.sh\"; case \":\$PATH:\" in *\":$TEMPPATH_DIR:\"*) echo in-path;; esac")
assert_contains "in-path" "$out" "static helper should load integration"
check "static shell helper"

# 7. clear removes only managed links and deactivates integration
out=$("$BIN" clear)
assert_contains "cleared 1 managed link" "$out" "clear count"
assert_not_exists "$TEMPPATH_DIR/sh" "managed symlink removed"
[ "$(cat "$TEMPPATH_DIR/keepme")" = "sentinel" ] || fail "regular file touched by clear"
[ "$(readlink "$TEMPPATH_DIR/unmanaged")" = "/nonexistent/target" ] || fail "unmanaged symlink touched by clear"
assert_not_exists "$TEMPPATH_DIR/.temppath/integration.sh" "integration removed on clear"
out=$("$BIN" status)
assert_contains "deactivated" "$out" "status deactivated"
out=$(PATH="/usr/bin:/bin" sh -c "eval \"$rc_line\"; case \":\$PATH:\" in *\":$TEMPPATH_DIR:\"*) echo in-path;; esac" || true)
assert_not_contains "in-path" "$out" "deactivated integration should not add root to PATH"
check "clear is safe and deactivates PATH integration"

# 8. Config-driven init: auto discovery, explicit path, invalid config
cat > "$TEST_BASE/bad.json" <<'EOF'
{ "name": "bad", "links": { "x": "/no/such/executable" } }
EOF
out=$("$BIN" init "$TEST_BASE/bad.json" 2>&1 || true)
assert_contains "could not be found" "$out" "missing executable rejected"
cat > "$TEST_BASE/broken.json" <<'EOF'
{ "links": {
EOF
out=$("$BIN" init "$TEST_BASE/broken.json" 2>&1 || true)
assert_contains "invalid JSON" "$out" "invalid JSON rejected"
cat > "$TEST_BASE/good.json" <<'EOF'
{
  "name": "config-test",
  "links": {
    "sh": "auto",
    "mycat": "cat"
  }
}
EOF
out=$("$BIN" init "$TEST_BASE/good.json")
assert_contains "config:     config-test" "$out" "config name shown"
assert_symlink "$TEMPPATH_DIR/sh" "auto link created"
assert_symlink "$TEMPPATH_DIR/mycat" "explicit link created"
out=$("$BIN" init "$TEST_BASE/good.json" 2>&1 || true)
assert_contains "init conflict" "$out" "conflicting init rejected"
check "config parsing, auto discovery and conflicting init"

# 9. Concurrent installs under the shared lock
cleanup_sandbox
"$BIN" init >/dev/null
i=1
while [ "$i" -le 8 ]; do
	"$BIN" install sh "c$i" >/dev/null &
	i=$((i + 1))
done
wait
out=$("$BIN" list)
count=$(printf '%s\n' "$out" | grep -c ' -> ' || true)
[ "$count" -eq 8 ] || fail "concurrent installs lost entries (count=$count)"
check "concurrent installs serialize safely"

# 10. --no-hardlinks is recorded and respected
cleanup_sandbox
out=$("$BIN" init --no-hardlinks)
assert_contains "generation: 1" "$out" "init with no-hardlinks"
out=$("$BIN" status)
assert_contains "disabled (--no-hardlinks)" "$out" "status shows hardlinks disabled"
out=$("$BIN" install sh)
assert_contains "(symlink)" "$out" "symlink still works when no-hardlinks"
out=$("$BIN" init --no-hardlinks)
out=$("$BIN" status)
assert_contains "disabled (--no-hardlinks)" "$out" "flag persists on re-init"
check "--no-hardlinks flag"

# 11. Cleanup and final state
"$BIN" clear >/dev/null
printf '%s\n' "ALL $PASS TESTS PASSED"
