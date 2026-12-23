import type { ApiErrorCode } from "./types.js";

/** Base class of every error the SDK throws. */
export class EpsilonError extends Error {
  override name = "EpsilonError";
}

/** Invalid client options or request. Nothing was sent. */
export class EpsilonValidationError extends EpsilonError {
  override name = "EpsilonValidationError";
  /** The offending option or request field, for example `depth` or `moves[3]`. */
  readonly field: string;

  constructor(field: string, problem: string) {
    super(`${field} ${problem}`);
    this.field = field;
  }
}

/** No complete HTTP response arrived. The underlying error, if any, is `cause`. */
export class EpsilonTransportError extends EpsilonError {
  override name = "EpsilonTransportError";
}

/** The client-side `timeoutMs` elapsed. A server-side timeout is an `EpsilonApiError`. */
export class EpsilonTimeoutError extends EpsilonTransportError {
  override name = "EpsilonTimeoutError";
  readonly timeoutMs: number;

  constructor(timeoutMs: number) {
    super(`request timed out after ${timeoutMs} ms`);
    this.timeoutMs = timeoutMs;
  }
}

/** The caller's `AbortSignal` fired. `cause` is the signal's reason. */
export class EpsilonAbortError extends EpsilonTransportError {
  override name = "EpsilonAbortError";

  constructor(reason: unknown) {
    super("request was aborted", { cause: reason });
  }
}

/** Details shared by errors that carry an HTTP response. */
export interface HttpErrorDetails {
  status: number;
  headers: Headers;
  body: string;
}

/**
 * A non-2xx response. Thrown as is when the body is not an API error, which
 * usually means a proxy answered instead of the API.
 */
export class EpsilonHttpError extends EpsilonError {
  override name = "EpsilonHttpError";
  readonly status: number;
  readonly headers: Headers;
  /** The raw response body. */
  readonly body: string;

  constructor(details: HttpErrorDetails, message = `unexpected HTTP status ${details.status}`) {
    super(message);
    this.status = details.status;
    this.headers = details.headers;
    this.body = details.body;
  }
}

/** A structured `{error: {code, message}}` reply from the API. */
export class EpsilonApiError extends EpsilonHttpError {
  override name = "EpsilonApiError";
  /** One of the v1 codes. Other strings are possible if a later server adds codes. */
  readonly code: ApiErrorCode | (string & {});

  constructor(details: HttpErrorDetails, code: string, message: string) {
    super(details, message);
    this.code = code;
  }
}

/** A 2xx response whose body is not the documented JSON object. */
export class EpsilonResponseError extends EpsilonHttpError {
  override name = "EpsilonResponseError";
}
