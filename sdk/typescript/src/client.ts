import {
  EpsilonAbortError,
  EpsilonApiError,
  EpsilonHttpError,
  EpsilonResponseError,
  EpsilonTimeoutError,
  EpsilonTransportError,
  EpsilonValidationError,
} from "./errors.js";
import type {
  AnalyzeResponse,
  BestMoveResponse,
  EvalBreakdown,
  HealthResponse,
  LegalMovesResponse,
  MoveRequest,
  MoveResponse,
  OpenApiDocument,
  PgnResponse,
  PositionRequest,
  PositionState,
  SearchRequest,
} from "./types.js";
import { moveBody, positionBody, searchBody } from "./validate.js";

export const DEFAULT_BASE_URL = "http://127.0.0.1:8787";
/** Longer than the server's default 35 s search limit, so its 504 reply arrives first. */
export const DEFAULT_TIMEOUT_MS = 40_000;
/** The longest delay JavaScript timers support. */
const MAX_TIMEOUT_MS = 2 ** 31 - 1;

export type HeaderValues = Record<string, string> | Headers;

export interface ClientOptions {
  /** Server root without `/v1`. A path prefix is kept. Defaults to `DEFAULT_BASE_URL`. */
  baseUrl?: string | URL;
  /** Limit for the whole exchange, body included. `null` disables it. */
  timeoutMs?: number | null;
  /** Replacement for the global `fetch`. */
  fetch?: typeof globalThis.fetch;
  /**
   * The server's `EPSILON_API_KEY`, sent as a bearer token on the routes that can
   * require it. Not sent to `health` and `openapi`, which are always public.
   */
  apiKey?: string;
  /** Extra headers for every request, for example those a proxy needs. */
  headers?: HeaderValues;
}

export interface RequestOptions {
  /** Cancels the request. */
  signal?: AbortSignal;
  /** Overrides the client's `timeoutMs`. */
  timeoutMs?: number | null;
  /** Added to the client's headers, replacing any with the same name. */
  headers?: HeaderValues;
}

function parseBaseUrl(value: string | URL): string {
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new EpsilonValidationError("baseUrl", "must be an absolute URL");
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    throw new EpsilonValidationError("baseUrl", "must use http or https");
  }
  if (url.username || url.password) {
    throw new EpsilonValidationError("baseUrl", "must not contain credentials; use headers");
  }
  if (url.search || url.hash) {
    throw new EpsilonValidationError("baseUrl", "must not contain a query or fragment");
  }
  return url.origin + url.pathname.replace(/\/+$/, "");
}

function checkTimeout(value: number | null): number | null {
  if (value !== null && !(Number.isInteger(value) && value >= 1 && value <= MAX_TIMEOUT_MS)) {
    throw new EpsilonValidationError(
      "timeoutMs",
      `must be null or an integer from 1 to ${MAX_TIMEOUT_MS}`,
    );
  }
  return value;
}

function mergeHeaders(base: HeaderValues | undefined, extra: HeaderValues | undefined): Headers {
  try {
    const merged = new Headers(base);
    new Headers(extra).forEach((value, name) => merged.set(name, value));
    return merged;
  } catch {
    // The platform's message can quote the value, which may be a credential.
    throw new EpsilonValidationError("headers", "contains an invalid name or value");
  }
}

/** Applies the server's own rule for keys. The error never contains the key. */
function bearer(apiKey: string): string {
  if (typeof apiKey !== "string" || !/^[!-~]{1,512}$/.test(apiKey)) {
    throw new EpsilonValidationError(
      "apiKey",
      "must be 1 to 512 printable ASCII characters without spaces",
    );
  }
  return `Bearer ${apiKey}`;
}

function parseJson(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
}

/** Client for the stateless Epsilon Chess REST API v1. It never retries. */
export class EpsilonClient {
  readonly baseUrl: string;
  readonly timeoutMs: number | null;
  // Private fields keep credentials out of console.log and JSON.stringify.
  readonly #headers: Headers;
  readonly #authorization: string | undefined;
  readonly #fetch: typeof globalThis.fetch;

  constructor(options: ClientOptions = {}) {
    this.baseUrl = parseBaseUrl(options.baseUrl ?? DEFAULT_BASE_URL);
    this.timeoutMs = checkTimeout(
      options.timeoutMs === undefined ? DEFAULT_TIMEOUT_MS : options.timeoutMs,
    );
    this.#headers = mergeHeaders(undefined, options.headers);
    if (options.apiKey !== undefined) {
      this.#authorization = bearer(options.apiKey);
      if (this.#headers.has("authorization")) {
        throw new EpsilonValidationError("apiKey", "conflicts with the Authorization header");
      }
    }
    // Browsers require fetch to be called without a foreign `this`.
    const fetch = options.fetch ?? globalThis.fetch;
    if (typeof fetch !== "function") {
      throw new EpsilonValidationError("fetch", "must be a function");
    }
    this.#fetch = (input, init) => fetch(input, init);
  }

  /** `GET /v1/health`: liveness and API version. */
  async health(options?: RequestOptions): Promise<HealthResponse> {
    return this.#send("/v1/health", undefined, options);
  }

  /** `GET /v1/openapi.json`: the served OpenAPI 3.1 contract. */
  async openapi(options?: RequestOptions): Promise<OpenApiDocument> {
    return this.#send("/v1/openapi.json", undefined, options);
  }

  /** `POST /v1/position`: replay a position and return the full engine state. */
  async position(request: PositionRequest = {}, options?: RequestOptions): Promise<PositionState> {
    return this.#send("/v1/position", positionBody(request), options);
  }

  /** `POST /v1/legal-moves`: legal moves and draw claims. */
  async legalMoves(
    request: PositionRequest = {},
    options?: RequestOptions,
  ): Promise<LegalMovesResponse> {
    return this.#send("/v1/legal-moves", positionBody(request), options);
  }

  /** `POST /v1/move`: apply one legal SAN or UCI move and return the new state. */
  async applyMove(request: MoveRequest, options?: RequestOptions): Promise<MoveResponse> {
    return this.#send("/v1/move", moveBody(request), options);
  }

  /** `POST /v1/analyze`: explain the engine's decision, or `null` once the game is over. */
  async analyze(request: SearchRequest = {}, options?: RequestOptions): Promise<AnalyzeResponse> {
    return this.#send("/v1/analyze", searchBody(request), options);
  }

  /**
   * `POST /v1/bestmove`: choose one move. `bestmove` is `0000` when none is legal.
   * The move is not applied: `state` is the searched position.
   */
  async bestmove(request: SearchRequest = {}, options?: RequestOptions): Promise<BestMoveResponse> {
    return this.#send("/v1/bestmove", searchBody(request), options);
  }

  /** `POST /v1/eval`: static classical evaluation breakdown. */
  async evaluate(request: PositionRequest = {}, options?: RequestOptions): Promise<EvalBreakdown> {
    return this.#send("/v1/eval", positionBody(request), options);
  }

  /** `POST /v1/pgn`: export a game as PGN. PGN input is not supported by the API. */
  async exportPgn(request: PositionRequest = {}, options?: RequestOptions): Promise<PgnResponse> {
    return this.#send("/v1/pgn", positionBody(request), options);
  }

  async #send<T>(
    path: string,
    body: string | undefined,
    { signal, timeoutMs = this.timeoutMs, headers: extra }: RequestOptions = {},
  ): Promise<T> {
    checkTimeout(timeoutMs);
    const headers = mergeHeaders(this.#headers, extra);
    headers.set("accept", "application/json");
    if (body !== undefined) {
      headers.set("content-type", "application/json");
      // The public routes are exactly the ones without a body. A per-call header wins.
      if (this.#authorization && !headers.has("authorization")) {
        headers.set("authorization", this.#authorization);
      }
    }
    if (signal?.aborted) throw new EpsilonAbortError(signal.reason);

    const controller = new AbortController();
    let timer: ReturnType<typeof setTimeout> | undefined;
    let onAbort: (() => void) | undefined;
    // Racing, rather than relying on fetch alone, also covers an injected fetch
    // that ignores its signal. Reject first so the typed error wins the race.
    const interrupted = new Promise<never>((_, reject) => {
      const stop = (error: EpsilonTransportError) => {
        reject(error);
        controller.abort(error);
      };
      onAbort = () => stop(new EpsilonAbortError(signal?.reason));
      signal?.addEventListener("abort", onAbort, { once: true });
      if (timeoutMs !== null) {
        timer = setTimeout(() => stop(new EpsilonTimeoutError(timeoutMs)), timeoutMs);
      }
    });
    try {
      return await Promise.race([
        this.#exchange<T>(this.baseUrl + path, {
          method: body === undefined ? "GET" : "POST",
          headers,
          ...(body !== undefined && { body }),
          // The API never redirects, and following one could forward custom headers.
          redirect: "manual",
          signal: controller.signal,
        }),
        interrupted,
      ]);
    } finally {
      clearTimeout(timer);
      if (onAbort) signal?.removeEventListener("abort", onAbort);
    }
  }

  async #exchange<T>(url: string, init: RequestInit): Promise<T> {
    let response: Response;
    let body: string;
    try {
      response = await this.#fetch(url, init);
      body = await response.text();
    } catch (cause) {
      throw new EpsilonTransportError("request failed before a complete response arrived", {
        cause,
      });
    }
    const details = { status: response.status, headers: response.headers, body };
    const json = parseJson(body);
    if (!response.ok) {
      const error = (json as { error?: { code?: unknown; message?: unknown } } | null | undefined)
        ?.error;
      if (typeof error?.code === "string" && typeof error.message === "string") {
        throw new EpsilonApiError(details, error.code, error.message);
      }
      throw new EpsilonHttpError(details);
    }
    if (typeof json !== "object" || json === null || Array.isArray(json)) {
      throw new EpsilonResponseError(details, "response body is not a JSON object");
    }
    return json as T;
  }
}
