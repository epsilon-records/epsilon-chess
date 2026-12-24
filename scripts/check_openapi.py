"""Offline validation of the Epsilon Chess OpenAPI 3.1 contract.

Run from the repository root: python3 scripts/check_openapi.py
After editing api/openapi.yaml, add --write to regenerate both JSON copies.
Checks YAML/JSON parity, the website copy, authentication, internal references, route coverage and example fixtures
without network access or third-party OpenAPI tools.
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
YAML_PATH = ROOT / "api" / "openapi.yaml"
JSON_PATH = ROOT / "api" / "openapi.json"
SITE_PATH = ROOT / "public" / "api-docs" / "openapi.json"
PUBLIC_ROUTES = {"/v1/health", "/v1/openapi.json"}
EXPECTED_ROUTES = {
    ("/v1/health", "get"),
    ("/v1/openapi.json", "get"),
    ("/v1/position", "post"),
    ("/v1/legal-moves", "post"),
    ("/v1/move", "post"),
    ("/v1/analyze", "post"),
    ("/v1/bestmove", "post"),
    ("/v1/eval", "post"),
    ("/v1/pgn", "post"),
}


def fail(message: str) -> None:
    raise SystemExit(f"OpenAPI validation failed: {message}")


def resolve_ref(spec: dict, ref: str) -> dict:
    if not isinstance(ref, str) or not ref.startswith("#/"):
        fail(f"invalid $ref {ref!r}")
    current = spec
    for part in ref[2:].split("/"):
        if not isinstance(current, dict) or part not in current:
            fail(f"broken $ref {ref!r}")
        current = current[part]
    return current


def check_refs(spec: dict, value) -> None:
    if isinstance(value, dict):
        if "$ref" in value:
            resolve_ref(spec, value["$ref"])
        for child in value.values():
            check_refs(spec, child)
    elif isinstance(value, list):
        for child in value:
            check_refs(spec, child)


def check_type(value, expected) -> bool:
    if isinstance(expected, list):
        return any(check_type(value, item) for item in expected)
    return {
        "object": isinstance(value, dict),
        "array": isinstance(value, list),
        "string": isinstance(value, str),
        "integer": isinstance(value, int) and not isinstance(value, bool),
        "number": isinstance(value, (int, float)) and not isinstance(value, bool),
        "boolean": isinstance(value, bool),
        "null": value is None,
    }.get(expected, False)


def validate(spec: dict, value, schema: dict, path: str = "$") -> None:
    if "$ref" in schema:
        validate(spec, value, resolve_ref(spec, schema["$ref"]), path)
        return
    if "allOf" in schema:
        for part in schema["allOf"]:
            validate(spec, value, part, path)
    if "anyOf" in schema:
        if not any(valid(spec, value, part) for part in schema["anyOf"]):
            fail(f"{path} does not match anyOf")
    if "oneOf" in schema:
        matches = sum(1 for part in schema["oneOf"] if valid(spec, value, part))
        if matches != 1:
            fail(f"{path} matched {matches} oneOf branches, expected 1")
    if "not" in schema and valid(spec, value, schema["not"]):
        fail(f"{path} matched forbidden 'not' schema")
    if "type" in schema and not check_type(value, schema["type"]):
        fail(f"{path} expected type {schema['type']}, got {type(value).__name__}")
    if "const" in schema and value != schema["const"]:
        fail(f"{path} expected const {schema['const']!r}")
    if "enum" in schema and value not in schema["enum"]:
        fail(f"{path} value {value!r} not in enum")
    if isinstance(value, dict):
        for key in schema.get("required", []):
            if key not in value:
                fail(f"{path} missing required field {key}")
        properties = schema.get("properties", {})
        if schema.get("additionalProperties") is False:
            extra = set(value) - set(properties)
            if extra:
                fail(f"{path} has unexpected fields {sorted(extra)}")
        for key, child in value.items():
            if key in properties:
                validate(spec, child, properties[key], f"{path}.{key}")
    if isinstance(value, list):
        if len(value) < schema.get("minItems", 0):
            fail(f"{path} has too few items")
        if "maxItems" in schema and len(value) > schema["maxItems"]:
            fail(f"{path} has too many items")
        if "items" in schema:
            for index, child in enumerate(value):
                validate(spec, child, schema["items"], f"{path}[{index}]")
    if isinstance(value, str):
        if len(value) < schema.get("minLength", 0):
            fail(f"{path} is too short")
        if "maxLength" in schema and len(value) > schema["maxLength"]:
            fail(f"{path} is too long")
        if "pattern" in schema and re.search(schema["pattern"], value) is None:
            fail(f"{path} does not match pattern {schema['pattern']!r}")
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if "minimum" in schema and value < schema["minimum"]:
            fail(f"{path} below minimum")
        if "maximum" in schema and value > schema["maximum"]:
            fail(f"{path} above maximum")


def valid(spec: dict, value, schema: dict) -> bool:
    try:
        validate(spec, value, schema)
        return True
    except SystemExit:
        return False


def main() -> int:
    yaml_spec = yaml.safe_load(YAML_PATH.read_text(encoding="utf-8"))
    if "--write" in sys.argv[1:]:
        text = json.dumps(yaml_spec, indent=2, ensure_ascii=False) + "\n"
        JSON_PATH.write_text(text, encoding="utf-8")
        SITE_PATH.write_text(text, encoding="utf-8")
    if not SITE_PATH.exists() or SITE_PATH.read_bytes() != JSON_PATH.read_bytes():
        fail(
            "public/api-docs/openapi.json differs from api/openapi.json; run with --write"
        )
    json_spec = json.loads(JSON_PATH.read_text(encoding="utf-8"))
    if yaml_spec != json_spec:
        fail("api/openapi.yaml and api/openapi.json differ")
    spec = yaml_spec
    if not str(spec.get("openapi", "")).startswith("3.1."):
        fail("expected OpenAPI 3.1.x")
    if spec.get("info", {}).get("title") != "Epsilon Chess API":
        fail("unexpected info.title")
    if spec.get("info", {}).get("version") != "1.0.0":
        fail("unexpected API contract version")
    check_refs(spec, spec)

    scheme = spec.get("components", {}).get("securitySchemes", {}).get("bearerAuth", {})
    if (scheme.get("type"), scheme.get("scheme")) != ("http", "bearer"):
        fail("bearerAuth must be an HTTP bearer scheme")
    if spec.get("security") != [{}, {"bearerAuth": []}]:
        fail("bearerAuth must be the optional default for every route")

    routes = set()
    operation_ids = set()
    for path, item in spec.get("paths", {}).items():
        for method, operation in item.items():
            if method not in {"get", "post", "put", "patch", "delete"}:
                continue
            routes.add((path, method))
            operation_id = operation.get("operationId")
            if not operation_id or operation_id in operation_ids:
                fail(f"missing or duplicate operationId for {method} {path}")
            operation_ids.add(operation_id)
            if "200" not in operation.get("responses", {}):
                fail(f"{method} {path} lacks a 200 response")
            if path in PUBLIC_ROUTES:
                if operation.get("security") != []:
                    fail(f"{method} {path} must not require a key")
            elif "security" in operation or "401" not in operation["responses"]:
                fail(f"{method} {path} must use the default security and document 401")
    if routes != EXPECTED_ROUTES:
        fail(
            f"route mismatch: extra={sorted(routes - EXPECTED_ROUTES)} missing={sorted(EXPECTED_ROUTES - routes)}"
        )
    docs = (ROOT / "docs" / "api.md").read_text(encoding="utf-8")
    for path, _ in EXPECTED_ROUTES:
        if path not in docs:
            fail(f"docs/api.md does not mention {path}")

    for name, body in spec.get("components", {}).get("requestBodies", {}).items():
        schema = body["content"]["application/json"]["schema"]
        if "example" in body["content"]["application/json"]:
            validate(spec, body["content"]["application/json"]["example"], schema, name)
    for name, response in spec.get("components", {}).get("responses", {}).items():
        schema = response["content"]["application/json"]["schema"]
        if "example" in response["content"]["application/json"]:
            validate(
                spec, response["content"]["application/json"]["example"], schema, name
            )
        for index, example in enumerate(
            response["content"]["application/json"].get("examples", {}).values()
        ):
            validate(spec, example["value"], schema, f"{name}.{index}")

    print(
        f"OpenAPI contract valid: {len(routes)} routes, {len(spec['components']['schemas'])} schemas"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
