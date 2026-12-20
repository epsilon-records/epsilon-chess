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

## Local coaching

By default, each **Ask** or **Retry** checks Ollama on this Mac after Epsilon
prepares its evidence. To skip Ollama entirely, turn on **Use engine only**.
Changing this setting stops any pending answer. The setting persists across
launches. Turn it off and ask again to resume automatic discovery.

Epsilon shows its short search, score from the mover's perspective when
available, and Procedure explanation even if Ollama is unavailable.
The model chooses which locally computed facts to show. The app renders
Procedure and side-specific explanations, withholds free-form model text and
only shows moves that replay legally and match the start of the engine line.
Square previews are restricted to that line. A short search can miss tactics.

To use Ollama, start a current Ollama server on this Mac with an installed
chat model. Epsilon checks installed tags in case-sensitive alphabetical order
and uses the first local model that reports text completion support. It skips
remote entries, cloud tags and models with unknown capabilities. **Retry**
checks again after a model is installed or removed.

The app contacts only `127.0.0.1:11434` and requests the `:local` model variant
for capability checks and chat. Older servers without local selection may
return an error. Epsilon never downloads a model or asks
for an API key. For additional protection, disable cloud features in Ollama
with [local-only mode](https://docs.ollama.com/faq#how-can-i-disable-ollamas-cloud-features).

The selected model receives your question, the preceding exchange if completed at the same
position with that model, FEN, turn, ply, up to eight recent moves, legal moves,
search line, score and explanation. PGN headers, comments, notes and player
identities aren't added. Anything typed into the question itself is included.
