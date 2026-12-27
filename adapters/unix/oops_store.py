import json
import os
import secrets
import shutil
import sys
from datetime import datetime, timezone

HOME = os.path.abspath(os.environ.get("OOPS_HOME") or os.path.join(os.path.expanduser("~"), ".oops"))
STORE = os.path.join(HOME, "snapshots")


def config():
    values = {"MaxSnapshotMB": 256, "MaxSnapshots": 50,
              "IgnoreNames": ["node_modules", ".git", "bin", "obj", "venv", ".venv", "__pycache__"]}
    try:
        with open(os.path.join(HOME, "config.json"), encoding="utf-8-sig") as f:
            user = json.load(f)
        for key, default in list(values.items()):
            value = user.get(key)
            if type(value) is type(default) and (key == "IgnoreNames" or value > 0):
                values[key] = value
    except FileNotFoundError:
        pass
    except (ValueError, AttributeError):
        print("[oops] Invalid config.json; using defaults.", file=sys.stderr)
    return values


def size(path):
    if os.path.islink(path) or not os.path.isdir(path):
        return os.lstat(path).st_size
    return sum(os.lstat(os.path.join(root, name)).st_size
               for root, _, files in os.walk(path) for name in files)


def fingerprint(path):
    info = os.lstat(path)
    if os.path.isdir(path) and not os.path.islink(path):
        return [info.st_ino]
    return [info.st_size, info.st_mtime_ns]


def copy(source, target):
    if os.path.isdir(source) and not os.path.islink(source):
        shutil.copytree(source, target, symlinks=True)
    elif os.path.islink(source) or os.path.isfile(source):
        shutil.copy2(source, target, follow_symlinks=False)
    else:
        raise OSError(f"unsupported file type: {source}")


def remove(path):
    if os.path.isdir(path) and not os.path.islink(path):
        shutil.rmtree(path)
    else:
        os.remove(path)


def entries():
    if not os.path.isdir(STORE):
        return
    for name in sorted(os.listdir(STORE), reverse=True):
        manifest = os.path.join(STORE, name, "manifest.json")
        if not os.path.isfile(manifest):
            continue
        try:
            with open(manifest, encoding="utf-8-sig") as f:
                entry = json.load(f)
            if entry["id"] != name or not entry["action"] or not entry["original_path"]:
                raise ValueError("bad manifest")
        except (OSError, ValueError, KeyError, TypeError):
            print(f"[oops] Skipping damaged snapshot {name}", file=sys.stderr)
            continue
        yield entry


def save(path, settings):
    if set(path.split(os.sep)) & set(settings["IgnoreNames"]):
        raise OSError(f"{path} is on the ignore list")
    if HOME.startswith(path.rstrip(os.sep) + os.sep):
        raise OSError(f"{path} contains the snapshot store")
    if size(path) > settings["MaxSnapshotMB"] * 1024 * 1024:
        raise OSError(f"{path} exceeds {settings['MaxSnapshotMB']} MB")

    snap_id = f"{datetime.now():%Y%m%dT%H%M%S%f}_{secrets.token_hex(4)}"
    folder = os.path.join(STORE, snap_id)
    name = os.path.basename(path)
    try:
        os.makedirs(os.path.join(folder, "payload"))
        copy(path, os.path.join(folder, "payload", name))
        manifest = {"id": snap_id, "action": "delete",
                    "created_at": datetime.now(timezone.utc).isoformat(),
                    "original_path": path, "destination_path": None, "payload_name": name,
                    "is_directory": os.path.isdir(path), "has_payload": True}
        temp = os.path.join(folder, "manifest.tmp")
        with open(temp, "w", encoding="utf-8") as f:
            json.dump(manifest, f, indent=2)
        os.replace(temp, os.path.join(folder, "manifest.json"))
    except BaseException:
        shutil.rmtree(folder, ignore_errors=True)
        raise
    return snap_id


def snapshot(args):
    targets, recursive, options = [], False, True
    for arg in args:
        if options and arg == "--":
            options = False
        elif options and arg.startswith("-") and len(arg) > 1:
            recursive |= arg == "--recursive" or (not arg.startswith("--") and bool({"r", "R"} & set(arg)))
        else:
            targets.append(arg)

    paths = []
    for target in targets:
        if not os.path.lexists(target) or os.path.basename(target.rstrip(os.sep)) in (".", ".."):
            continue
        if os.path.isdir(target) and not os.path.islink(target) and not recursive:
            continue
        path = os.path.abspath(target)
        if path != HOME and not path.startswith(HOME + os.sep):
            paths.append(path)

    settings = config()
    if len(paths) > settings["MaxSnapshots"]:
        raise OSError(f"{len(paths)} targets exceed the limit of {settings['MaxSnapshots']} snapshots")

    saved = []
    try:
        for path in paths:
            saved.append(save(path, settings))
    except BaseException:
        for snap_id in saved:
            shutil.rmtree(os.path.join(STORE, snap_id), ignore_errors=True)
        raise

    for old in list(entries())[settings["MaxSnapshots"]:]:
        shutil.rmtree(os.path.join(STORE, old["id"]))
    for snap_id in saved:
        print(f"[oops] Snapshotted {snap_id}", file=sys.stderr)


def undo(args):
    force = any(a in ("-f", "--force") for a in args)
    wanted = next((a for a in args if not a.startswith("-")), None)
    entry = next((e for e in entries() if wanted in (None, e["id"])), None)
    if not entry:
        raise OSError("nothing to undo")

    folder = os.path.join(STORE, entry["id"])
    original, destination = entry["original_path"], entry.get("destination_path")
    payload = os.path.join(folder, "payload", entry["payload_name"])
    moved = entry["action"] in ("move", "rename")

    if entry["has_payload"] and not os.path.lexists(payload):
        raise OSError("backup is missing")
    if moved and not os.path.lexists(destination):
        raise OSError(f"{destination} no longer exists")
    if moved and not force and entry.get("fingerprint") not in (None, fingerprint(destination)):
        raise OSError(f"{destination} changed since it was moved (use oops -f)")

    aside = None
    if os.path.lexists(original):
        if not force:
            raise OSError(f"{original} already exists (use oops -f)")
        aside = f"{original}.oops-old-{secrets.token_hex(8)}"
        os.rename(original, aside)

    try:
        os.makedirs(os.path.dirname(original), exist_ok=True)
        if moved:
            shutil.move(destination, original)
            if entry["has_payload"]:
                copy(payload, destination)
        else:
            staging = f"{original}.oops-new-{secrets.token_hex(8)}"
            try:
                copy(payload, staging)
                os.rename(staging, original)
            finally:
                if os.path.lexists(staging):
                    remove(staging)
    except BaseException:
        if aside:
            if not moved and os.path.lexists(original):
                remove(original)
            if not os.path.lexists(original):
                os.rename(aside, original)
        raise

    if aside:
        remove(aside)
    shutil.rmtree(folder)
    print(f"[oops] Undid {entry['action']}: {original}")


def log(_):
    for e in entries():
        print(f"{e['id']}  {e['action']:<6}  {e['original_path']}")


def clear(_):
    shutil.rmtree(STORE, ignore_errors=True)


if __name__ == "__main__":
    try:
        {"snapshot": snapshot, "undo": undo, "log": log, "clear": clear}[sys.argv[1]](sys.argv[2:])
    except (OSError, shutil.Error, ValueError) as error:
        print(f"[oops] {error}", file=sys.stderr)
        sys.exit(1)
