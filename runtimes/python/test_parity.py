"""Parity test: every runtime reproduces the reference vectors exactly.

Run from the repository root:  python3 runtimes/python/test_parity.py
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fluent_min import Bundle, Error, parse

ROOT = Path(__file__).resolve().parents[2]


def run_case(resource, case_id, variables, expected):
    bundle = Bundle()
    try:
        bundle.add_resource((ROOT / resource).read_text(encoding="utf-8"))
        got = {"message": expected["message"], "vars": variables,
               "expected": bundle.format(expected["message"], variables)}
    except Error as exc:
        got = {"message": expected["message"], "vars": variables,
               "error": type(exc).__name__}
    assert got == expected, f"{case_id}: {got!r} != {expected!r}"


def main():
    total = 0
    resources = {
        "unknown-message": "vectors/resources/core.ftl",
        "cycle-a": "vectors/resources/cycle.ftl",
        "cycle-b": "vectors/resources/cycle.ftl",
        "too-deep": "vectors/resources/depth.ftl",
        "select-without-default": "vectors/resources/select-no-default.ftl",
    }
    for name in ("core", "errors"):
        spec = json.loads((ROOT / "vectors" / "expected" / f"{name}.json").read_text())
        for case_id, expected in spec.items():
            res = f"vectors/resources/{name}.ftl" if name == "core" else resources[case_id]
            run_case(res, case_id, expected["vars"], expected)
            total += 1
    print(f"fluent-min python parity: {total} cases green")


if __name__ == "__main__":
    main()
