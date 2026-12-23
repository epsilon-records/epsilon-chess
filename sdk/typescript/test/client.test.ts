import assert from "node:assert/strict";
import { createServer, type RequestListener } from "node:http";
import type { AddressInfo } from "node:net";
import { test, type TestContext } from "node:test";
import { inspect } from "node:util";
import {
  EpsilonAbortError,
  EpsilonApiError,
  EpsilonClient,
  EpsilonError,
  EpsilonHttpError,
  EpsilonResponseError,
  EpsilonTimeoutError,
  EpsilonTransportError,
  EpsilonValidationError,
} from "@epsilon-records/chess-sdk";
import { fixtures, operations, spec } from "./contract.ts";

/** Starts a loopback server, so these tests exercise the real global fetch. */
async function serve(t: TestContext, listener: RequestListener): Promise<string> {
  const server = createServer(listener);
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  t.after(() => {
    server.closeAllConnections();
    server.close();
  });
  return `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
}

const replying = (status: number, body: string, headers = {}) =>
  new EpsilonClient({ fetch: async () => new Response(body, { status, headers }) });

async function failure<T extends EpsilonError>(
  promise: Promise<unknown>,
  type: new (...args: never[]) => T,
): Promise<T> {
  const error = await promise.then(
    () => assert.fail("expected a rejection"),
    (e: unknown) => e,
  );
  assert.ok(error instanceof type, inspect(error));
  assert.equal(error.name, type.name);
  assert.equal(error.constructor, type);
  assert.ok(error instanceof EpsilonError);
  return error;
}

test("round-trips recorded replies over HTTP", async (t) => {
  let reply: unknown;
  let seen: Record<string, unknown> = {};
  const baseUrl = await serve(t, async (req, res) => {
    let body = "";
    for await (const chunk of req) body += chunk;
    seen = { path: req.url, body: body && JSON.parse(body), type: req.headers["content-type"] };
    res.end(JSON.stringify(reply));
  });
  const client = new EpsilonClient({ baseUrl });
  for (const [name, { path, request, response }] of Object.entries(fixtures)) {
    reply = response;
    const operation = operations[name.replace("Finished", "")]!;
    assert.deepEqual(await operation(client, request ?? undefined), response);
    assert.deepEqual(seen, {
      path,
      body: request ?? "",
      type: request ? "application/json" : undefined,
    });
  }
  reply = spec;
  assert.deepEqual(await client.openapi(), spec);
});

test("maps every contract error code to EpsilonApiError", async () => {
  const codes: string[] =
    spec.components.schemas.ErrorResponse.properties.error.properties.code.enum;
  for (const code of [...codes, "future_code"]) {
    const body = JSON.stringify({ error: { code, message: "why" } });
    const error = await failure(replying(422, body, { "x-id": "7" }).position(), EpsilonApiError);
    assert.ok(error instanceof EpsilonHttpError);
    assert.deepEqual(
      [error.code, error.message, error.status, error.body, error.headers.get("x-id")],
      [code, "why", 422, body, "7"],
    );
  }
});

test("other non-2xx replies are EpsilonHttpError", async () => {
  for (const body of ["<h1>Bad gateway</h1>", "", "null", "[]", '{"error":"x"}', '{"error":{}}']) {
    const error = await failure(replying(502, body).health(), EpsilonHttpError);
    assert.deepEqual([error.status, error.body], [502, body]);
  }
});

test("2xx replies that are not JSON objects are EpsilonResponseError", async () => {
  for (const body of ["<html>", "", "null", "[]", "1", '{"cut":']) {
    const error = await failure(replying(200, body).health(), EpsilonResponseError);
    assert.deepEqual([error.status, error.body], [200, body]);
  }
});

test("redirects are reported, not followed", async (t) => {
  const paths: string[] = [];
  const baseUrl = await serve(t, (req, res) => {
    paths.push(req.url!);
    res.writeHead(307, { location: "/elsewhere" }).end();
  });
  const error = await failure(new EpsilonClient({ baseUrl }).position(), EpsilonHttpError);
  assert.equal(error.status, 307);
  assert.deepEqual(paths, ["/v1/position"]);
});

test("does not retry", async () => {
  let calls = 0;
  const fetch = async () => {
    calls++;
    return Response.json({ error: { code: "busy", message: "retry shortly" } }, { status: 429 });
  };
  await failure(new EpsilonClient({ fetch }).bestmove(), EpsilonApiError);
  assert.equal(calls, 1);
});

test("connection failures and truncated bodies are transport errors", async (t) => {
  const baseUrl = await serve(t, (req, res) => {
    if (req.url === "/v1/health") return void req.socket.destroy();
    res.writeHead(200, { "content-length": "100" });
    res.write("{", () => req.socket.destroy());
  });
  const client = new EpsilonClient({ baseUrl });
  assert.ok((await failure(client.health(), EpsilonTransportError)).cause);
  assert.ok((await failure(client.position(), EpsilonTransportError)).cause);
});

test("times out while waiting for headers or the body", { timeout: 10_000 }, async (t) => {
  const baseUrl = await serve(t, (req, res) => {
    if (req.url !== "/v1/health") res.writeHead(200).write("{");
  });
  const client = new EpsilonClient({ baseUrl, timeoutMs: 50 });
  assert.equal((await failure(client.health(), EpsilonTimeoutError)).timeoutMs, 50);
  const error = await failure(client.position({}, { timeoutMs: 60 }), EpsilonTimeoutError);
  assert.equal(error.timeoutMs, 60);
  assert.ok(error instanceof EpsilonTransportError);
});

test("aborts before and during a request", { timeout: 10_000 }, async (t) => {
  const controller = new AbortController();
  const reason = new Error("user left");
  let requests = 0;
  const baseUrl = await serve(t, () => {
    requests++;
    controller.abort(reason);
  });
  const client = new EpsilonClient({ baseUrl, timeoutMs: null });
  const { signal } = controller;
  assert.equal((await failure(client.analyze({}, { signal }), EpsilonAbortError)).cause, reason);
  assert.equal((await failure(client.analyze({}, { signal }), EpsilonAbortError)).cause, reason);
  assert.equal(requests, 1);
});

test("limits an injected fetch that ignores its signal", { timeout: 10_000 }, async () => {
  const signals: AbortSignal[] = [];
  const client = new EpsilonClient({
    timeoutMs: 20,
    fetch: (_, init) => {
      signals.push(init!.signal!);
      return new Promise(() => {});
    },
  });
  await failure(client.health(), EpsilonTimeoutError);
  assert.equal(signals[0]!.aborted, true);
});

test("removes its abort listener after each request", async () => {
  const { signal } = new AbortController();
  let listeners = 0;
  const add = signal.addEventListener.bind(signal);
  const remove = signal.removeEventListener.bind(signal);
  signal.addEventListener = (...args: Parameters<typeof add>) => (listeners++, add(...args));
  signal.removeEventListener = (...args: Parameters<typeof remove>) => (
    listeners--,
    remove(...args)
  );
  await replying(200, "{}").health({ signal });
  assert.equal(listeners, 0);
});

test("merges headers and keeps the JSON headers", async () => {
  let sent = new Headers();
  const client = new EpsilonClient({
    headers: { Authorization: "Bearer a", "X-Client": "1", "Content-Type": "text/plain" },
    fetch: async (_, init) => {
      sent = init!.headers as Headers;
      return new Response("{}");
    },
  });
  await client.position({}, { headers: new Headers({ authorization: "Bearer b" }) });
  assert.deepEqual(Object.fromEntries(sent), {
    accept: "application/json",
    authorization: "Bearer b",
    "content-type": "application/json",
    "x-client": "1",
  });
  await client.health();
  assert.equal(sent.get("authorization"), "Bearer a");
});

test("authenticates with an API key, which a per-call header overrides", async () => {
  let sent = new Headers();
  const fetch = async (_: unknown, init?: RequestInit) => {
    sent = init!.headers as Headers;
    return new Response("{}");
  };
  const client = new EpsilonClient({ apiKey: "k3y", fetch });
  await client.evaluate();
  assert.equal(sent.get("authorization"), "Bearer k3y");
  await client.evaluate({}, { headers: { authorization: "Basic x" } });
  assert.equal(sent.get("authorization"), "Basic x");
  assert.throws(
    () => new EpsilonClient({ apiKey: "k3y", headers: { Authorization: "Basic x" } }),
    EpsilonValidationError,
  );
});

test("does not reveal credentials", async () => {
  assert.doesNotMatch(
    inspect(new EpsilonClient({ apiKey: "s3cret" }), { showHidden: true }),
    /s3cret/,
  );
  for (const apiKey of ["", "s3cret key", "s3cret\n", "s3cret\u00e9", "s3cret".repeat(100)]) {
    assert.throws(
      () => new EpsilonClient({ apiKey }),
      (e) =>
        e instanceof EpsilonValidationError && e.field === "apiKey" && !/s3cret/.test(inspect(e)),
    );
  }
  const client = new EpsilonClient({ headers: { authorization: "Bearer s3cret" } });
  assert.doesNotMatch(inspect(client, { showHidden: true }) + JSON.stringify(client), /s3cret/);
  const headers = { authorization: "s3cret\nx: y" };
  assert.throws(
    () => new EpsilonClient({ headers }),
    (e) => e instanceof EpsilonValidationError && !/s3cret/.test(inspect(e)),
  );
  const error = await failure(client.health({ headers }), EpsilonValidationError);
  assert.equal(error.field, "headers");
});

test("handles base URLs", async () => {
  const requested = async (baseUrl?: string | URL) => {
    let url = "";
    const fetch = async (input: unknown) => ((url = String(input)), new Response("{}"));
    await new EpsilonClient({ ...(baseUrl && { baseUrl }), fetch }).health();
    return url;
  };
  assert.equal(await requested(), "http://127.0.0.1:8787/v1/health");
  assert.equal(await requested("https://example.test/"), "https://example.test/v1/health");
  assert.equal(
    await requested(new URL("https://example.test/chess//")),
    "https://example.test/chess/v1/health",
  );
  for (const baseUrl of ["", "/v1", "ftp://x", "http://u:p4ss@x", "http://x?q=1", "http://x#h"]) {
    assert.throws(
      () => new EpsilonClient({ baseUrl }),
      (e) =>
        e instanceof EpsilonValidationError && e.field === "baseUrl" && !/p4ss/.test(inspect(e)),
      baseUrl,
    );
  }
});

test("rejects invalid timeouts and names the bad field", async () => {
  for (const timeoutMs of [0, -1, 1.5, NaN, Infinity, 2 ** 31]) {
    assert.throws(() => new EpsilonClient({ timeoutMs }), EpsilonValidationError);
    await failure(replying(200, "{}").health({ timeoutMs }), EpsilonValidationError);
  }
  const error = await failure(
    replying(200, "{}").position({ moves: ["e4", "e 5"] }),
    EpsilonValidationError,
  );
  assert.equal(error.field, "moves[1]");
});

test("ignores undefined request fields", async () => {
  let body: unknown;
  const fetch = async (_: unknown, init?: RequestInit) => ((body = init!.body), new Response("{}"));
  await new EpsilonClient({ fetch }).analyze({ depth: 2, movetimeMs: undefined });
  assert.equal(body, '{"depth":2}');
});
