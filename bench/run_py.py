#!/usr/bin/env python3
"""Benchmark: rhoella-py + fluent.runtime — parse + format over the shared
workload, one harness for both engines so the comparison is direct.
Usage: python3 bench/run_py.py <fixtures-dir> <catalog> [parse-iters] [format-iters]
fluent.runtime is optional (pip install fluent.runtime); the rhoella-py
leg resolves from the rhoella-py checkout given via RHOELLA_PY env or the
sibling checkout."""

import json
import os
import re
import sys
import time

fixtures_dir, catalog_path = sys.argv[1], sys.argv[2]
parse_iters = int(sys.argv[3]) if len(sys.argv) > 3 else 100
format_iters = int(sys.argv[4]) if len(sys.argv) > 4 else 300

files = sorted(f for f in os.listdir(fixtures_dir) if f.endswith(".ftl"))
resource = "\n".join(
    open(os.path.join(fixtures_dir, f), encoding="utf-8").read() for f in files
)
catalog = open(catalog_path, encoding="utf-8").read()
ids = re.findall(r"^([a-z][a-z0-9-]*) = ", catalog, re.M)
VARS = {
    "name": "Ronald", "date": "Tuesday", "n": "3", "p": "2", "letter": "A",
    "caption": "Architecture overview", "action": "compile the corpus",
}
kb = len(resource.encode()) / 1024
results = []
clock = time.perf_counter

# ---- rhoella-py ----------------------------------------------------------
py_root = os.environ.get("RHOELLA_PY", os.path.join(os.path.dirname(__file__), "..", "..", "rhoella-py"))
sys.path.insert(0, py_root)
import rhoella  # noqa: E402

t0 = clock()
psink = 0
for _ in range(parse_iters):
    b = rhoella.Bundle()
    b.add_resource(resource)
    psink += len(b.messages)
t1 = clock()

bundle = rhoella.Bundle()
bundle.add_resource(catalog)
sink = 0
t2 = clock()
for _ in range(format_iters):
    for mid in ids:
        sink += len(str(bundle.format(mid, VARS)))
t3 = clock()

results.append({
    "engine": "rhoella-py",
    "parse_us": round((t1 - t0) / parse_iters * 1e6, 1),
    "resource_kb": round(kb, 1),
    "parse_mb_s": round(kb / 1024 / ((t1 - t0) / parse_iters), 1),
    "format_us_per_op": round((t3 - t2) / (format_iters * len(ids)) * 1e6, 2),
    "parse_sink": psink,
    "sink": sink,
})

# ---- fluent.runtime --------------------------------------------------------
try:
    from fluent.runtime import FluentBundle as FB
    from fluent.syntax import parse as ftl_parse
except ImportError:
    FB = None

if FB:
    t0 = clock()
    for _ in range(parse_iters):
        res = ftl_parse(resource)
        bundle = FB(["en"], use_isolating=False)
        bundle.add_resource(res)
    t1 = clock()

    res = ftl_parse(catalog)
    bundle = FB(["en"], use_isolating=False)
    bundle.add_resource(res)
    sink = 0
    t2 = clock()
    for _ in range(format_iters):
        for mid in ids:
            node = bundle.get_message(mid)
            if node is not None and getattr(node, "value", None) is not None:
                value, _errors = bundle.format_pattern(node.value, VARS)
                sink += len(value or "")
    t3 = clock()

    results.append({
        "engine": "python-fluent",
        "parse_us": round((t1 - t0) / parse_iters * 1e6, 1),
        "resource_kb": round(kb, 1),
        "parse_mb_s": round(kb / 1024 / ((t1 - t0) / parse_iters), 1),
        "format_us_per_op": round((t3 - t2) / (format_iters * len(ids)) * 1e6, 2),
        "sink": sink,
    })

print(json.dumps(results, indent=2))
