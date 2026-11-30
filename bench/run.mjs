// Benchmark: rhoella-ts + fluent.js — parse + format over the shared
// workload, one identical harness for both engines so the comparison
// is direct. Usage:
//   node --experimental-strip-types --import tsx bench/run.mjs <rhoella-ts-src> <fixtures-dir> <catalog> [parse-iters] [format-iters]
// fluent.js resolves from ./node_modules/@fluent/bundle when installed
// (npm install --prefix bench @fluent/bundle); the rhoella leg is
// skipped cleanly when its source path is absent.

import { createRequire } from "node:module";
import * as fs from "node:fs";
import * as path from "node:path";
import { readdirSync } from "node:fs";

const [, , rhoellaSrc, fixturesDir, catalogPath] = process.argv;
const parseIters = Number(process.argv[5] || 100);
const formatIters = Number(process.argv[6] || 2000);

const require = createRequire(import.meta.url);
const fixtures = readdirSync(fixturesDir).filter((f) => f.endsWith(".ftl")).sort();
const resource = fixtures.map((f) => fs.readFileSync(path.join(fixturesDir, f), "utf-8")).join("\n");
const catalog = fs.readFileSync(catalogPath, "utf-8");
const ids = [...catalog.matchAll(/^([a-z][a-z0-9-]*) = /gm)].map((m) => m[1]);

const vars = {
  name: "Ronald", date: "Tuesday", n: "3", p: "2", letter: "A",
  caption: "Architecture overview", action: "compile the corpus",
};

const now = () => Number(process.hrtime.bigint()) / 1000; // µs

const results = [];

// ---- rhoella-ts ---------------------------------------------------------
if (rhoellaSrc && rhoellaSrc !== "-") {
  const { Bundle } = await import(`file://${path.join(rhoellaSrc, "index.ts")}`);
  let t0 = now();
  let psink = 0;
  for (let i = 0; i < parseIters; i++) {
    const b = new Bundle();
    b.addResource(resource);
    psink += b.messages.size;
  }
  let t1 = now();
  const bundle = new Bundle();
  bundle.addResource(catalog);
  let sink = 0;
  let t2 = now();
  for (let i = 0; i < formatIters; i++) {
    for (const id of ids) sink += String(bundle.format(id, vars)).length;
  }
  let t3 = now();
  const kb = resource.length / 1024;
  results.push({
    engine: "rhoella-ts",
    parse_us: Math.round(((t1 - t0) / parseIters) * 10) / 10,
    parse_sink: psink,
    resource_kb: Math.round(kb * 10) / 10,
    parse_mb_s: Math.round((kb / 1024 / ((t1 - t0) / parseIters / 1_000_000)) * 10) / 10,
    format_us_per_op: Math.round(((t3 - t2) / (formatIters * ids.length)) * 100) / 100,
    sink,
  });
}

// ---- fluent.js ----------------------------------------------------------
let FluentBundle;
let FluentResource;
try {
  ({ FluentBundle, FluentResource } = require("@fluent/bundle"));
} catch {
  FluentBundle = null;
}
if (FluentBundle) {
  let t0 = now();
  for (let i = 0; i < parseIters; i++) {
    const b = new FluentBundle("en", { useIsolating: false });
    b.addResource(new FluentResource(resource));
  }
  let t1 = now();
  const bundle = new FluentBundle("en", { useIsolating: false });
  bundle.addResource(new FluentResource(catalog));
  let sink = 0;
  const errors = [];
  let t2 = now();
  for (let i = 0; i < formatIters; i++) {
    for (const id of ids) {
      const msg = bundle.getMessage(id);
      if (msg?.value) sink += bundle.formatPattern(msg.value, vars, errors).length;
    }
  }
  let t3 = now();
  const kb = resource.length / 1024;
  results.push({
    engine: "fluent.js",
    parse_us: Math.round(((t1 - t0) / parseIters) * 10) / 10,
    resource_kb: Math.round(kb * 10) / 10,
    parse_mb_s: Math.round((kb / 1024 / ((t1 - t0) / parseIters / 1_000_000)) * 10) / 10,
    format_us_per_op: Math.round(((t3 - t2) / (formatIters * ids.length)) * 100) / 100,
    sink,
  });
}

console.log(JSON.stringify(results, null, 2));
