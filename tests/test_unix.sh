#!/usr/bin/env bash
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'command rm -rf "$TMP"' EXIT
export OOPS_HOME="$TMP/store"
source "$REPO/adapters/unix/oops-undo.sh"
cd "$TMP"

echo one > a; echo two > b
rm a; rm b
oops; test -f b; test ! -e a
oops; test -f a

mkdir d; echo x > d/f
rm -r d; mkdir d
if oops; then exit 1; fi
oops -f; test -f d/f; test ! -e d/d

mkdir node_modules; echo y > node_modules/f
if rm node_modules/f; then exit 1; fi
test -f node_modules/f

echo z > c; rm c
mkdir "$OOPS_HOME/snapshots/99999999_bad"
echo "{" > "$OOPS_HOME/snapshots/99999999_bad/manifest.json"
oops; test -f c

echo one > m1; mv m1 m2; oops; test -f m1; test ! -e m2
echo new > n1; echo old > n2; mv n1 n2; oops
test "$(cat n1)" = new; test "$(cat n2)" = old
mkdir box; mv m1 box/; oops; test -f m1

echo one > r1; mv r1 r2; echo something-else > r2
if oops; then exit 1; fi
test ! -e r1
oops -f; test -f r1

echo "PASS"
