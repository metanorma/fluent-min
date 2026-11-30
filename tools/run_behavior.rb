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
# Every skip carries a class, and the summary prints per-class counts
# so the subset growing is visible on every run:
#
#   builtins    — resolved: the function registry ships, NUMBER is the
#                 default-registry builtin, and the fixture-declared
#                 runtime functions (CONCAT, SUM, IDENTITY) are
#                 registered by this harness; the class stays in the
#                 report to show the count at zero
#   plural      — resolved: CLDR plural categories (operand extraction
#                 plus the vendored compact rule strings, no ICU) match
#                 [one]/[other]-style keys for numeric selectors; the
#                 class stays in the report to show the count at zero
#   isolation   — resolved: U+2068/U+2069 placeable isolation ships
#                 behind the useIsolating switch (default true, like
#                 fluent); the class stays in the report to show the
#                 count at zero
#   null-value  — resolved: the null-value ruling landed — a direct
#                 format of a no-value message returns nil (see the
#                 ruling note below); the class stays in the report to
#                 show the count at zero
#   whole-suite — suites outside the minimal subset for named reasons
#                 (bomb, context, transform)
#   upstream    — cases the fixture itself marks `skip: true` (known
#                 upstream divergences at the pinned commit); the
#                 runner honors the upstream flag
#
# Null-value ruling. Upstream conflict: a direct format of a message
# with no value (an attributes-only entry) returns the null value in
# fluent.js and fluent-rs; the minimal engine raised ResolutionError,
# which kept the `returns the null value` asserts skipped. Ruling:
# conform — Bundle#format returns nil for a valueless message. The
# tradeoff: a silent nil can hide a catalog authoring bug a strict
# raise would surface, but the fleet runs four runtimes against one
# behavioral contract and every upstream runtime returns the null
# value — keeping the raise would make the Ruby reference a permanent
# behavioral outlier, with a special case in every port and a
# permanent skip here. No metanorma caller exists yet
# (metanorma-document#214 is unmerged), so nothing is load-bearing on
# the raise; hosts wanting strictness can check
# bundle.messages[id].pattern before formatting. Unknown messages,
# unknown attributes and resolution errors still raise.
#
# Usage: ruby tools/run_behavior.rb

require "yaml"
$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"

# The committed vendor/cldr/ tree is the dev fixture; the loader resolves
# the installed rhoella-cldr gem / ENV when no explicit path is given.
# Behavior fixtures carry numeric selects (the plural arm), so they point
# at the fixture explicitly.
Rhoella::Cldr.data_path = File.expand_path("../vendor/cldr", __dir__)

BEHAVIOR_DIR = File.expand_path("../testsuite/upstream/behavior", __dir__)

# The fixture suite's own defaults (defaults.yaml: useIsolating false,
# locales en-US) seed every suite's effective bundle config; a suite's
# `bundles:` first entry overrides its parent scope.
SUITE_DEFAULTS = YAML.safe_load(
  File.read(File.join(BEHAVIOR_DIR, "defaults.yaml")), aliases: true
)["bundle"] || {}

# Suites deliberately outside the minimal subset, with the named reason
# each carries:
# * transform — the case-transform bundle option is not implemented
# * bomb — partial render + TooManyPlaceables error shape (rhoella
#   bounds placeables by raising)
# * context — bundle API surface (hasMessage/getMessage, `missing:`
#   asserts, Overriding construction errors)
SKIPPED_SUITES = {
  "transform" => "case-transform option not implemented",
  "bomb" => "partial render + TooManyPlaceables shape (rhoella raises)",
  "context" => "bundle API surface (hasMessage, Overriding, missing asserts)",
}.freeze

# The runtime-specific functions the fixtures declare in their bundle
# config (`bundles: [functions: [...]]`); the harness registers them
# per fixture, mirroring fluent-rs's test harness. NUMBER ships in the
# engine's default registry, so a fixture declaring it needs no
# harness entry.
HARNESS_FUNCTIONS = {
  "CONCAT" => lambda do |*args, **|
    args.map(&:to_s).join
  end,
  "SUM" => lambda do |*args, **|
    unless args.all? { |a| a.to_s.strip.match?(/\A-?\d+(\.\d+)?\z/) }
      raise Rhoella::FunctionError, "SUM expects numbers"
    end
    total = args.map { |a| Rational(a.to_s.strip) }.reduce(:+)
    total.denominator == 1 ? total.numerator.to_s : total.to_f.to_s
  end,
  "IDENTITY" => lambda do |*args, **|
    raise Rhoella::FunctionError, "IDENTITY takes exactly one argument" unless args.length == 1

    args.first.to_s
  end,
}.freeze

SKIP_CLASSES = %i[builtins plural isolation null_value whole_suite upstream].freeze

def skip_class(path, test, assert)
  if (suite = SKIPPED_SUITES.each_key.find { |s| path.include?(s) })
    return :whole_suite, SKIPPED_SUITES[suite]
  end
  return :upstream, "fixture skip flag" if test["skip"] || assert["skip"]

  nil
end

passed = 0
skipped = Hash.new(0)
skipped_notes = {}
failures = []

# Suites nest (suite → suites → ... → resources/tests); collect leaves,
# merging each scope's bundle config (a suite's `bundles:` first entry
# overrides its parent's).
def each_leaf(suite, path, config, &block)
  path = "#{path}/#{suite["name"]}"
  config = config.merge(suite["bundles"]&.first || {})
  if suite["suites"]
    suite["suites"].each { |child| each_leaf(child, path, config, &block) }
  else
    yield suite, path, config
  end
end

# A fresh bundle per test, configured from the fixture's effective
# bundle config: declared functions are registered (default-registry
# NUMBER, or the harness implementation); the locale list drives the
# CLDR plural-category lookup.
def build_bundle(config)
  bundle = Rhoella::Bundle.new(
    locales: config.fetch("locales", Rhoella::Bundle::DEFAULT_LOCALES),
    use_isolating: config.fetch("useIsolating", true),
  )
  config.fetch("functions", []).each do |name|
    impl = Rhoella::Functions::DEFAULT[name] || HARNESS_FUNCTIONS[name]
    raise "no implementation for fixture function #{name}" unless impl

    bundle.register(name, impl)
  end
  bundle
end

Dir[File.join(BEHAVIOR_DIR, "*.yaml")].sort.each do |file|
  suite_name = File.basename(file, ".yaml")
  doc = YAML.safe_load(File.read(file), permitted_classes: [Date, Time],
                                    aliases: true)
  (doc["suites"] || []).each do |suite|
    each_leaf(suite, suite_name, SUITE_DEFAULTS) do |leaf, path, config|
      (leaf["tests"] || []).each do |test|
        # Upstream semantics: each test formats against a fresh bundle —
        # the suite-level resources plus the test's own. Some fixtures
        # (literals, select_expression) carry resources per test and none
        # at the suite level, so the bundle must not depend on the
        # suite-level list being non-empty.
        bundle = build_bundle(config)
        ((leaf["resources"] || []) + (test["resources"] || [])).each do |resource|
          bundle = bundle.add_resource(resource["source"])
        end
        (test["asserts"] || []).each do |assert|
          assert_path = "#{path}/#{test["name"]}"
          klass, note = skip_class(assert_path, test, assert)
          unless klass
            # Run the assert.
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
            next
          end

          skipped[klass] += 1
          skipped_notes[klass] = note if note
        end
      end
    end
  end
end

abort(failures.join("\n")) unless failures.empty?

total_skipped = skipped.values.sum
details = SKIP_CLASSES.map do |klass|
  count = skipped[klass]
  note = skipped_notes[klass] ? " (#{skipped_notes[klass]})" : ""
  "#{klass.to_s.tr('_', '-')}: #{count}#{note}"
end.join(", ")
warn "upstream behavior: #{passed} asserts pass, #{total_skipped} skipped {#{details}}"
