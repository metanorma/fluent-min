# frozen_string_literal: true

# Generates the expected-resolution vectors from the Ruby reference
# (the arbiter). Usage: ruby tools/gen_vectors.rb  — writes
# testsuite/semantics/expected/core.json and testsuite/semantics/expected/errors.json.

require "json"
require_relative "../reference/ruby/fluent_min"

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
].freeze

ERROR_CASES = [
  ["unknown-message", "testsuite/semantics/resources/core.ftl", "unknown-message"],
  ["cycle-a", "testsuite/semantics/resources/cycle.ftl", "cycle-a"],
  ["cycle-b", "testsuite/semantics/resources/cycle.ftl", "cycle-b"],
  ["too-deep", "testsuite/semantics/resources/depth.ftl", "deep1"],
  ["select-without-default", "testsuite/semantics/resources/select-no-default.ftl", "bad-select"],
].freeze

def format_or_error(resource, id, vars)
  begin
    bundle = FluentMin::Bundle.new.add_resource(File.read(resource))
    {"message" => id, "vars" => vars, "expected" => bundle.format(id, vars)}
  rescue FluentMin::Error => e
    {"message" => id, "vars" => vars, "error" => e.class.name.split("::").last}
  end
end

core = CORE_CASES.to_h do |case_id, message_id, vars|
  [case_id, format_or_error("testsuite/semantics/resources/core.ftl", message_id, vars)]
end
File.write("testsuite/semantics/expected/core.json", JSON.pretty_generate(core))

errors = ERROR_CASES.to_h do |case_id, resource, message_id|
  [case_id, format_or_error(resource, message_id, {})]
end
File.write("testsuite/semantics/expected/errors.json", JSON.pretty_generate(errors))
warn "vectors written"
