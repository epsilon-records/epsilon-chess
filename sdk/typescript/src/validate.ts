import { EpsilonValidationError } from "./errors.js";
import type { MoveRequest, PositionRequest, SearchRequest } from "./types.js";

/** Request limits from the v1 contract, checked before anything is sent. */
export const LIMITS = Object.freeze({
  maxFenBytes: 128,
  maxMoves: 256,
  maxMoveBytes: 16,
  minDepth: 1,
  maxDepth: 16,
  minMovetimeMs: 1,
  maxMovetimeMs: 30_000,
  minNodes: 1,
  maxNodes: 2_000_000,
  minElo: 1_000,
  maxElo: 2_400,
});

type Fields = Record<string, unknown>;

const byteLength = (text: string) => new TextEncoder().encode(text).length;

function text(field: string, value: unknown, maxBytes: number): void {
  if (typeof value !== "string") throw new EpsilonValidationError(field, "must be a string");
  if (value === "") throw new EpsilonValidationError(field, "must not be empty");
  if (byteLength(value) > maxBytes) {
    throw new EpsilonValidationError(field, `must not exceed ${maxBytes} bytes`);
  }
}

function moveToken(field: string, value: unknown): void {
  text(field, value, LIMITS.maxMoveBytes);
  if (/[\s\p{Cc}]/u.test(value as string)) {
    throw new EpsilonValidationError(field, "must not contain whitespace or control characters");
  }
}

function integer(field: string, value: unknown, min: number, max: number): void {
  if (!Number.isInteger(value) || (value as number) < min || (value as number) > max) {
    throw new EpsilonValidationError(field, `must be an integer from ${min} to ${max}`);
  }
}

const CHECKS: Record<string, (value: unknown) => void> = {
  fen: (value) => text("fen", value, LIMITS.maxFenBytes),
  moves: (value) => {
    if (!Array.isArray(value)) throw new EpsilonValidationError("moves", "must be an array");
    if (value.length > LIMITS.maxMoves) {
      throw new EpsilonValidationError("moves", `must not exceed ${LIMITS.maxMoves} entries`);
    }
    // Index explicitly: forEach would skip holes, which JSON turns into null.
    for (let i = 0; i < value.length; i++) moveToken(`moves[${i}]`, value[i]);
  },
  move: (value) => moveToken("move", value),
  depth: (value) => integer("depth", value, LIMITS.minDepth, LIMITS.maxDepth),
  movetimeMs: (value) => integer("movetimeMs", value, LIMITS.minMovetimeMs, LIMITS.maxMovetimeMs),
  nodes: (value) => integer("nodes", value, LIMITS.minNodes, LIMITS.maxNodes),
  elo: (value) => integer("elo", value, LIMITS.minElo, LIMITS.maxElo),
};

/** Checks the request's fields and returns its JSON. `undefined` fields count as absent. */
function serialize(request: unknown, allowed: readonly string[]): string {
  if (typeof request !== "object" || request === null || Array.isArray(request)) {
    throw new EpsilonValidationError("request", "must be an object");
  }
  const body: Fields = {};
  for (const [field, value] of Object.entries(request)) {
    if (value === undefined) continue;
    if (!allowed.includes(field)) throw new EpsilonValidationError(field, "is not a known field");
    const check = CHECKS[field];
    if (!check) throw new EpsilonValidationError(field, "is not a known field");
    check(value);
    body[field] = value;
  }
  if (allowed.includes("move") && !("move" in body)) {
    throw new EpsilonValidationError("move", "is required");
  }
  if ("depth" in body && "movetimeMs" in body) {
    throw new EpsilonValidationError("depth", "and movetimeMs are mutually exclusive");
  }
  return JSON.stringify(body);
}

export const positionBody = (request: PositionRequest) => serialize(request, ["fen", "moves"]);
export const moveBody = (request: MoveRequest) => serialize(request, ["fen", "moves", "move"]);
export const searchBody = (request: SearchRequest) =>
  serialize(request, ["fen", "moves", "depth", "movetimeMs", "nodes", "elo"]);
