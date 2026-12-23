# TypeScript SDK

`sdk/typescript` is a typed TypeScript/JavaScript client for the [REST API v1](api.md). It has
no runtime dependencies: it uses the platform's `fetch`. It is an ES module, tested on Node.js
22 and 24.

The package, `@epsilon-records/chess-sdk`, is not published to npm. Build it from the repository:

```sh
cd sdk/typescript
npm ci --ignore-scripts
npm run build
npm pack   # creates a .tgz that another project can `npm install`
```

## Quick start

Start the API as described in [api.md](api.md#run-locally), then:

```ts
import { EpsilonClient } from "@epsilon-records/chess-sdk";

const client = new EpsilonClient(); // http://127.0.0.1:8787

const state = await client.position({ moves: ["e4", "e5", "Nf3"] });
console.log(state.side, state.legal.length);

const { decision } = await client.analyze({ moves: ["e4", "e5"], depth: 4 });
console.log(decision?.san, decision?.summary);
```

Runnable examples are in [sdk/typescript/examples](../sdk/typescript/examples). After a build, run
`node examples/analyze.ts` or `node examples/self-play.ts` from `sdk/typescript` (Node.js 22.18 or
later). Set `EPSILON_API_URL` to use another server, and `EPSILON_API_KEY` if it requires a key.

## Methods

Methods are named after the contract's operation IDs.

| Method | Route | Returns |
| --- | --- | --- |
| `health()` | `GET /v1/health` | `HealthResponse` |
| `openapi()` | `GET /v1/openapi.json` | The OpenAPI document |
| `position(request?)` | `POST /v1/position` | `PositionState` |
| `legalMoves(request?)` | `POST /v1/legal-moves` | `LegalMovesResponse` |
| `applyMove(request)` | `POST /v1/move` | `MoveResponse` |
| `analyze(request?)` | `POST /v1/analyze` | `AnalyzeResponse`; `decision` is `null` when the game is over |
| `bestmove(request?)` | `POST /v1/bestmove` | `BestMoveResponse`; `bestmove` is `"0000"` when the game is over |
| `evaluate(request?)` | `POST /v1/eval` | `EvalBreakdown` |
| `exportPgn(request?)` | `POST /v1/pgn` | `PgnResponse` (export only) |

Requests take an optional `fen` (default: the start position) and optional `moves` in SAN or UCI.
`analyze` and `bestmove` also take `nodes`, `elo`, and either `depth` or `movetimeMs`, not both.
`bestmove` does not play its move: `state` describes the position that was searched.

## Configuration

```ts
const client = new EpsilonClient({
  baseUrl: "https://chess.example.com/api", // without /v1; a path prefix is kept
  timeoutMs: 10_000,
  apiKey: process.env.EPSILON_API_KEY,
  headers: { "X-Client": "my-app" },
  fetch: customFetch,
});
```

| Option | Default | Meaning |
| --- | --- | --- |
| `baseUrl` | `http://127.0.0.1:8787` | Server root |
| `timeoutMs` | `40000` | Limit for the whole exchange, or `null` for none. The default is longer than the server's own 35 s search limit. |
| `apiKey` | none | The server's [`EPSILON_API_KEY`](api.md#authentication), sent as `Authorization: Bearer` |
| `headers` | none | Extra headers for every request |
| `fetch` | global `fetch` | Replacement for tests, proxies or instrumentation |

The key is not sent to `health` and `openapi`, which the server never protects. A server without a key
ignores it. A missing or wrong key gives an `EpsilonApiError` with code `unauthorized`. If a gateway
needs credentials on every route, set `Authorization` in `headers` instead; setting both is an error.

Every method takes a final options argument with `signal`, `timeoutMs` and `headers` for that call:

```ts
const controller = new AbortController();
const pending = client.analyze({ movetimeMs: 5_000 }, { signal: controller.signal });
controller.abort();
```

Aborting or timing out stops the client from waiting. The server may still finish the search.

In a browser, the page's origin must be one the [server allows](api.md#browser-access). The API accepts
only the `Authorization` and `Content-Type` headers across origins, so other custom headers need a
proxy that permits them. A key used in a page is visible to that page's users.

## Errors

Every error extends `EpsilonError`:

| Class | When | Details |
| --- | --- | --- |
| `EpsilonValidationError` | An option or request breaks a contract limit; nothing was sent | `field` |
| `EpsilonTransportError` | No complete response arrived | `cause` |
| ↳ `EpsilonTimeoutError` | `timeoutMs` elapsed | `timeoutMs` |
| ↳ `EpsilonAbortError` | The caller's signal fired | `cause` is the signal's reason |
| `EpsilonHttpError` | A non-2xx reply without an API error, usually from a proxy | `status`, `headers`, `body` |
| ↳ `EpsilonApiError` | The API reported an error | also `code`, and the server's `message` |
| ↳ `EpsilonResponseError` | A 2xx reply that is not a JSON object | as `EpsilonHttpError` |

```ts
import { EpsilonApiError } from "@epsilon-records/chess-sdk";

try {
  await client.applyMove({ move: "Ke3" });
} catch (error) {
  if (error instanceof EpsilonApiError && error.code === "illegal_move") {
    console.log(error.message); // illegal move "Ke3" at ply 1
  } else {
    throw error;
  }
}
```

The SDK checks sizes, ranges and unknown fields locally, using the limits exported as `LIMITS`. The
server checks chess rules, such as whether a FEN or move is legal. Response fields are typed from the
contract but not checked at run time.

The SDK never retries or follows redirects. All routes are safe to repeat, so callers can retry
`busy` (429) after a short delay.

## Not applicable to this API

API v1 is stateless, so the SDK has no features for:

- **Pagination.** Every reply is complete and bounded.
- **Idempotency keys.** Requests change nothing on the server.
- **Webhooks.** The API never calls out.

A contract test fails if a later contract adds other security schemes, parameters, callbacks or webhooks.

## Development

```sh
cd sdk/typescript
npm ci --ignore-scripts
npm run generate         # after api/openapi.yaml changes: rewrites src/schema.ts
npm run build
npm run typecheck        # tests and examples, against the build
npm test                 # offline; tests the build
EPSILON_API_URL=http://127.0.0.1:8787 npm run test:live
```

The [workflow](../.github/workflows/sdk-typescript.yml) runs these checks, installs the packed package
in a clean project, and tests against an `epsilon-api` built from the same commit. It runs as part of
**Build and test**.
