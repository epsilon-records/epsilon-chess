# Draw offers in local casual games

After Epsilon moves, a confirmed tablebase draw gives the human an Accept or Decline choice. Moving also declines. Epsilon offers at most once per game session. You can still offer a draw on your own turn, including from a loaded ending. Only an exact draw accepts. A missing result or failed lookup leaves play running. Claims and automatic rule draws take precedence as usual. The agreement uses the same clock check as a manual response.

## Coverage and privacy

King and bishop versus king and knight works offline in either color orientation. For example, load `8/1B4k1/8/8/3K4/8/n7/8 w - - 0 1` and choose Offer Draw. For a counterexample, Black can mate immediately in `8/8/8/8/8/8/B7/K1k1n3 b - - 0 1`.

Settings → Game → Allow online tablebase lookups is off by default. Enabling it sends the current FEN, including side, en passant and counters, over HTTPS to the [Lichess standard tablebase](https://github.com/lichess-org/lila-tablebase#http-api) for other eligible positions with up to seven pieces. The service sees your IP address. Switching lookups off cancels pending requests and discards late replies, even if you immediately switch lookups back on. It cannot retract a position already sent. Requests use ephemeral sessions without cookies, caching or redirects. Only the root category `draw` qualifies. Castling rights, invalid setups, terminal positions, competitive games, two humans and engine matches are excluded. No probe influences move search.

## Reproducing the offline table

The checked-in Swift set stores every nonzero WDL entry in a symmetry-reduced legal domain. Swap colors to put the bishop on White's side, mirror the board along either axis and transpose as needed to put White's king in the a1-d1-d4 triangle. Pack six bits each for White king, Black king, bishop and knight (a1 = 0), then one bit for White to move. The generator enumerates that entire domain, including both turns, using [Fathom](https://github.com/jdart1/Fathom) and the [Syzygy WDL fixtures](https://github.com/niklasf/python-chess/tree/0ae24c0791c05276a67fa1f54b8170f051168ce3/data/syzygy/regular). WDL zero is drawn irrespective of the halfmove count. A nonzero value never triggers an agreement.

Run from the repository root in a fresh scratch directory for the dependencies. Fathom and the original files are only needed for regeneration.

```sh
set -eu
work=$(mktemp -d)
git clone https://github.com/jdart1/Fathom "$work/Fathom"
git -C "$work/Fathom" checkout c9c6fef0dddc05d2e242c183acf5833149ab676d
for table in KBvKN KBvK KNvK; do
    curl -fsSL "https://raw.githubusercontent.com/niklasf/python-chess/0ae24c0791c05276a67fa1f54b8170f051168ce3/data/syzygy/regular/$table.rtbw" -o "$work/$table.rtbw"
done
cc -O2 -pthread -I"$work/Fathom/src" scripts/kb-kn.c -o "$work/generate"
"$work/generate" "$work"
```

Expect 3,804,850 legal entries and 15 non-draws. Compare the printed keys with `DrawTablebase.nonDraws`. The KBvKN.rtbw SHA-256 is `1d0c01bfb86b5167103f5e46eaa9cfda8b614424cd7749b5e02539c850594bda`.
