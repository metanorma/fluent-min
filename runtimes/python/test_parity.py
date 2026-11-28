"""Parity test: reproduces the reference vectors exactly.

Run from the repository root:  python3 runtimes/python/test_parity.py
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fluent_min import Bundle, Error

ROOT = Path(__file__).resolve().parents[2]


def run_case(resource, case_id, expected):
    bundle = Bundle()
    try:
        bundle.add_resource((ROOT / resource).read_text(encoding="utf-8"))
        got = {"message": expected["message"], "vars": expected["vars"],
               "expected": bundle.format(expected["message"],
                                         expected["vars"])}
    except Error as exc:
        got = {"message": expected["message"], "vars": expected["vars"],
               "error": type(exc).__name__}
    assert got == expected, f"{case_id}: {got!r} != {expected!r}"


def upstream_conformance():
    manifest = json.loads(
        (ROOT / "testsuite" / "manifest.json").read_text(encoding="utf-8"))
    for name, entry in manifest.items():
        bundle = Bundle()
        try:
            bundle.add_resource(
                (ROOT / "testsuite" / "upstream" / "fixtures" / name)
                .read_text(encoding="utf-8"))
            ours = "accept"
        except Error:
            ours = "reject"
        assert ours == entry["fluent_min"], f"{name}: classification drift"
    print(f"python upstream conformance: {len(manifest)} fixtures match")


def main():
    total = 0
    resources = {
        "unknown-message": "testsuite/semantics/resources/core.ftl",
        "cycle-a": "testsuite/semantics/resources/cycle.ftl",
        "cycle-b": "testsuite/semantics/resources/cycle.ftl",
        "too-deep": "testsuite/semantics/resources/depth.ftl",
        "select-without-default": "testsuite/semantics/resources/select-no-default.ftl",
    }
    for name in ("core", "errors"):
        spec = json.loads((ROOT / "testsuite" / "semantics" / "expected" / f"{name}.json")
                          .read_text(encoding="utf-8"))
        for case_id, expected in spec.items():
            res = ("testsuite/semantics/resources/core.ftl" if name == "core"
                   else resources[case_id])
            run_case(res, case_id, expected)
            total += 1
    print(f"python parity: {total} cases green")
    upstream_conformance()


if __name__ == "__main__":
    main()
