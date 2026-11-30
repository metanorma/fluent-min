# frozen_string_literal: true

# Generates the expected-resolution vectors from the Ruby reference
# (the arbiter). Usage: ruby tools/gen_vectors.rb  — writes
# testsuite/semantics/expected/core.json and testsuite/semantics/expected/errors.json.

require "json"
$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"

# Optional fourth element: resource file (default: core.ftl).
CORE_CASES = [
  ["hello", "hello", {"name" => "TSE"}],
  ["hello-missing-var", "hello", {}],
  ["greeting", "greeting", {"version" => "2.1"}],
  ["ref-msg", "ref-msg", {"name" => "X", "version" => "1.0"}],
  ["multiline", "multiline", {"thing" => "boxes"}],
  ["selector-one", "selector", {"count" => "one"}],
  ["selector-three", "selector", {"count" => 3}],
  ["selector-other", "selector", {"count" => "9"}],
  ["nested-admin-one", "nested-select", {"role" => "admin", "count" => "one"}],
  ["nested-admin-many", "nested-select", {"role" => "admin", "count" => "5"}],
  ["nested-user", "nested-select", {"role" => "user", "count" => "2"}],
  ["escaped", "escaped", {"name" => "ignored"}],
  ["empty", "empty", {}],
  ["only-continuation", "only-continuation", {}],
  ["trailing-space", "trailing-space", {}],
  ["term-param", "term-param", {}, "testsuite/semantics/resources/features.ftl"],
  ["msg-attr-ref", "msg-attr-ref", {}, "testsuite/semantics/resources/features.ftl"],
  ["term-attr-ref", "term-attr-ref", {}, "testsuite/semantics/resources/features.ftl"],
  ["attr-selector", "attr-selector", {}, "testsuite/semantics/resources/features.ftl"],
  ["missing-attr-ref", "missing-attr-ref", {}, "testsuite/semantics/resources/features.ftl"],
  ["func-unknown", "func-unknown", {"n" => 3}, "testsuite/semantics/resources/features.ftl"],
  ["func-missing-var", "func-missing-var", {}, "testsuite/semantics/resources/features.ftl"],
  ["func-number", "func-number", {"n" => 3}, "testsuite/semantics/resources/features.ftl"],
  ["func-number-fraction", "func-number-fraction", {"n" => 3}, "testsuite/semantics/resources/features.ftl"],
  ["func-number-grouping", "func-number-grouping", {"n" => "1234.5"}, "testsuite/semantics/resources/features.ftl"],
  ["select-plural-one", "select-plural", {"n" => 1}, "testsuite/semantics/resources/features.ftl"],
  ["select-plural-other", "select-plural", {"n" => 2}, "testsuite/semantics/resources/features.ftl"],
  ["select-plural-decimal", "select-plural", {"n" => "1.5"}, "testsuite/semantics/resources/features.ftl"],
  ["select-plural-exact", "select-plural-exact", {"n" => "3"}, "testsuite/semantics/resources/features.ftl"],
  ["null-value-direct", "null-value-message", {}, "testsuite/semantics/resources/features.ftl"],
  ["unicode-U-escape", "unicode-U-escape", {}, "testsuite/semantics/resources/features.ftl"],
  ["unicode-u-escape", "unicode-u-escape", {}, "testsuite/semantics/resources/features.ftl"],
  ["deep-chain", "deep1", {}, "testsuite/semantics/resources/depth.ftl"],
  ["term-shadow", "term-shadow", {"name" => "EXTERNAL"}, "testsuite/semantics/resources/features.ftl"],
  ["attr-args-placeable", "attr-args-placeable", {}, "testsuite/semantics/resources/features.ftl"],
  ["nested-placeable", "nested-placeable", {}, "testsuite/semantics/resources/features.ftl"],
  ["literal-string-selector", "literal-string-selector", {}, "testsuite/semantics/resources/features.ftl"],
  ["literal-number-selector", "literal-number-selector", {}, "testsuite/semantics/resources/features.ftl"],
  ["null-value-ref", "null-value-ref", {}, "testsuite/semantics/resources/features.ftl"],
  ["attr-self-ref", "attr-self-ref", {}, "testsuite/semantics/resources/features.ftl"],
].freeze

ERROR_CASES = [
  ["unknown-message", "testsuite/semantics/resources/core.ftl", "unknown-message"],
  ["cycle-a", "testsuite/semantics/resources/cycle.ftl", "cycle-a"],
  ["cycle-b", "testsuite/semantics/resources/cycle.ftl", "cycle-b"],
  ["self-cycle", "testsuite/semantics/resources/features.ftl", "self-cycle"],
  ["select-without-default", "testsuite/semantics/resources/select-no-default.ftl", "bad-select"],
].freeze

def format_or_error(resource, id, vars)
  begin
    bundle = Rhoella::Bundle.new.add_resource(File.read(resource))
    {"message" => id, "vars" => vars, "expected" => bundle.format(id, vars)}
  rescue Rhoella::Error => e
    {"message" => id, "vars" => vars, "error" => e.class.name.split("::").last}
  end
end

core = CORE_CASES.to_h do |case_id, message_id, vars, resource|
  [case_id, format_or_error(resource || "testsuite/semantics/resources/core.ftl",
                             message_id, vars)]
end
File.write("testsuite/semantics/expected/core.json", JSON.pretty_generate(core))

errors = ERROR_CASES.to_h do |case_id, resource, message_id|
  [case_id, format_or_error(resource, message_id, {})]
end
File.write("testsuite/semantics/expected/errors.json", JSON.pretty_generate(errors))
warn "vectors written"
