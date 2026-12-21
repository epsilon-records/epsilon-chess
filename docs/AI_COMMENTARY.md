# Mac game commentary

Choose **Game → Commentary → Start GM Commentary** for the current game or **Captions Only** for text. **Automatic Speech** remembers your preference across games. Speech starts automatically by default. Use **Settings → Sound** to change the default, adjust the frequency or preview a rook sacrifice. **Stop** clears the queue and silences the current game. Speech uses 14 bundled AI-generated IM Levy Rozman calls with a built-in macOS voice as a fallback.

Commentary covers local casual play against a computer, including clocks, and computer matches. Two-player, competitive and review positions generate no calls. Online and rated play are outside this local feature. Never use commentary to assist with another game.

## What gets called

Only committed moves qualify. The local script describes what happened without giving a next move, variation or raw score. Routine opening, developing and checking moves stay quiet. The native depth-three move classifier runs for commentary even with badges hidden.

The procedure separates quiet moves, checks and attacks. An attack earns tempo only when it creates or preserves a forcing threat that the opponent must answer; ordinary captures and low-value attacks are not tempo. Routine checks and ordinary attacks remain silent unless another pivotal, blunder, brilliance or sacrifice criterion applies.

- **Highlights** covers checkmates, proven sacrifices, missed mates, Great saves and blunders (at least 200 adjusted centipawns lost). A sacrifice call requires every legal reply to take the offered piece. Alongside the forced mate proof, the classifier recognizes a best move that holds at least equality when the main line takes the piece and the static exchange loses at least 150 centipawns. This includes giving up a rook for a bishop to set up a fork. If a legal reply can decline, the script calls it an offer. Brilliant remains the queen-specific forced mate badge.
- **Balanced** also explains promotions, en passant, Epsilon forks, pins and skewers, and mistakes that swing a clear edge to equality or worse. A swing crosses equality with at least 120 centipawns of advantage on one side. A missed win requires a forced mate in the search and a played score of zero or worse. Shallow evaluations are estimates.
- **More** uses the same criteria as Balanced with closer spacing. Normal spacing is six, four or two half-moves respectively. Decisive moments can break the spacing rule.

One line plays at a time. A quick reply leaves its caption and speech intact. One waiting slot favors the bigger moment, then the newer move. Waiting calls more than two half-moves behind expire. Review clears queued calls and captions. Playing speech finishes unless you stop it, undo the spoken move, change games or quit.

## Offline commentary clips

The Mac app checks the bundled resources for a short IM Levy Rozman call for each event. The caption shows just the move commentary, regardless of which voice plays. Missing clips and clips that cannot start use the built-in voice. The game never contacts a speech service.

Run `python3 scripts/levy_commentary.py` to preview all lines offline. To produce a clip with permission and an approved budget, set `FISH_API_KEY` in a private rendering environment with ffprobe installed. From a separate staging directory run `python3 /path/to/scripts/levy_commentary.py --render sacrifice-rook`. This makes one billable request to Fish Audio with a fixed script. Check account usage before retrying any failed request. Audition each result for pronunciation, pacing and clipping before copying the approved MP3 with its original filename into `Sources/ChessCore/Resources/` for packaging.
