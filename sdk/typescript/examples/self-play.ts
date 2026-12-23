// Let the engine play itself for a few plies, then print the PGN.
import { EpsilonClient } from "@epsilon-records/chess-sdk";

const { EPSILON_API_URL: baseUrl, EPSILON_API_KEY: apiKey } = process.env;
const client = new EpsilonClient({ ...(baseUrl && { baseUrl }), ...(apiKey && { apiKey }) });

// The API keeps no game state, so the caller holds the move list.
const moves: string[] = [];
while (moves.length < 10) {
  const { bestmove } = await client.bestmove({ moves, depth: 2 });
  if (bestmove === "0000") break;
  moves.push(bestmove);
}
console.log((await client.exportPgn({ moves })).pgn);
