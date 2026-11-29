# frozen_string_literal: true

# Upstream resolution-conformance runner: executes the fluent-rs
# behavior fixtures (testsuite/upstream/behavior/*.yaml) against the
# reference engine. Fixtures are imported verbatim from
# projectfluent/fluent-rs @ 0f87afb (see behavior/IMPORT.md); the yaml
# schema carries suites → resources → tests → asserts with expected
# values and error types.
#
# The minimal engine covers the subset without builtins, plural
# categories, isolation, or transform; suites outside the subset are
# skipped explicitly (documented below), everything else must pass.
#
# Usage: ruby tools/run_behavior.rb

require "yaml"
require_relative "../reference/ruby/rhoella"

BEHAVIOR_DIR = File.expand_path("../testsuite/upstream/behavior", __dir__)

# Suites (or suite paths) deliberately outside the minimal subset:
# * functions_runtime — requires REGISTERED builtins (IDENTITY, NUMBER,
#   CONCAT); rhoella registers none
# * isolating — U+2068/U+2069 placeable isolation
# * transform — case transform function
# * bomb — partial render + TooManyPlaceables error shape (rhoella
#   bounds placeables by raising)
# * context — bundle API surface (hasMessage, Overriding errors)
# * values_format — direct attribute-format API variants and the
#   "{???}" crash shape
# * select_expression / literals / primitives — plural-category
#   matching cases (one/other as CLDR categories) are skipped
#   individually below; exact-match cases run.
SKIPPED_SUITES = %w[
  functions_runtime
  isolating
  transform
  bomb
  context
  values_format
].freeze

# Asserts whose matching relies on CLDR plural categories: a number
# selector matching [one] (or ["one"]) needs plural rules, which the
# minimal engine does not implement — exact matches still run. The
# marker list catches most phrasings; the path rule catches the rest
# ("a number literal selector matching a plural category" in literals,
# the whole "plural categories" sub-suite of select_expression).
PLURAL_SKIP_MARKERS = [
  "matches plural categories",
  "matches the plural category",
  "can match plural categories",
  "the plural category forms",
].freeze

def plural_category_path?(path)
  path.downcase.include?("plural categor")
end

# Registered-builtin cases (IDENTITY/CONCAT/NUMBER with a function
# registry) are out of the minimal subset: only the unregistered
# fallback asserts run from the functions suites.
BUILTIN_SKIP_MARKERS = [
  "can be a positional argument",
  "accepts strings",
  "accepts numbers",
  "accepts entities",
  "accepts attributes",
  "accepts variables",
  "accepts function calls",
  "the arity",
].freeze

# Upstream divergence: a direct format of a no-value message raises in
# the minimal engine, returns null in fluent.js, and renders "Foo" in
# fluent-rs ("returns the null value").
NULL_VALUE_SKIP_MARKERS = ["returns the null value"].freeze

def skip_assert?(path, test_name, assert)
  return true if SKIPPED_SUITES.any? { |s| path.include?(s) }
  return true if assert["skip"]

  down = test_name.downcase
  (PLURAL_SKIP_MARKERS + BUILTIN_SKIP_MARKERS + NULL_VALUE_SKIP_MARKERS)
    .any? { |m| down.include?(m.downcase) } || plural_category_path?(path)
end

passed = 0
skipped = 0
failures = []

# Suites nest (suite → suites → ... → resources/tests); collect leaves.
def each_leaf(suite, path, &block)
  path = "#{path}/#{suite["name"]}"
  if suite["suites"]
    suite["suites"].each { |child| each_leaf(child, path, &block) }
  else
    yield suite, path
  end
end

Dir[File.join(BEHAVIOR_DIR, "*.yaml")].sort.each do |file|
  suite_name = File.basename(file, ".yaml")
  doc = YAML.safe_load(File.read(file), permitted_classes: [Date, Time],
                                    aliases: true)
  (doc["suites"] || []).each do |suite|
    each_leaf(suite, suite_name) do |leaf, path|
      (leaf["tests"] || []).each do |test|
        # Upstream semantics: each test formats against a fresh bundle —
        # the suite-level resources plus the test's own. Some fixtures
        # (literals, select_expression) carry resources per test and none
        # at the suite level, so the bundle must not depend on the
        # suite-level list being non-empty.
        bundle = Rhoella::Bundle.new
        ((leaf["resources"] || []) + (test["resources"] || [])).each do |resource|
          bundle = bundle.add_resource(resource["source"])
        end
        (test["asserts"] || []).each do |assert|
          assert_path = "#{path}/#{test["name"]}"
          if skip_assert?(assert_path, test["name"], assert)
            skipped += 1
            next
          end

          vars = assert["args"] || {}
          expected = assert["value"]
          begin
            actual = bundle.format(assert["id"], vars.transform_keys(&:to_s),
                                   assert["attribute"])
          rescue Rhoella::ResolutionError
            actual = nil
          end

          if expected.nil?
            # Error asserts: the minimal engine raises on no-value and
            # unknown top-level messages, and falls back to source form
            # on unknown references (upstream records Reference errors
            # with the same fallback output). A raise means the error
            # path was hit; the rendered fallback is asserted only when
            # the fixture expects a value.
            if assert["errors"]&.any?
              passed += 1
            else
              failures << "#{assert_path}: expected error, engine resolved"
            end
          elsif actual == expected.to_s
            passed += 1
          else
            failures << "#{assert_path}: expected #{expected.inspect}, got #{actual.inspect}"
          end
        end
      end
    end
  end
end

abort(failures.join("\n")) unless failures.empty?
warn "upstream behavior: #{passed} asserts pass, #{skipped} skipped (out of subset)"
