import assert from "node:assert/strict";
import { test } from "node:test";
import { EpsilonClient, EpsilonValidationError, LIMITS } from "@epsilon-records/chess-sdk";
import type { ApiErrorCode, SearchRequest } from "@epsilon-records/chess-sdk";
import { fixtures, operations, schemaRef, spec, violations } from "./contract.ts";

/** A client whose fetch records requests and answers `{}`. */
function recorder() {
  const sent: { method: string; path: string; body: unknown; authorization: string | null }[] = [];
  const client = new EpsilonClient({
    apiKey: "test-key",
    fetch: async (url, init) => {
      sent.push({
        method: init!.method!.toLowerCase(),
        path: new URL(String(url)).pathname,
        body: init!.body === undefined ? undefined : JSON.parse(String(init!.body)),
        authorization: (init!.headers as Headers).get("authorization"),
      });
      return new Response("{}");
    },
  });
  return { client, sent };
}

const contractOperations = Object.entries(
  spec.paths as Record<string, Record<string, Record<string, unknown>>>,
).flatMap(([path, methods]) =>
  Object.entries(methods).map(([method, operation]) => ({ path, method, ...operation })),
) as {
  path: string;
  method: string;
  operationId: string;
  requestBody?: { $ref: string };
  security?: unknown[];
}[];

test("every contract operation has a method that calls its route", async () => {
  assert.deepEqual(
    contractOperations.map((o) => o.operationId).sort(),
    Object.keys(operations).sort(),
  );
  for (const { operationId, method, path, requestBody } of contractOperations) {
    const { client, sent } = recorder();
    await operations[operationId]!(client);
    assert.equal(sent.length, 1);
    assert.deepEqual([sent[0]!.method, sent[0]!.path], [method, path]);
    if (requestBody) {
      const schema = `${requestBody.$ref}/content/application~1json/schema`;
      assert.deepEqual(violations(schema, sent[0]!.body), [], operationId);
    } else {
      assert.equal(sent[0]!.body, undefined);
    }
  }
});

test("local validation agrees with the contract's request schemas", async () => {
  const token = "x".repeat(16);
  const common: unknown[] = [
    {},
    null,
    [],
    "e4",
    { fen: "x" },
    { fen: "" },
    { fen: null },
    { fen: 1 },
    { fen: "x".repeat(128) },
    { fen: "x".repeat(129) },
    { moves: [] },
    { moves: null },
    { moves: "e4" },
    { moves: ["e4", "e7e5"] },
    { moves: [""] },
    { moves: [1] },
    { moves: [null] },
    { moves: ["e 4"] },
    { moves: ["e4\n"] },
    { moves: ["\u0000"] },
    { moves: ["\u007f"] },
    { moves: [token] },
    { moves: [token + "x"] },
    { moves: Array(256).fill("e4") },
    { moves: Array(257).fill("e4") },
    { unknown: 1 },
    { move: "e4" },
    { move: "" },
    { move: 4 },
    { move: null },
    { move: token + "x" },
    { move: "e4", moves: ["d4"], fen: "x" },
    { move: "e4", depth: 1 },
  ];
  const limits = ["depth", "movetimeMs", "nodes", "elo"].flatMap((field) => {
    const { minimum, maximum } = spec.components.schemas.SearchRequest.properties[field];
    return [minimum - 1, minimum, maximum, maximum + 1, minimum + 0.5, String(minimum), null].map(
      (value) => ({ [field]: value }),
    );
  });
  const cases = [
    ...common,
    ...limits,
    { depth: 1, movetimeMs: 1 },
    { depth: 1, nodes: 1, elo: 1500 },
  ];

  for (const [operationId, schema] of [
    ["position", "PositionRequest"],
    ["legalMoves", "PositionRequest"],
    ["evaluate", "PositionRequest"],
    ["exportPgn", "PositionRequest"],
    ["applyMove", "MoveRequest"],
    ["analyze", "SearchRequest"],
    ["bestmove", "SearchRequest"],
  ] as const) {
    let accepted = 0;
    for (const request of cases) {
      const { client, sent } = recorder();
      const label = `${operationId} ${JSON.stringify(request)?.slice(0, 80)}`;
      // `applyMove(null)` must reach the client, so bypass the table's default.
      const call = (client as unknown as Record<string, (request?: unknown) => Promise<unknown>>)[
        operationId
      ]!(request);
      if (violations(schemaRef(schema), request).length === 0) {
        await call;
        assert.deepEqual(sent[0]!.body, request, label);
        accepted++;
      } else {
        await assert.rejects(call, EpsilonValidationError, label);
        assert.equal(sent.length, 0, label);
      }
    }
    assert.ok(accepted > 0 && accepted < cases.length);
  }
});

test("exported limits match the contract", () => {
  const { PositionRequest, SearchRequest, MoveToken } = spec.components.schemas;
  const range = (field: string) => {
    const { minimum, maximum } = SearchRequest.properties[field];
    return [minimum, maximum];
  };
  assert.equal(LIMITS.maxFenBytes, PositionRequest.properties.fen.maxLength);
  assert.equal(LIMITS.maxMoves, PositionRequest.properties.moves.maxItems);
  assert.equal(LIMITS.maxMoveBytes, MoveToken.maxLength);
  assert.deepEqual([LIMITS.minDepth, LIMITS.maxDepth], range("depth"));
  assert.deepEqual([LIMITS.minMovetimeMs, LIMITS.maxMovetimeMs], range("movetimeMs"));
  assert.deepEqual([LIMITS.minNodes, LIMITS.maxNodes], range("nodes"));
  assert.deepEqual([LIMITS.minElo, LIMITS.maxElo], range("elo"));
});

test("recorded server replies satisfy the contract", () => {
  for (const [name, { path, request, response }] of Object.entries(fixtures)) {
    const operation = spec.paths[path][request ? "post" : "get"];
    const { $ref } = operation.responses["200"].content["application/json"].schema;
    assert.deepEqual(violations($ref, response), [], name);
  }
});

test("sends the API key to exactly the routes the contract secures", async () => {
  const { type, scheme } = spec.components.securitySchemes.bearerAuth;
  assert.deepEqual(Object.keys(spec.components.securitySchemes), ["bearerAuth"]);
  assert.deepEqual([type, scheme], ["http", "bearer"]);
  assert.deepEqual(spec.security, [{}, { bearerAuth: [] }]);
  for (const { operationId, security = spec.security } of contractOperations) {
    const { client, sent } = recorder();
    await operations[operationId]!(client);
    const expected = security.length ? "Bearer test-key" : null;
    assert.equal(sent[0]!.authorization, expected, operationId);
  }
});

test("the contract still has no pagination, idempotency or webhooks", () => {
  // The docs call these not applicable. If this fails, the SDK needs new features.
  assert.equal(spec.webhooks, undefined);
  for (const operation of contractOperations as Record<string, unknown>[]) {
    for (const key of ["callbacks", "parameters"]) {
      assert.equal(operation[key], undefined, `${operation.operationId} ${key}`);
    }
  }
});

test("types reject what the contract forbids", () => {
  // Checked by `npm run typecheck`; an unused @ts-expect-error fails it.
  const ok: SearchRequest[] = [{}, { depth: 3, nodes: 10 }, { movetimeMs: 5, elo: 1500 }];
  // @ts-expect-error depth and movetimeMs are mutually exclusive
  const both: SearchRequest = { depth: 3, movetimeMs: 5 };
  const unauthorized: ApiErrorCode = "unauthorized";
  // @ts-expect-error not a v1 error code
  const code: ApiErrorCode = "nope";
  assert.ok(ok && both && code && unauthorized);
});
