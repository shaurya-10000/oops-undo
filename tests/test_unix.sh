#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_HOME="$(mktemp -d)"
WORK_DIR="$(mktemp -d)"
trap 'command rm -rf "$TMP_HOME" "$WORK_DIR"' EXIT

export HOME="$TMP_HOME"
# shellcheck source=/dev/null
source "$REPO_ROOT/adapters/unix/oops-undo.sh"

# 1. Delete + restore
echo "hello" > "$WORK_DIR/notes.txt"
rm "$WORK_DIR/notes.txt"
test ! -e "$WORK_DIR/notes.txt"
oops
test -f "$WORK_DIR/notes.txt"
test "$(cat "$WORK_DIR/notes.txt")" = "hello"

# 2. Collision guard refuses overwrite without -f
rm "$WORK_DIR/notes.txt"
echo "new-data" > "$WORK_DIR/notes.txt"
if oops >/dev/null 2>&1; then
    echo "FAIL: oops overwrote existing file without -f"
    exit 1
fi
test "$(cat "$WORK_DIR/notes.txt")" = "new-data"

# 3. Force overwrite works
oops -f
test "$(cat "$WORK_DIR/notes.txt")" = "hello"

# 4. OOPS_BYPASS skips snapshot
echo "bye" > "$WORK_DIR/temp.txt"
OOPS_BYPASS=1 rm "$WORK_DIR/temp.txt"
test ! -e "$WORK_DIR/temp.txt"
test -z "$(ls -A "$HOME/.oops/snapshots")"

echo "PASS: all unix tests passed"
