# Game library storage and recovery

Completed games stay in the library until you delete them. There is no fixed
count limit.

## Where the data lives on Mac

| Copy | Location | Written |
| --- | --- | --- |
| Legacy library | Preferences key `archivedGames.v1` | Never changed after migration |
| Current library | Preferences key `archivedGames.v2` | Every archive or delete |
| Recovery file | `~/Library/Application Support/Epsilon Chess/library-recovery.json` | Before every `archivedGames.v2` write |

The recovery file is replaced atomically and read back before preferences
change. If the app stops between the two writes, the next launch finds that they
differ, keeps both and pauses saving. **Use recovery file…** restores the file,
after exporting any current library. **Export** then **Reset** keeps the version
in preferences. If preferences were lost entirely, recovery also restores the
legacy bytes. It never replaces a legacy library that differs.

Reset and rollback need a verified export first. The recovery file itself is
refused as an export destination.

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
