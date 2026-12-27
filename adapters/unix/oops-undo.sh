#!/usr/bin/env bash
# Source this file from bash or zsh.
_OOPS_PY="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)/oops_store.py"

rm() {
    if [ "${OOPS_BYPASS:-0}" != "1" ]; then
        if ! python3 "$_OOPS_PY" snapshot "$@"; then
            printf '[oops] Nothing deleted. Use OOPS_BYPASS=1 rm ... to skip the backup.\n' >&2
            return 1
        fi
    fi
    command rm "$@"
}

oops() { python3 "$_OOPS_PY" undo "$@"; }
oops-log() { python3 "$_OOPS_PY" log; }
oops-clear() { python3 "$_OOPS_PY" clear; }

_OOPS_MOVE="${_OOPS_PY%/*}/oops_move.py"

mv() {
    if [ "${OOPS_BYPASS:-0}" = "1" ]; then
        command mv "$@"
    else
        python3 "$_OOPS_MOVE" "$@"
    fi
}
