import type { components } from "./schema.js";

type Schemas = components["schemas"];

/** Lets callers pass `readonly` move arrays, which the generated types reject. */
type Request<T> = Omit<T, "moves"> & {
  /** SAN or UCI moves replayed from the start FEN, in order. */
  moves?: readonly string[];
};

/** Position to replay: an optional six-field FEN, then optional moves. */
export type PositionRequest = Request<Schemas["PositionRequest"]>;
/** A position plus the single legal move to apply to it. */
export type MoveRequest = Request<Schemas["MoveRequest"]>;
/**
 * A position plus optional search limits. The contract makes `depth` and
 * `movetimeMs` mutually exclusive, which the generated type cannot express.
 */
export type SearchRequest = Request<Omit<Schemas["SearchRequest"], "depth" | "movetimeMs">> &
  (
    | { depth?: number; movetimeMs?: undefined }
    | { depth?: undefined; movetimeMs?: number }
  );

export type HealthResponse = Schemas["HealthResponse"];
export type PositionState = Schemas["PositionState"];
export type LegalMovesResponse = Schemas["LegalMovesResponse"];
export type MoveResponse = Schemas["MoveResponse"];
export type AnalyzeResponse = Schemas["AnalyzeResponse"];
export type BestMoveResponse = Schemas["BestMoveResponse"];
export type EvalBreakdown = Schemas["EvalBreakdown"];
export type PgnResponse = Schemas["PgnResponse"];
/** The OpenAPI 3.1 document served by the API. */
export type OpenApiDocument = Record<string, unknown>;

export type Move = Schemas["Move"];
export type Piece = Schemas["Piece"];
export type GameResult = Schemas["Result"];
export type DrawClaim = Schemas["DrawClaim"];
export type HistoryItem = Schemas["HistoryItem"];
export type Opening = Schemas["Opening"];
export type Reading = Schemas["Reading"];
export type Decision = Schemas["Decision"];
export type StepNote = Schemas["StepNote"];
export type ScorePair = Schemas["ScorePair"];
export type EvalTerms = Schemas["EvalTerms"];

export type ErrorResponse = Schemas["ErrorResponse"];
/** Error codes defined by API v1. */
export type ApiErrorCode = ErrorResponse["error"]["code"];
