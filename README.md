# oops-undo

Undo accidental deletes in PowerShell, bash and zsh, plus moves and renames in PowerShell.

## Install

PowerShell 7 (add to `$PROFILE`):

    Import-Module C:\path\to\oops-undo\adapters\powershell\OopsUndo.psm1

bash or zsh (needs python3):

    source /path/to/oops-undo/adapters/unix/oops-undo.sh

## Use

| Command | Effect |
| --- | --- |
| `oops` | Undo the latest action |
| `oops -Force` / `oops -f` | Undo and overwrite what is there now |
| `oops-log` | List snapshots |
| `oops-clear` | Delete all snapshots |

If a backup cannot be made, the delete is refused. Bypass with `-BypassOops` (PowerShell) or `OOPS_BYPASS=1` (Unix).

## Limits

- Does not undo edits to file contents.
- Only catches commands run in a shell where it is loaded, not Explorer or other programs.
- Keeps the latest 50 snapshots by default, so a larger PowerShell pipeline delete cannot be fully undone.
- `Remove-Item` does not support `-Include`, `-Exclude` or `-Filter`.

## Test

    Invoke-Pester .\tests
    bash tests/test_unix.sh
