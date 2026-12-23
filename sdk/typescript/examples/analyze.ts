// Explain the engine's choice: node examples/analyze.ts ["<FEN>"]
import { EpsilonApiError, EpsilonClient } from "@epsilon-records/chess-sdk";

const { EPSILON_API_URL: baseUrl, EPSILON_API_KEY: apiKey } = process.env;
const client = new EpsilonClient({ ...(baseUrl && { baseUrl }), ...(apiKey && { apiKey }) });
const fen = process.argv[2] ?? "6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1";

try {
  const { decision, state } = await client.analyze({ fen, depth: 3 });
  if (decision) {
    console.log(`${decision.san}: ${decision.summary}`);
    for (const note of decision.notes) console.log(`  ${note.step}. ${note.title}: ${note.text}`);
  } else {
    console.log(state.result?.text ?? "The game is over.");
  }
} catch (error) {
  if (!(error instanceof EpsilonApiError)) throw error;
  console.error(`${error.code} (HTTP ${error.status}): ${error.message}`);
  process.exitCode = 1;
}
