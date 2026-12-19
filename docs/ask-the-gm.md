# Ask the GM on Mac

Expand **Ask the GM** beside the board during a casual game or in Game Analysis.
Choose a suggested question or type your own and press Command-Return. This is
coaching help, including against the computer. Clocks keep running. Competitive
sessions and running engine matches have no access. The current app runs local
games only. Rated and online sessions must use the restricted GameModel context.

Each answer stays with the original ply. **Board changed** marks an older
position. Select a move or square for a read-only board preview. **Stop** ends
generation and **Retry** repeats the question on its original board with the
currently selected provider. Starting another game clears the conversation.

**On this Mac** uses Apple Foundation Models when built with the framework and
available on macOS 26 or later. On macOS 14 and other unsupported configurations
the panel still gives Epsilon's short search, score from the mover's perspective
when available, and Procedure explanation. This also works if a provider fails.
The model's strategic interpretation can be wrong. Epsilon replays each proposed
line from the answer's position before showing it. Illegal or malformed lines
are withheld. Legality doesn't prove a tactic or establish a mistake.

Cloud use is optional and may cost money. Select Anthropic or OpenAI and enter
your own key. Use **Keychain** to save, load or forget it. Otherwise keys stay
in memory. The app asks once per provider per session before sending a question,
the previous exchange if from that provider at the same position, FEN, turn,
ply, up to eight recent moves, legal moves, search line, score and explanation.
PGN headers, comments, notes and player identities aren't added. Anything you
type into the question itself is included.
