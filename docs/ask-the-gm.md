# Ask the GM on Mac

Expand **Ask the GM** beside the board during a casual game or in Game Analysis.
Choose a suggested question or type your own and press Command-Return. This is
coaching help, including against the computer. Clocks keep running. Competitive
sessions and running engine matches have no access. The current app runs local
games only. Rated and online sessions must use the restricted GameModel context.

Each answer stays with the original ply. **Board changed** marks an older
position. Moving away during an answer interrupts it immediately. Any partial
answer stays marked as interrupted when you return. Select **Retry** at the
original position to ask again. **Stop** ends generation. Select a move or
square for a read-only board preview.

Questions allow 600 characters and 2,400 UTF-8 bytes. Starting another game
clears the conversation.

## Enable AI Coaching

Epsilon always prepares engine evidence first. Ask and Retry can use a compatible
model already running on this Mac. They never download software or weights.
To set up local AI, expand **Ask the GM**, then choose **Enable AI Coaching**.
Review the model, download estimates and free space, then select **Allow downloads**
or **Cancel**. No Terminal, account or subscription is needed.

Epsilon uses physical memory to choose one [Qwen 3.5 tag](https://ollama.com/library/qwen3.5/tags).
The model download estimates below are rounded up. Setup also allows for Ollama
(239 MB if missing), unpacking and working space. Actual sizes can change.

| Physical memory | Local model | Estimated model download | Free space for setup |
| --- | --- | ---: | ---: |
| 8 to under 16 GiB | `qwen3.5:4b` | 4 GB | 8 GB |
| 16 to under 32 GiB | `qwen3.5:9b` | 8 GB | 12 GB |
| 32 GiB or more | `qwen3.5:27b` | 20 GB | 24 GB |

[Ollama supports macOS 14 or newer](https://docs.ollama.com/macos) on Apple
silicon and Intel (CPU only). Below 8 GiB, with elevated or unknown memory
pressure, or if setup or inference fails, Epsilon explains its own search.
The chat request limits context to 4,096 tokens, caps generation at 384 tokens
and requests unloading after use. The model may still run out of memory
when other apps are open.

### Setup previews

These native previews show the 9B setup with simulated download progress and an offline failure.

![Consent and disk requirements](images/gm-setup/consent.png)
![Model layer download and cancellation](images/gm-setup/progress.png)
![Offline retry](images/gm-setup/offline.png)

### Setup and privacy

- Epsilon reuses a running local Ollama server. Otherwise it checks Applications,
  your personal Applications folder and its own Application Support folder for
  Ollama. With approval, if missing, it downloads the official
  [Ollama 0.40.25 Mac ZIP](https://github.com/ollama/ollama/releases/tag/v0.40.25)
  to stage a private installation in `~/Library/Application Support/Epsilon Chess/Coaching`.
  It checks the archive length and SHA-256, verifies the app and command-line
  tool against the developer identity and asks Gatekeeper to assess the app.
  It never replaces an existing app or changes system permissions.
- Epsilon starts only the server, with cloud mode disabled and loopback binding.
  It uses [Ollama’s pull API](https://docs.ollama.com/api/pull) for missing
  weights after approval. Progress is per layer. **Cancel setup** stops the
  request. Completed files and cached partial layers can remain. **Retry setup**
  shows the approval step again. If disk space is tight, free space on the
  home volume and the model volume if you configured separate storage.
- Only setup downloads require internet. Epsilon talks to Ollama at
  `127.0.0.1:11434`, rejects redirects and remote model metadata and uses
  `:local` for model inspection, pull and chat. An existing server keeps its
  own settings. Use a trusted local Ollama installation. Older versions without
  local selection may fail. [Ollama’s local-only mode](https://docs.ollama.com/faq#how-can-i-disable-ollamas-cloud-features)
  can also disable cloud features for an existing installation.
- **Use engine only** skips Ollama, cancels setup and pending answers, and
  persists across launches. After successful setup, Ask can restart a verified
  server on later launches. Enabling engine-only mode revokes automatic startup.
  Turning engine-only mode off allows local discovery again.

### What the model sees

The model chooses which locally computed facts to show. The app renders
Procedure and side-specific explanations, withholds free-form model text and
only shows moves that replay legally and match the start of the engine line.
Square previews are restricted to that line. A short search can miss tactics.

The model receives your question, the preceding exchange if completed at the same
position and ply with that model, FEN, turn, ply, up to eight recent moves, legal moves,
search line, score and explanation. PGN headers, comments, notes and player
identities aren't added. Anything typed into the question itself is included.
