# frozen_string_literal: true

# Generates the expected-resolution vectors from the Ruby reference
# (the arbiter). Usage: ruby tools/gen_vectors.rb  — writes
# testsuite/semantics/expected/core.json and testsuite/semantics/expected/errors.json.

ENV["RHOELLA_ENGINE"] = "ruby"

require "json"
$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"

# The committed vendor/cldr/ tree is the dev fixture; the loader resolves
# the installed rhoella-cldr gem / ENV when no explicit path is given.
# The vectors drive the plural-select surfaces, so they point at the
# fixture explicitly.
Rhoella::Cldr.data_path = File.expand_path("../vendor/cldr", __dir__)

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
  # The CLDR package surfaces (rhoella#22/#23): SPELLOUT, ORDINAL, LIST
  # through the default registry, en plus ja/zh catalogs.
  ["cldr-clause", "clause", {"n" => 42}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-clause-ja", "clause-ja", {"n" => 42}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-clause-zh", "clause-zh", {"n" => 42}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-clause-big", "clause-big", {"n" => 12345}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-clause-negative", "clause-negative", {"n" => -3}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-annex", "annex", {"n" => 3}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-annex-de", "annex-de", {"n" => 9}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-annex-ja", "annex-ja", {"n" => 3}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-annex-hundred", "annex-hundred", {"n" => 100}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-refs", "refs", {"items" => ["ISO", "IEC", "ITU"]}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-refs-or", "refs-or", {"items" => ["ISO", "IEC", "ITU"]}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-refs-ja", "refs-ja", {"items" => ["ISO", "IEC", "ITU"]}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-refs-zh", "refs-zh", {"items" => ["ISO", "IEC", "ITU"]}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-refs-single", "refs-single", {"items" => ["ISO"]}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-refs-unknown-locale", "refs-unknown-locale",
   {"items" => ["ISO", "IEC"]}, "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-spellout-fallback", "spellout-fallback", {"n" => "soon"},
   "testsuite/semantics/resources/cldr.ftl"],
  ["cldr-ordinal-fallback", "ordinal-fallback", {"n" => 1.5},
   "testsuite/semantics/resources/cldr.ftl"],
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
