// Runs against a real server: EPSILON_API_URL=http://127.0.0.1:8787 npm run test:live
import assert from "node:assert/strict";
import { test } from "node:test";
import { EpsilonApiError, EpsilonClient } from "@epsilon-records/chess-sdk";
import { fixtures, operations, spec, violations } from "./contract.ts";

const baseUrl = process.env.EPSILON_API_URL;
if (!baseUrl) throw new Error("set EPSILON_API_URL to a running epsilon-api");
// Set EPSILON_API_KEY too when the server requires one.
const apiKey = process.env.EPSILON_API_KEY;
const client = new EpsilonClient({ baseUrl, ...(apiKey && { apiKey }) });

for (const [name, { path, request }] of Object.entries(fixtures)) {
  test(`${name} satisfies the contract`, async () => {
    const response = await operations[name.replace("Finished", "")]!(client, request ?? undefined);
    const operation = spec.paths[path][request ? "post" : "get"];
    const { $ref } = operation.responses["200"].content["application/json"].schema;
    assert.deepEqual(violations($ref, response), []);
  });
}

test("serves the committed contract", async () => {
  assert.deepEqual(await client.openapi(), spec);
});

test("bestmove returns the searched position, without applying the move", async () => {
  const moves = ["e4"];
  const { bestmove, state } = await client.bestmove({ moves, depth: 2 });
  assert.notEqual(bestmove, "0000");
  assert.deepEqual(state, await client.position({ moves }));
});

test("a server with a key rejects other callers", { skip: !apiKey }, async () => {
  for (const options of [{}, { apiKey: "wrong" }]) {
    const other: EpsilonClient = new EpsilonClient({ baseUrl, ...options });
    assert.equal((await other.health()).status, "ok");
    await assert.rejects(
      other.position(),
      (e) => e instanceof EpsilonApiError && e.code === "unauthorized" && e.status === 401,
    );
  }
});

test("reports real API errors", async () => {
  const cases = [
    [{ moves: ["Ke3"] }, "illegal_move", 422],
    [{ fen: "x" }, "invalid_fen", 400],
    [{ moves: ["f3", "e5", "g4", "Qh4#", "e4"] }, "game_over", 422],
  ] as const;
  for (const [request, code, status] of cases) {
    await assert.rejects(
      client.position(request),
      (e) => e instanceof EpsilonApiError && e.code === code && e.status === status,
    );
  }
});
