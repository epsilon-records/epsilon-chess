"""Helpers that read ``api/openapi.yaml`` and build sample documents from it."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import jsonschema
import yaml

SPEC_PATH = Path(__file__).resolve().parents[3] / "api" / "openapi.yaml"
SPEC: dict[str, Any] = yaml.safe_load(SPEC_PATH.read_text(encoding="utf-8"))
SCHEMAS: dict[str, Any] = SPEC["components"]["schemas"]

# Strings constrained by a pattern, which the sampler does not try to invert.
PATTERNS = {
    r"^[0-9]+\.[0-9]+\.[0-9]+$": "1.2.3",
    r"^[a-h][1-8][a-h][1-8][qrbn]?$": "e7e8q",
    r"^(0000|[a-h][1-8][a-h][1-8][qrbn]?)$": "e2e4",
}


def resolve(schema: dict[str, Any]) -> dict[str, Any]:
    """Follow references, including one wrapped in ``allOf`` to give it a description."""
    while "$ref" in schema or len(schema.get("allOf", [])) == 1:
        if "$ref" not in schema:
            schema = schema["allOf"][0]
            continue
        node: Any = SPEC
        for part in schema["$ref"].removeprefix("#/").split("/"):
            node = node[part]
        schema = node
    return schema


def validate(instance: object, schema: dict[str, Any]) -> None:
    root = {"components": SPEC["components"], "allOf": [schema]}
    jsonschema.Draft202012Validator(root).validate(instance)


def sample(schema: dict[str, Any], *, null: bool = False) -> Any:
    """Build a valid instance; ``null`` picks null wherever the schema allows it."""
    schema = resolve(schema)
    if "const" in schema:
        return schema["const"]
    if "oneOf" in schema:
        nullable = {"type": "null"} in schema["oneOf"]
        if null and nullable:
            return None
        return sample(
            next(s for s in schema["oneOf"] if s != {"type": "null"}), null=null
        )
    if "enum" in schema:
        return schema["enum"][-1]
    kind = schema["type"]
    if isinstance(kind, list):
        if null and "null" in kind:
            return None
        kind = next(k for k in kind if k != "null")
    if kind == "object":
        return {
            k: sample(v, null=null) for k, v in schema.get("properties", {}).items()
        }
    if kind == "array":
        return [
            sample(schema["items"], null=null) for _ in range(schema.get("minItems", 1))
        ]
    if kind == "integer":
        return schema.get("minimum", -7)
    if kind == "boolean":
        return True
    assert kind == "string", kind
    return PATTERNS[schema["pattern"]] if "pattern" in schema else "text é ♞"


def operation(method: str, path: str) -> dict[str, Any]:
    found: dict[str, Any] = SPEC["paths"][path][method.lower()]
    return found


def response_schema(method: str, path: str, status: str = "200") -> dict[str, Any]:
    response = resolve(operation(method, path)["responses"][status])
    schema: dict[str, Any] = response["content"]["application/json"]["schema"]
    return schema


def request_schema(path: str) -> dict[str, Any]:
    body = resolve(operation("POST", path)["requestBody"])
    schema: dict[str, Any] = body["content"]["application/json"]["schema"]
    return schema
