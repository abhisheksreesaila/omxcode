"""Goal 106 M3: the official A2UI samples and the client-to-server schema, copied in from the A2UI repo at one commit.

    pixi run python scripts/a2ui_fixtures.py            # fetch (byte for byte), write tests/fixtures/a2ui/SOURCE.md, check
    pixi run python scripts/a2ui_fixtures.py --check    # the stored copies still equal upstream, and the schema validates

What lands in tests/fixtures/a2ui/ (docs/goals/106-check.py reads it):
  *.json, *.jsonl     every v1.0 basic-catalog gallery example (catalogs/basic/v1/examples/) and the spec's contact form
                      stream (specification/v1_0/test/cases/contact_form_example.jsonl), untouched
  schema/             a2ui_client_to_server.json: specification/v1_0/json/renderer_to_agent.json byte for byte (A2UI v1.0
                      calls the renderer's messages to the agent "renderer to agent"; the goal's contract and v0.8 say
                      "client to server"), with the two files its $refs reach beside it (common_types.json, catalog.json);
                      and (goal 106 C7) catalog_definition.json, renderer_capabilities.json, agent_capabilities.json: what
                      an inline catalog and the capabilities objects must be (scripts/a2ui_catalog_check.py validates ours)
  cases/              (goal 106 C7) the spec's own check test cases (specification/v1_0/test/cases/button_checks.json,
                      checkable_components.json): tests/test_a2ui.mojo renders their valid cases and enforces their checks
Why not one bundled file (D-10624): common_types.json's Extensions uses the ECMA-262 pattern ^[\\p{XID_Start}_]..., which
Python's re can't compile, so jsonschema.validate's own schema check refuses any document that embeds it. The upstream
file itself validates with no resolver every event whose branch has no $ref: an `action` (without metadata) and an `error`
without functionCallId, the two this renderer sends; check() proves both, and that bad events are refused.
"""
import json
import re
import sys
import urllib.request
from pathlib import Path

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
OUT = ROOT / "tests" / "fixtures" / "a2ui"
REPO = "a2ui-project/a2ui"  # (github.com/google/A2UI redirects here)
COMMIT = "df7e20832daf122f6069c72e0ffd094c138f4951"  # main on 2026-12-08 01:57 UTC
RAW = f"https://raw.githubusercontent.com/{REPO}/{COMMIT}/"
EXAMPLES = "catalogs/basic/v1/examples/"
STREAMS = ["specification/v1_0/test/cases/contact_form_example.jsonl"]
CASES = ["specification/v1_0/test/cases/button_checks.json", "specification/v1_0/test/cases/checkable_components.json"]
CLIENT = "a2ui_client_to_server.json"
SCHEMAS = {"specification/v1_0/json/renderer_to_agent.json": CLIENT,
           "specification/v1_0/json/common_types.json": "common_types.json",
           "catalogs/basic/v1/catalog.json": "catalog.json",
           "specification/v1_0/json/catalog_definition.json": "catalog_definition.json",
           "specification/v1_0/json/renderer_capabilities.json": "renderer_capabilities.json",
           "specification/v1_0/json/agent_capabilities.json": "agent_capabilities.json"}


def get(url):
    with urllib.request.urlopen(url, timeout=30) as r:
        return r.read()


def example_names():
    api = f"https://api.github.com/repos/{REPO}/contents/{EXAMPLES.rstrip('/')}?ref={COMMIT}"
    return sorted(e["name"] for e in json.loads(get(api)) if e["name"].endswith(".json"))


def fetch():
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "schema").mkdir(exist_ok=True)
    rows = []
    for path in STREAMS + [EXAMPLES + n for n in example_names()]:
        name = path.rsplit("/", 1)[1]
        (OUT / name).write_bytes(get(RAW + path))
        rows.append((name, RAW + path))
    for path, name in SCHEMAS.items():
        (OUT / "schema" / name).write_bytes(get(RAW + path))
    (OUT / "cases").mkdir(exist_ok=True)
    cases = []
    for path in CASES:
        name = "cases/" + path.rsplit("/", 1)[1]
        (OUT / name).write_bytes(get(RAW + path))
        cases.append((name, RAW + path))
    rows.sort()  # (alphabetical: a name that ends another one, login-form.json, is listed before it)
    lines = [
        "# A2UI fixtures (goal 106 M3)",
        "",
        f"Copied byte for byte from the official A2UI repo, `{REPO}` (github.com/google/A2UI redirects there), at commit",
        f"`{COMMIT}` (main, 2026-12-08 01:57 UTC), by `scripts/a2ui_fixtures.py`. A2UI v1.0 (D-10604): every",
        "v1.0 basic-catalog gallery example, and the spec's contact form stream (createSurface, updateComponents,",
        "updateDataModel, deleteSurface). The checker (docs/goals/106-check.py) downloads each raw URL again and compares.",
        "",
        "## Sample streams (one per line: the file, then its raw URL)",
        "",
    ]
    lines += [f"- `{n}` {u}" for n, u in rows]
    lines += ["", "## Check cases (cases/), byte for byte (goal 106 C7: the spec's own @checks cases; not sample streams)", ""]
    lines += [f"- `{n}` {u}" for n, u in cases]
    lines += ["", "## Schemas (schema/), byte for byte", ""]
    lines += [f"- schema/{n}: {RAW + p}" for p, n in SCHEMAS.items()]
    lines += [
        "",
        f"`schema/{CLIENT}` is the client-to-server event schema: A2UI v1.0 names it renderer_to_agent.json (the renderer's",
        "messages to the agent). It is stored as upstream wrote it, not bundled (D-10624): common_types.json's `Extensions`",
        "uses the ECMA-262 pattern `^[\\p{XID_Start}_][\\p{XID_Continue}]*$`, which Python's `re` can't compile, so",
        "`jsonschema.validate`'s own schema check refuses any file that embeds it. As it is, the file validates with no",
        "resolver every event whose branch has no `$ref`: `action` (without `metadata`) and `error` (without",
        "`functionCallId`), the two this renderer sends. The `$ref`s it does have (`callAgentFunction`,",
        "`rendererFunctionResponse`, `action.metadata.extensions`) name common_types.json, stored beside it with catalog.json.",
        "`pixi run python scripts/a2ui_fixtures.py --check` downloads everything again and proves the validation.",
        "catalog_definition.json, renderer_capabilities.json and agent_capabilities.json (goal 106 C7) are what an inline",
        "catalog and the capabilities objects must be: scripts/a2ui_catalog_check.py validates the app's own inline catalog",
        "and the renderer capabilities that carry it against them (tests/test_a2ui.mojo's `inline catalog` case runs it).",
        "",
    ]
    (OUT / "SOURCE.md").write_text("\n".join(lines))
    print(f"{len(rows)} streams and {len(SCHEMAS)} schema files in {OUT}")


def check():
    import jsonschema
    rows = re.findall(r"^- `(\S+)` (https://raw\.githubusercontent\.com/\S+)$", (OUT / "SOURCE.md").read_text(), re.M)
    rows += [("schema/" + n, RAW + p) for p, n in SCHEMAS.items()]
    for name, url in rows:
        assert (OUT / name).read_bytes() == get(url), name + " differs from " + url
    schema = json.loads((OUT / "schema" / CLIENT).read_text())
    good = {"version": "1.0", "action": {"name": "submit", "surfaceId": "s", "sourceComponentId": "b",
                                         "timestamp": "2026-12-08T00:00:00Z", "context": {"a": 1}}}
    jsonschema.validate(good, schema)
    jsonschema.validate({"version": "1.0", "error": {"code": "CATALOG_NOT_SUPPORTED", "message": "m", "surfaceId": "s"}},
                        schema)
    for bad in ({"version": "1.0", "action": {"name": "x"}}, {"version": "0.9", "action": good["action"]},
                {"version": "1.0", "action": good["action"], "extra": 1}):
        try:
            jsonschema.validate(bad, schema)
            raise SystemExit("a bad event validated: %r" % bad)
        except jsonschema.ValidationError:
            pass
    print(f"{len(rows)} files equal upstream at {COMMIT[:8]}; {CLIENT} validates an action and an error with no resolver "
          "and refuses 3 bad events")


if __name__ == "__main__":
    if "--check" not in sys.argv:
        fetch()
    check()
