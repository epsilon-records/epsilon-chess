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
  (client: EpsilonClient, request?: any) => Promise<unknown>
> = {
  health: (c) => c.health(),
  openapi: (c) => c.openapi(),
  position: (c, r) => c.position(r),
  legalMoves: (c, r) => c.legalMoves(r),
  applyMove: (c, r) => c.applyMove(r ?? { move: "e4" }),
  analyze: (c, r) => c.analyze(r),
  bestmove: (c, r) => c.bestmove(r),
  evaluate: (c, r) => c.evaluate(r),
  exportPgn: (c, r) => c.exportPgn(r),
};
