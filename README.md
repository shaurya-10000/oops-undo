<div align="center">

# &#8617;&#65039; oops-undo

**A safety net for your shell: deletes are backed up first, and refused if the backup fails.**

[![CI](https://github.com/shaurya-10000/oops-undo/actions/workflows/ci.yml/badge.svg)](https://github.com/shaurya-10000/oops-undo/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow?style=flat-square)](./LICENSE)
![PowerShell](https://img.shields.io/badge/PowerShell-7-5391FE?style=flat-square)
![Bash](https://img.shields.io/badge/Bash-Linux_|_macOS-4EAA25?style=flat-square&logo=gnubash&logoColor=white)
![Python](https://img.shields.io/badge/Python-3-3776AB?style=flat-square&logo=python&logoColor=white)

[Quick start](#quick-start) · [Commands](#commands) · [Architecture](#architecture) · [Limitations](#known-limitations)

</div>

---

## Overview

```powershell
PS> rm notes.txt
[oops] Snapshotted 20261227T195405439895_6daccd41
PS> oops
[oops] Undid delete: C:\work\notes.txt
```

| | |
| :--- | :--- |
| **What** | Wraps delete, move and rename so they can be undone. |
| **Why** | Shell deletes skip the Recycle Bin and Trash. |
| **Rule** | No backup, no delete. |

## Support

| Operation | PowerShell | bash on Linux and macOS |
| :--- | :---: | :---: |
| Undo delete | Yes | Yes |
| Undo move and rename | Yes | Yes, via `mv` |
| Undo several at once | `oops -Count 3` | Run `oops` repeatedly |
| Undo edits to file contents | No | No |

## Quick start

```bash
git clone https://github.com/shaurya-10000/oops-undo.git
```

**PowerShell 7**, from the cloned folder:

```powershell
if (-not (Test-Path $PROFILE)) { New-Item -ItemType File -Path $PROFILE -Force | Out-Null }
Add-Content $PROFILE "Import-Module '$PWD\adapters\powershell\OopsUndo.psm1'"
. $PROFILE
```

**bash** (needs `python3`), from the cloned folder:

```bash
echo "source '$PWD/adapters/unix/oops-undo.sh'" >> ~/.bashrc
source ~/.bashrc
```

## Commands

| Command | Effect |
| :--- | :--- |
| `oops` | Undo the latest action |
| `oops <id>` | Undo a specific snapshot |
| `oops -Force` / `oops -f` | Undo and replace what is there now |
| `oops-log` | List snapshots |
| `oops-clear` | Delete all snapshots |
| `oops-clear -OlderThanDays 7` | Delete old snapshots (PowerShell) |

To skip the backup on purpose:

```powershell
Remove-Item .\node_modules -Recurse -Force -BypassOops
```

```bash
OOPS_BYPASS=1 rm -rf node_modules
```

## Architecture

```mermaid
flowchart TD
    A[Delete command] --> B{Can it be backed up?}
    B -- No --> C[Refuse, file stays]
    B -- Yes --> D[Copy payload]
    D --> E[Write manifest last]
    E --> F[Delete original]
    F --> G[oops restores it]
```

### Design decisions

| Decision | Why | Trade-off |
| :--- | :--- | :--- |
| Fail closed | An undo tool must not lose data silently | Large or ignored paths need a bypass |
| Manifest written last | A half-made backup is never offered as a restore | Interrupted runs can leave unused folders |
| Forced undo sets the current item aside first | A failed restore can put it back | Needs an extra rename |
| Links are refused (PowerShell) | Avoids backing up or deleting the wrong target | Folders containing links need a bypass |

## Configuration

Stored in `~/.oops/config.json`. Set `OOPS_HOME` to move the store.

| Key | Default | Meaning |
| :--- | :--- | :--- |
| `MaxSnapshotMB` | 256 | Largest item that will be backed up |
| `MaxSnapshots` | 50 | Older snapshots are removed |
| `IgnoreNames` | `node_modules`, `.git`, `bin`, `obj`, `venv`, `.venv`, `__pycache__` | Never backed up, so deleting them needs a bypass |

```powershell
Set-OopsConfig -MaxSnapshotMB 512 -MaxSnapshots 100
```

## Project structure

```text
adapters/
  powershell/   OopsUndo.psm1, Store.ps1, Commands.ps1, Undo.ps1
  unix/         oops-undo.sh, oops_store.py
schemas/        manifest.schema.json
tests/          OopsUndo.Tests.ps1, test_unix.sh
.github/        workflows/ci.yml
```

## Testing

```powershell
Invoke-Pester .\tests
```

```bash
bash tests/test_unix.sh
```

Pester 5 or newer is required. CI runs ShellCheck, PSScriptAnalyzer, the Pester tests on Windows and the shell tests on Ubuntu and macOS.

## Security

Snapshots are unencrypted copies. A deleted `.env` or key stays in `~/.oops` until it is pruned or you run `oops-clear`.

## Known limitations

- Only commands in a shell that loaded the adapter are caught, not Explorer, Finder, editors or scripts run in a new process.
- Deleting more than `MaxSnapshots` items in one PowerShell pipeline loses the oldest backups. bash refuses such a delete.
- `Remove-Item` here does not support `-Include`, `-Exclude` or `-Filter`.
- zsh is not covered by the tests.

## License

Released under the [MIT license](./LICENSE).