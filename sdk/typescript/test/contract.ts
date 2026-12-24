// Shared by the offline and live tests: the committed OpenAPI contract as validators.
import { readFileSync } from "node:fs";
import { Ajv2020 } from "ajv/dist/2020.js";
import type { EpsilonClient } from "@epsilon-records/chess-sdk";

const read = (path: string) => JSON.parse(readFileSync(new URL(path, import.meta.url), "utf8"));

// scripts/check_openapi.py keeps this file identical to openapi.yaml.
export const spec = read("../../../api/openapi.json");

const ajv = new Ajv2020({ strict: false, allErrors: true });
ajv.addSchema(spec, "api");

export function violations(ref: string, value: unknown): string[] {
  const validate = ajv.getSchema(`api${ref}`);
  if (!validate) throw new Error(`no schema at ${ref}`);
  validate(value);
  return (validate.errors ?? []).map((e) => `${e.instancePath} ${e.message}`);
}

export const schemaRef = (name: string) => `#/components/schemas/${name}`;

export interface Fixture {
  path: string;
  request: Record<string, unknown> | null;
  response: Record<string, unknown>;
}

/** Real replies recorded from epsilon-api. */
export const fixtures: Record<string, Fixture> = read("./fixtures/responses.json");

/** One call per operation, keyed by the contract's operationId. */
export const operations: Record<
  string,
  (client: EpsilonClient, request?: unknown) => Promise<unknown>
> = {
  health: (c) => c.health(),
  openapi: (c) => c.openapi(),
  position: (c, r) => c.position(r as Parameters<EpsilonClient["position"]>[0]),
  legalMoves: (c, r) => c.legalMoves(r as Parameters<EpsilonClient["legalMoves"]>[0]),
  applyMove: (c, r) =>
    c.applyMove(
      r === undefined ? { move: "e4" } : (r as Parameters<EpsilonClient["applyMove"]>[0]),
    ),
  analyze: (c, r) => c.analyze(r as Parameters<EpsilonClient["analyze"]>[0]),
  bestmove: (c, r) => c.bestmove(r as Parameters<EpsilonClient["bestmove"]>[0]),
  evaluate: (c, r) => c.evaluate(r as Parameters<EpsilonClient["evaluate"]>[0]),
  exportPgn: (c, r) => c.exportPgn(r as Parameters<EpsilonClient["exportPgn"]>[0]),
};
