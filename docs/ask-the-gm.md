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

**Apple** uses Apple Foundation Models when built with the framework and
available on macOS 26 or later. On macOS 14 and other unsupported configurations
the panel still gives Epsilon's short search, score from the mover's perspective
when available, and Procedure explanation. This also works if a provider fails.
The model's strategic interpretation can be wrong. Epsilon replays each proposed
line from the answer's position before showing it. Illegal or malformed lines
are withheld. Legality doesn't prove a tactic or establish a mistake.

For **Ollama**, run a current Ollama server on this Mac, install a chat model,
then select Ollama and choose the model. Use **Refresh local models** after
installing another model. The app contacts only `127.0.0.1:11434`, filters
remote entries and requests the `:local` model variant. Older servers without
local selection may return an error. Epsilon never downloads a model or asks
for an API key. For additional protection, disable cloud features in Ollama
with [local-only mode](https://docs.ollama.com/faq#how-can-i-disable-ollamas-cloud-features).

The selected model receives your question, the previous exchange at the same
position with that model, FEN, turn, ply, up to eight recent moves, legal moves,
search line, score and explanation. PGN headers, comments, notes and player
identities aren't added. Anything typed into the question itself is included.
