"""The tools must match ``api/openapi.json``, which the API serves as its contract."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from epsilon_chess_mcp.tools import TOOLS

SPEC: dict[str, Any] = json.loads(
    (Path(__file__).resolve().parents[2] / "api" / "openapi.json").read_text(
        encoding="utf-8"
    )
)


def resolve(node: Any) -> Any:
    """Inline references and drop documentation and defaults."""
    if isinstance(node, list):
        return [resolve(item) for item in node]
    if not isinstance(node, dict):
        return node
    if "$ref" in node:
        target: Any = SPEC
        for part in node["$ref"].removeprefix("#/").split("/"):
            target = target[part]
        return resolve(target)
    out = {
        k: resolve(v) for k, v in node.items() if k not in ("description", "default")
    }
    if "allOf" in out:
        (only,) = out.pop("allOf")
        out |= only
    return out


def test_every_route_has_one_tool() -> None:
    routes = {(path, method) for path, item in SPEC["paths"].items() for method in item}
    tools = [
        (t.path, "get" if t.properties is None else "post") for t in TOOLS.values()
    ]
    assert len(tools) == len(routes) == 9 and set(tools) == routes


def test_input_schemas_match_requests() -> None:
    for tool in TOOLS.values():
        if tool.properties is None:
            assert tool.input_schema["properties"] == {}
            continue
        body = SPEC["paths"][tool.path]["post"]["requestBody"]
        expected = resolve(body)["content"]["application/json"]["schema"]
        exclusive = expected.pop("not", None)  # Checked in code; see Tool.check.
        assert (exclusive == {"required": ["depth", "movetimeMs"]}) == (
            "depth" in tool.properties
        )
        # "description" and "default" are never property names in this API.
        assert resolve(tool.input_schema) == expected, tool.name
