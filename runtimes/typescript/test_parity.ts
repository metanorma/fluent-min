/**
 * Parity test: reproduces the reference vectors exactly.
 * Run from the repository root: npm test (see runtimes/typescript/package.json)
 */
import * as fs from "node:fs";
import * as path from "node:path";
import { Bundle, FluentError } from "./src/index";

const ROOT = path.resolve(__dirname, "..", "..");

const RESOURCES: Record<string, string> = {
  "unknown-message": "testsuite/semantics/resources/core.ftl",
  "cycle-a": "testsuite/semantics/resources/cycle.ftl",
  "cycle-b": "testsuite/semantics/resources/cycle.ftl",
  "too-deep": "testsuite/semantics/resources/depth.ftl",
  "select-without-default": "testsuite/semantics/resources/select-no-default.ftl",
};

function run(resource: string, caseId: string, expected: any): void {
  const bundle = new Bundle();
  let got: any;
  try {
    bundle.addResource(fs.readFileSync(path.join(ROOT, resource), "utf-8"));
    got = {
      message: expected.message,
      vars: expected.vars,
      expected: bundle.format(expected.message, expected.vars),
    };
  } catch (err) {
    if (!(err instanceof FluentError)) throw err;
    got = { message: expected.message, vars: expected.vars, error: err.constructor.name };
  }
  assert.deepStrictEqual(got, expected, caseId);
}

import assert from "node:assert";

function upstreamConformance(): void {
  const manifest = JSON.parse(
    fs.readFileSync(path.join(ROOT, "testsuite", "manifest.json"), "utf-8"));
  for (const [name, entry] of Object.entries<any>(manifest)) {
    const bundle = new Bundle();
    let ours = "accept";
    try {
      bundle.addResource(
        fs.readFileSync(path.join(ROOT, "testsuite", "upstream", "fixtures", name), "utf-8"));
    } catch (err) {
      if (err instanceof FluentError) ours = "reject";
      else throw err;
    }
    assert.strictEqual(ours, entry.fluent_min, `${name}: classification drift`);
  }
  console.log(`fluent-min typescript upstream conformance: ${Object.keys(manifest).length} fixtures match`);
}

let total = 0;
for (const name of ["core", "errors"]) {
  const spec = JSON.parse(
    fs.readFileSync(path.join(ROOT, "testsuite", "semantics", "expected", `${name}.json`), "utf-8"),
  );
  for (const [caseId, expected] of Object.entries(spec)) {
    const resource = name === "core" ? "testsuite/semantics/resources/core.ftl" : RESOURCES[caseId];
    run(resource, caseId, expected);
    total += 1;
  }
}
console.log(`fluent-min typescript parity: ${total} cases green`);
upstreamConformance();
