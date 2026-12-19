# Game library storage and recovery

Completed games stay in the library until you delete them. There is no fixed
count limit.

## Where the data lives on Mac

| Copy | Location | Written |
| --- | --- | --- |
| Legacy library | Preferences key `archivedGames.v1` | Never changed after migration, only put back if missing |
| Current library | Preferences key `archivedGames.v2` | Every archive or delete |
| Recovery file | `~/Library/Application Support/Epsilon Chess/library-recovery.json` | Before every `archivedGames.v2` write |

The recovery file is replaced atomically and read back before preferences
change. If the app stops between the two writes, the next launch finds that they
differ, keeps both and pauses saving. The file is then newer. After **Save Without
Recovery File…** it is older. **Use Recovery File…** shows the number of games, the
latest date and the games missing from each copy. It restores the file after
exporting any current library. **Export** then **Reset** keeps the version
in preferences. If preferences were lost entirely, recovery also restores the
legacy bytes. It never replaces a legacy library that differs.

Reset, rollback and combining need a verified export first. The recovery file
itself is refused as an export destination.

If the recovery file cannot be read or written, the banner shows its location.
Fix the location and reopen the app, or choose **Save Without Recovery File…** to
save in preferences only until the app is reopened. The item is left unchanged.
Rollback requires a verified removal or absence of that file. If rollback fails,
fix the location and reopen the app before trying again.

## Restoring a backup

**Restore Library…** accepts a backup from **Back Up Library…** or an exported
legacy list, also on another Mac. Games already in the library stay, also after a
rollback, so restoring only adds games. A game you deleted returns if the backup contains it.

## Using an older app version after migration

Older versions read and write only the legacy library. If one changes it, the
next launch of a current version shows the current library, pauses saving and
offers **Combine Libraries…**. Combining first exports the current library, then
keeps every game from both. Games that share an ID but differ are both kept. Only
a PGN version dropped by 0.2.0 or 0.2.1 and the random suffix assigned to the
same conflict on different Macs are ignored.
Games deleted from only one library return. The legacy library is not changed.

A damaged legacy copy pauses saving but does not hide the current library. Export
and reset that copy to resume.

## Cost and limits

Every archive or delete encodes and writes the whole library on the main thread,
so the cost grows linearly with its size. Encoding alone, measured with synthetic
1 KiB games on a Linux development machine (optimized build, five runs):

| Games | Encoded size | Encoding median |
| ---: | ---: | ---: |
| 402 | 1.0 MB | 5 ms |
| 1,000 | 1.7 MB | 14 ms |
| 5,000 | 6.1 MB | 55 ms |

Each size includes a 400-game legacy backup. `testLargeLibraryWriteCost` prints
encoding and complete save times on Mac as `LIBRARY_COST`. It sets no time limit.
Libraries over 5,000 games are untested. Annotated games are larger than 1 KiB.

- The recovery file holds only the latest library. It is not a history and does
  not undo a deletion. Use **Back Up Library…** for that.
- Process termination is tested. Power loss and disk failure are not.
- Preferences offer no transaction across processes. Changes by another process
  are detected and pause saving, but two writers at the same instant can race.
- The recovery file covers the library, not the active or interrupted game.
- iOS has no recovery file.
