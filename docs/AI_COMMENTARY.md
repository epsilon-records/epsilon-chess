# AI commentary for Mac practice

Untimed solo games speak committed moves automatically using the Mac speech synthesizer, including the first computer move. Offline speech and captions need no account or network. **Stop** silences this game. **Voice settings** offers offline speech, captions only or explicit cloud setup. Turn off automatic commentary in **Settings → Game** to stay silent across games. A new game discards cloud credentials and follows the offline preference. Competitive games, clocks, two-player games, engine matches and review are excluded. Never use commentary to assist with an outside game.

In Rune, use **Silence** above the board to stop commentary for the game,
**Speak** to resume locally, or **Tools → Captions** for silent text. Open
**Board → Voice settings** for the same provider controls as SwiftUI.

## Optional cloud speech

1. Supply your own OpenAI key with Chat Completions access. The default is gpt-4.1. Use a chat model that can return a single digit within 16 completion tokens.
2. Supply your own ElevenLabs key with voice read and speech permissions and a 20-character premade voice ID licensed for your use. Confirm your rights. The app checks the returned ID and premade category before every synthesis. It rejects clones, shared voices and unknown categories. It cannot verify your contract. Never impersonate anyone.
3. Choose **Allow cloud requests and start AI voice**. Requests may incur charges. Stop disables commentary, cancels playback and drops the active configuration. A replacement game requires fresh opt-in. Cancellation cannot recall data already sent or reverse charges.

Keys are entered in secure fields for the session, never saved by the app. Each goes only to its own provider over HTTPS. The app rejects redirects. ElevenLabs receives a voice lookup and then the selected script for eleven_multilingual_v2. OpenAI receives a fixed direction and three locally constructed script choices about one move with storage disabled. Neither receives a FEN, full history, clock, account name, notes, engine path, raw analysis or score. Consecutive requests may reveal moves over time. Provider retention and billing terms apply.

The model directs delivery by selecting an approved script. Only local text can become a caption or speech. Epsilon explanations use the committed decision source and optionally its decisive Procedure step, with move facts from the legal pre-move position. Human moves and externally configured replies (including possible fallback) get play-by-play only. Quick replies queue offline speech and replace the caption. They can cancel pending cloud work before a request starts. Provider, validation or playback startup failure leaves local captions on and disables cloud requests until re-enabled.

## Verification

Run the macOS Swift validation workflow. CommentaryTests uses injected transports and requires no accounts. For an offline UI check, use local captions, play a move, review an earlier ply, return to live play, and press Stop. Check that captions clear on review and stay off after Stop. Check that a new timed game disables the control. Live billing, voice entitlement and audio quality require separate authorized testing.
