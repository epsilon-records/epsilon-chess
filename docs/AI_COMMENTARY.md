# Mac game commentary

At first use, the Engine Reasoning pane asks whether to speak key moments. **Speak** enables free offline speech for casual games. **Stay silent** keeps it off. An existing automatic commentary preference counts as an answer. The prompt leaves the board usable while you decide.

Open **Game → Commentary → Voice Settings** or **Voice settings** in Engine Reasoning. Both open the same controls. Choose offline speech, captions only or optional cloud speech for this game. The automatic offline toggle applies to future games. **Stop** in the submenu or beside the caption clears the queue and silences this game. A new game discards cloud credentials and follows the offline preference.

Commentary covers local casual play against a computer, including clocks, and computer matches. Two-player, competitive and review positions generate no calls. Online and rated play are outside this local feature. Never use commentary to assist with another game.

## What gets called

Only committed moves qualify. The local script describes what happened without giving a next move, variation or raw score. Routine opening, developing and checking moves stay quiet. The native depth-three move classifier runs for commentary even with badges hidden.

- **Highlights** covers checkmates, proven sacrifices, missed mates, Great saves and blunders (at least 200 adjusted centipawns lost). A sacrifice call requires every legal reply to take the offered piece. Alongside the forced mate proof, the classifier recognizes a best move that holds at least equality when the main line takes the piece and the static exchange loses at least 150 centipawns. This includes giving up a rook for a bishop to set up a fork. If a legal reply can decline, the script calls it an offer. Brilliant remains the queen-specific forced mate badge.
- **Balanced** also explains promotions, en passant, Epsilon forks, pins and skewers, and mistakes that swing a clear edge to equality or worse. A swing crosses equality with at least 120 centipawns of advantage on one side. A missed win requires a forced mate in the search and a played score of zero or worse. Shallow evaluations are estimates.
- **More** uses the same criteria as Balanced with closer spacing. Normal spacing is six, four or two half-moves respectively. Decisive moments can break the spacing rule.

One line plays at a time. A quick reply leaves its caption and speech intact. One waiting slot favors the bigger moment, then the newer move. Waiting calls more than two half-moves behind expire. Switching voice modes cancels pending cloud preparation and retains the current caption. Review clears the caption and queued calls. A stale request or an arriving checkmate frees the queue immediately, even if a provider has yet to reply. Already playing speech finishes. Undoing the spoken move, Stop, changing games or quitting can interrupt audio.

## Optional cloud speech

1. Supply an OpenAI key with Chat Completions access. The default is gpt-4.1. The model must return one digit within 16 completion tokens.
2. Supply an ElevenLabs key with voice read and speech permissions and a 20-character premade voice ID licensed for your use. Confirm your rights. The app checks the returned ID and premade category before every synthesis. It rejects clones, shared voices and unknown categories. It cannot verify your contract. Never impersonate anyone.
3. Choose **Allow cloud requests and start AI voice**. Requests may incur charges. Stop drops the active configuration. Cancellation cannot recall data already sent or reverse charges.

Keys stay in memory and go only to their own provider over HTTPS. The app rejects redirects. ElevenLabs receives a voice lookup and the selected local script with expressive settings for eleven_multilingual_v2. OpenAI receives fixed directions and three local script choices with storage disabled. Neither receives a FEN, full history, clock, account name, notes, engine path, raw analysis or score. Consecutive requests may reveal moves over time. Provider retention and billing terms apply. Provider, validation or playback startup failure leaves captions on and disables cloud requests until re-enabled.

## Verification

Run `cargo test --manifest-path engine/Cargo.toml --lib quality::` and the macOS Swift validation workflow. CommentaryTests uses scripted games, simulated playback completions and injected network responses. No accounts are required. On a Mac, check rapid replies, review, takeback, Stop, keyboard navigation and VoiceOver in both appearances. Listen for pace and transitions with an installed English voice. Live billing and voice entitlement require separate authorized testing.
