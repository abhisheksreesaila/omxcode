"""Goal 106 C7: the app's own components as an A2UI inline catalog, validated against the official schemas.

    pixi run python scripts/a2ui_catalog_check.py <renderer_capabilities.json>

The file is what mojoui.a2ui.A2ui.capabilities() wrote (tests/test_a2ui.mojo's `inline catalog` case writes it): the
renderer's capabilities ({"1.0": {"supportedCatalogIds": [...], "inlineCatalogs": [<catalog definition>]}}). Checked
against tests/fixtures/a2ui/schema/ (copied byte for byte from the A2UI repo: SOURCE.md):
  - the whole object against renderer_capabilities.json (its inlineCatalogs items $ref catalog_definition.json by $id);
  - each inline catalog against catalog_definition.json directly, and each component definition in it as a JSON Schema
    (2020-12) of its own, whose `component` is the constant of its name;
  - every inline catalog's catalogId is also in supportedCatalogIds.
Exit 0 and one `OK ...` line when all hold; else exit 1 with the first failure.
"""
import json
import sys
from pathlib import Path

import jsonschema
from referencing import Registry, Resource

ROOT = next(p for p in Path(__file__).resolve().parents if (p / "pixi.toml").exists())
SCHEMAS = ROOT / "tests" / "fixtures" / "a2ui" / "schema"
BASE = "https://a2ui.org/specification/v1_0/"


def load(name):
    return json.loads((SCHEMAS / name).read_text())


def main(path):
    caps = json.loads(Path(path).read_text())
    definition, renderer, common = load("catalog_definition.json"), load("renderer_capabilities.json"), load("common_types.json")
    registry = Registry().with_resources([
        (BASE + "catalog_definition.json", Resource.from_contents(definition)),
        (BASE + "renderer_capabilities.json", Resource.from_contents(renderer)),
        (BASE + "common_types.json", Resource.from_contents(common)),
    ])
    jsonschema.Draft202012Validator.check_schema(renderer)
    jsonschema.Draft202012Validator(renderer, registry=registry).validate(caps)
    v1 = caps["1.0"]
    inline = v1.get("inlineCatalogs") or []
    if not inline:
        raise SystemExit("no inlineCatalogs in " + path)
    count = 0
    for cat in inline:
        jsonschema.Draft202012Validator(definition, registry=registry).validate(cat)
        if cat["catalogId"] not in v1["supportedCatalogIds"]:
            raise SystemExit("inline catalog %r isn't in supportedCatalogIds" % cat["catalogId"])
        for name, comp in cat.get("components", {}).items():
            jsonschema.Draft202012Validator.check_schema(comp)
            if comp.get("properties", {}).get("component", {}).get("const") != name:
                raise SystemExit("component %r: its `component` property isn't the constant %r" % (name, name))
            count += 1
    print("OK %d inline catalog(s), %d components: valid against renderer_capabilities.json and catalog_definition.json" % (len(inline), count))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    try:
        main(sys.argv[1])
    except jsonschema.ValidationError as e:
        sys.exit("INVALID: %s at %s" % (e.message[:400], "/".join(str(x) for x in e.absolute_path)))
