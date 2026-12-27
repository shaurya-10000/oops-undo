import filecmp
import json
import os
import secrets
import subprocess
import sys
import shutil
from datetime import datetime, timezone

import oops_store as store


def write(folder, manifest):
    temp = os.path.join(folder, "manifest.tmp")
    with open(temp, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
    os.replace(temp, os.path.join(folder, "manifest.json"))


def record(source, final, settings):
    overwrite = os.path.islink(final) or os.path.isfile(final)
    if overwrite:
        snap_id = store.save(final, settings)  # raises if it cannot be backed up
    else:
        snap_id = f"{datetime.now():%Y%m%dT%H%M%S%f}_{secrets.token_hex(4)}"
        os.makedirs(os.path.join(store.STORE, snap_id))
    write(os.path.join(store.STORE, snap_id), {
        "id": snap_id, "action": "move",
        "created_at": datetime.now(timezone.utc).isoformat(),
        "original_path": source, "destination_path": final,
        "payload_name": os.path.basename(final if overwrite else source),
        "is_directory": os.path.isdir(source), "has_payload": overwrite})
    return snap_id, source, final, overwrite


def unchanged(path, backup):
    if os.path.islink(backup):
        return os.path.islink(path) and os.readlink(path) == os.readlink(backup)
    return os.path.isfile(path) and filecmp.cmp(path, backup, shallow=False)


def main(args):
    paths, options = [], True
    for arg in args:
        if options and arg == "--":
            options = False
        elif options and arg.startswith("-") and len(arg) > 1:
            if not set(arg[1:]) <= set("finv"):
                raise OSError(f"mv option {arg} is not supported (use OOPS_BYPASS=1 mv ...)")
        else:
            paths.append(arg)

    records = []
    if len(paths) >= 2:
        sources, target = paths[:-1], paths[-1]
        into = os.path.isdir(target)
        if into or len(sources) == 1:
            settings = store.config()
            if len(sources) > settings["MaxSnapshots"]:
                raise OSError("too many files to record in one move")
            try:
                for item in sources:
                    if not os.path.lexists(item):
                        continue
                    source = os.path.abspath(item)
                    final = os.path.abspath(
                        os.path.join(target, os.path.basename(source)) if into else target)
                    if os.path.exists(final) and os.path.samefile(source, final):
                        continue
                    records.append(record(source, final, settings))
            except BaseException:
                for snap_id, *_ in records:
                    shutil.rmtree(os.path.join(store.STORE, snap_id), ignore_errors=True)
                raise

    code = subprocess.call(["mv", *args])

    # Drop records for moves that never happened and left the destination untouched.
    for snap_id, source, final, overwrite in records:
        folder = os.path.join(store.STORE, snap_id)
        backup = os.path.join(folder, "payload", os.path.basename(final))
        if os.path.lexists(source) and (not overwrite or unchanged(final, backup)):
            shutil.rmtree(folder, ignore_errors=True)
        elif os.path.lexists(final):
            with open(os.path.join(folder, "manifest.json"), encoding="utf-8") as f:
                manifest = json.load(f)
            manifest["fingerprint"] = store.fingerprint(final)
            write(folder, manifest)

    for old in list(store.entries())[store.config()["MaxSnapshots"]:]:
        shutil.rmtree(os.path.join(store.STORE, old["id"]), ignore_errors=True)
    return code


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, shutil.Error, ValueError) as error:
        print(f"[oops] Nothing moved: {error}", file=sys.stderr)
        sys.exit(1)