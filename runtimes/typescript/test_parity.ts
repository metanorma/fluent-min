/**
 * Parity test: reproduces the reference vectors exactly.
 * Run from the repository root: npm test (see runtimes/typescript/package.json)
 */
import * as fs from "node:fs";
import * as path from "node:path";
import { Bundle, FluentError } from "./src/index";

const ROOT = path.resolve(__dirname, "..", "..");

const RESOURCES: Record<string, string> = {
  "unknown-message": "vectors/resources/core.ftl",
  "cycle-a": "vectors/resources/cycle.ftl",
  "cycle-b": "vectors/resources/cycle.ftl",
  "too-deep": "vectors/resources/depth.ftl",
  "select-without-default": "vectors/resources/select-no-default.ftl",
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

let total = 0;
for (const name of ["core", "errors"]) {
  const spec = JSON.parse(
    fs.readFileSync(path.join(ROOT, "vectors", "expected", `${name}.json`), "utf-8"),
  );
  for (const [caseId, expected] of Object.entries(spec)) {
    const resource = name === "core" ? "vectors/resources/core.ftl" : RESOURCES[caseId];
    run(resource, caseId, expected);
    total += 1;
  }
}
console.log(`fluent-min typescript parity: ${total} cases green`);
