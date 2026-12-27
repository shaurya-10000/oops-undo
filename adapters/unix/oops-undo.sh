#!/usr/bin/env bash
# oops-undo for macOS (zsh/bash) & Linux
# Shares ~/.oops/snapshots and ~/.oops/config.json with the PowerShell adapter.

_oops_home() {
    local root="${HOME}/.oops"
    mkdir -p "$root/snapshots"
    printf '%s\n' "$root"
}

_oops_store_root() {
    local root
    root="$(_oops_home)/snapshots"
    mkdir -p "$root"
    printf '%s\n' "$root"
}

_oops_abs_path() {
    local target="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$target"
    elif [ -d "$target" ]; then
        (cd "$target" && pwd)
    else
        local dir base
        dir="$(dirname "$target")"
        base="$(basename "$target")"
        (cd "$dir" 2>/dev/null && printf '%s/%s\n' "$(pwd)" "$base") || printf '%s\n' "$target"
    fi
}

_oops_is_ignored() {
    local target="$1"
    case "$target" in
        */node_modules/*|*/node_modules|*/.git/*|*/.git|*/bin/*|*/bin|*/obj/*|*/obj|*/venv/*|*/venv|*/.venv/*|*/.venv|*/__pycache__/*|*/__pycache__)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

_oops_new_snapshot_id() {
    local ts rand
    ts="$(date +"%Y%m%dT%H%M%S")"
    rand="$(LC_ALL=C tr -dc 'a-f0-9' </dev/urandom | head -c 8)"
    printf '%s_%s\n' "$ts" "$rand"
}

_oops_write_manifest() {
    local snap_dir="$1" action="$2" orig="$3" dest="$4" payload="$5" is_dir="$6" has_payload="$7"
    local id created
    id="$(basename "$snap_dir")"
    created="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

    if command -v python3 >/dev/null 2>&1; then
        python3 - "$snap_dir/manifest.json" "$id" "$action" "$created" "$orig" "$dest" "$payload" "$is_dir" "$has_payload" <<'PY'
import json, sys
out_path, snap_id, action, created, orig, dest, payload, is_dir, has_payload = sys.argv[1:]
manifest = {
    "id": snap_id,
    "action": action,
    "created_at": created,
    "original_path": orig,
    "destination_path": dest,
    "payload_name": payload,
    "is_directory": is_dir == "true",
    "has_payload": has_payload == "true",
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, indent=2)
PY
    fi
}

rm() {
    if [ "${OOPS_BYPASS:-0}" = "1" ]; then
        command rm "$@"
        return $?
    fi

    local args=() targets=() parsing_opts=1
    for a in "$@"; do
        if [ "$parsing_opts" -eq 1 ] && [ "$a" = "--" ]; then
            parsing_opts=0
            args+=("$a")
        elif [ "$parsing_opts" -eq 1 ] && [ "${a#-}" != "$a" ]; then
            args+=("$a")
        else
            targets+=("$a")
        fi
    done

    local store root
    store="$(_oops_store_root)"
    root="$(_oops_home)"

    for t in "${targets[@]}"; do
        if [ ! -e "$t" ] && [ ! -L "$t" ]; then
            continue
        fi
        local abs
        abs="$(_oops_abs_path "$t")"
        case "$abs" in
            "$root"/*|"$root") continue ;;
        esac
        if _oops_is_ignored "$abs"; then
            printf '[oops] Skipping ignored path: %s\n' "$abs" >&2
            continue
        fi

        local snap_id snap_dir leaf is_dir="false"
        snap_id="$(_oops_new_snapshot_id)"
        snap_dir="$store/$snap_id"
        leaf="$(basename "$abs")"
        [ -d "$abs" ] && is_dir="true"

        mkdir -p "$snap_dir/payload"
        cp -a "$abs" "$snap_dir/payload/$leaf"
        _oops_write_manifest "$snap_dir" "delete" "$abs" "" "$leaf" "$is_dir" "true"
        printf '[oops] Snapshotted %s -> use '\''oops'\'' to restore\n' "$snap_id" >&2
    done

    command rm "$@"
}

oops-log() {
    local store
    store="$(_oops_store_root)"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$store" <<'PY'
import glob, json, os, sys
store = sys.argv[1]
entries = sorted(glob.glob(os.path.join(store, "*", "manifest.json")), reverse=True)
if not entries:
    print("No snapshots found.")
    sys.exit(0)
print(f"{'ID':<26} {'ACTION':<8} {'CREATED':<22} ORIGINAL PATH")
for p in entries:
    with open(p, encoding="utf-8") as f:
        m = json.load(f)
    print(f"{m.get('id',''):<26} {m.get('action',''):<8} {m.get('created_at',''):<22} {m.get('original_path','')}")
PY
    else
        ls -1r "$store"
    fi
}

oops() {
    local store force=0 target_id=""
    store="$(_oops_store_root)"
    while [ $# -gt 0 ]; do
        case "$1" in
            -f|--force) force=1; shift ;;
            *) target_id="$1"; shift ;;
        esac
    done

    local snap_dir=""
    if [ -n "$target_id" ]; then
        snap_dir="$store/$target_id"
    else
        local latest
        latest="$(ls -1r "$store" 2>/dev/null | head -n 1)"
        [ -n "$latest" ] && snap_dir="$store/$latest"
    fi

    if [ -z "$snap_dir" ] || [ ! -f "$snap_dir/manifest.json" ]; then
        printf '[oops] No snapshot found to undo.\n' >&2
        return 1
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        printf '[oops] python3 is required to read manifest.json.\n' >&2
        return 1
    fi

    local action orig dest payload
    action="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("action",""))' "$snap_dir/manifest.json")"
    orig="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("original_path",""))' "$snap_dir/manifest.json")"
    dest="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("destination_path",""))' "$snap_dir/manifest.json")"
    payload="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("payload_name",""))' "$snap_dir/manifest.json")"

    if [ -e "$orig" ] && [ "$force" -ne 1 ]; then
        printf '[oops] Target already exists: %s (re-run with oops -f to overwrite)\n' "$orig" >&2
        return 1
    fi

    mkdir -p "$(dirname "$orig")"
    if [ "$action" = "delete" ]; then
        cp -a "$snap_dir/payload/$payload" "$orig"
        printf '[oops] Restored %s\n' "$orig"
    elif [ "$action" = "move" ] || [ "$action" = "rename" ]; then
        command mv "$dest" "$orig"
        printf '[oops] Reverted %s -> %s\n' "$action" "$orig"
    fi

    OOPS_BYPASS=1 command rm -rf "$snap_dir"
}

oops-clear() {
    local store
    store="$(_oops_store_root)"
    OOPS_BYPASS=1 command rm -rf "$store"/*
    printf '[oops] Cleared snapshot store.\n'
}
