# rhoella

Rhoella — a minimal Fluent (FTL) engine for Metanorma.

From the Greek ῥοία (*rhoia*, flow, stream): the ideal of fluency in its
oldest root — a stream of well-formed labels. Single implementation
semantic, four runtimes:

- `reference/ruby` — the Ruby reference; the arbiter that generates the
  conformance vectors, and the published `rhoella` gem — a runtime over
  the Rust core when the magnus extension is installed
- [rhoella/rhoella-rs](https://github.com/rhoella/rhoella-rs) — the Rust
  core: the engine every runtime binds
- sibling libraries, each vendoring this testsuite at a pinned ref and
  running their own parity + conformance CI:
  [rhoella/rhoella-py](https://github.com/rhoella/rhoella-py) (Python),
  [rhoella/rhoella-ts](https://github.com/rhoella/rhoella-ts)
  (TypeScript, wasm-deployable pure core)

## Engine

The Rust core is the engine (the owner ruling 2026-12-05); the Ruby gem is
a runtime over it. The optional magnus extension in `ext/rhoella_native`
binds the core's CLDR, collation and raw Fluent surfaces. The public API is
unchanged and falls back to the reference when the extension is absent;
`RHOELLA_ENGINE=ruby` forces the reference (the vector generator does).
Build it with `(cd ext/rhoella_native && cargo build --release)`; CI builds
it and runs the full suite, the arbiter diff and the upstream fixtures on
the Rust engine. CI also builds the source gem on main and installs it
once to prove the compile-on-install path. `release.yml` builds the
platform gems for a release tag with the oxidize-rb cross-gem matrix and
pushes them with RubyGems trusted publishing, alongside the source gem.

The platform-gem leg is the one owner-side setup: RubyGems binds a trusted
publisher to a repository and workflow, so the `rhoella` gem needs a
GitHub Actions trusted publisher for `rhoella/rhoella` with the workflow
filename `release.yml` (no environment). The source gem publishes through
the `metanorma/ci` reusable rubygems workflow, which has its own publisher
entry; the native leg is a job in this repository's `release.yml`, so it
presents a different workflow claim. Once that entry exists, the next `v*`
tag builds and pushes the platform gems.

## Supported syntax (the Fluent subset Metanorma needs)

- messages `id = pattern`; ids `[A-Za-z][A-Za-z0-9_-]*`; terms carry a
  leading `-`; message attributes `id.attr = pattern` (indented
  `.attr = value` lines)
- multiline patterns: indented continuation lines, common indent
  stripped, lines joined with "\n"
- placeables: `{ $var }`, message references `{ id }`, member
  references `{ id.attr }`, term references `{ -term }` with named
  parameters `{ -term(key: $v) }`, term member references
  `{ -term.attr }`, function references `{ FN($v) }` (uppercase callee,
  arguments may nest calls and member references), selectors
  `{ expr -> [key] pattern ... *[other] pattern }` with a mandatory
  default arm
- string literals `{"text"}` with `\"`, `\\`, `\uXXXX` and `\UXXXXXX`
  escapes, decoded as UTF-16 code units (surrogate pairs may straddle
  adjacent literals); text has no escape sequences — backslash is
  literal, per the Fluent grammar

## The function registry

Functions resolve through a per-bundle registry — the resolver has no
hard-coded builtins. A bundle starts with the default registry, which
carries:

- **NUMBER** — fluent NUMBER semantics for the default locale:
  three-digit grouping, half-up rounding to `maximumFractionDigits`
  (default 3), zero-padding to `minimumFractionDigits` and
  `minimumIntegerDigits`, `useGrouping: "false"` to disable separators;
  decimal-string math, no Float artifacts
- **SPELLOUT** — RBNF-backed number spelling over the sealed CLDR
  package: `{ SPELLOUT($n, locale: "ja", ruleset: "spellout-cardinal") }`;
  the ruleset defaults to the locale's citation cardinal (the artifact's
  role — masculine/sinokorean where CLDR genders the forms)
- **ORDINAL** — the spellout-ordinal surface (`1st` → "first", ja
  "第…"), defaulting to the locale's citation ordinal role
- **LIST** — the fluent list-conjunction builtin over the baked CLDR
  listPatterns: `{ LIST($items, conj: "and"/"or"/"unit") }` joins
  already-localized items with the locale's start/middle/end/"2"
  pairs; array variables render ", "-joined (fluent semantics), and a
  locale the package lacks falls back to the bare ", " join

Hosts add their own with `bundle.register(name, callable)`; the callable
receives the rendered positional arguments and named options (strings)
and returns the rendered string, raising `Rhoella::FunctionError` for
invalid arguments (rendered as the `FN()` argument-error fallback). An
unregistered name renders the `{FN()}` unknown-function fallback, per
upstream.

## The sealed CLDR package (the optional rhoella-cldr data gem)

The locale data is a sealed package baked offline from
unicode-org/cldr-json at a pinned release (CLDR 49 as shipped — the pin
is the `CLDR_RELEASE` constant in `tools/bake_cldr.rb`, env-overridable
for the owner's final call): plural rule strings, gregorian calendar
symbols, RBNF spellout/ordinal rule sets and list patterns for en, ja,
zh, zh-Hant, fr, de, es, ru, ar, ko, it, pt. The bake writes
`manifest.json` with a sha256 per artifact — the seal — and every
engine read is lazy and checksum-verified against it; a corrupted
package raises `Rhoella::CldrError` instead of serving wrong locale
data. Renders NEVER generate data: the artifacts are committed, CI
verifies the seal (`ruby tools/verify_cldr.rb`), and re-baking is a
deliberate, release-pinned act. The twitter_cldr equivalence sweep
(`ruby tools/verify_cldr.rb --twitter`, local — twitter_cldr is not a
dependency) pins the retirement evidence: en/ja/zh spellout, ordinals,
calendars and plurals byte-identical against twitter_cldr 6.14.

**The engine ships CODE only** (the owner's architecture decision,
rhoella#24): the data is the OPTIONAL
[rhoella/rhoella-cldr](https://github.com/rhoella/rhoella-cldr)
package. The loader resolves it in a fixed order:

1. the explicit path (`Rhoella::Cldr.data_path = dir`),
2. the installed `rhoella-cldr` gem (lazy `require
   "rhoella/cldr/data"` — silently skipped when absent, then
   `Rhoella::Cldr::Data::PATH`),
3. `ENV["RHOELLA_CLDR_DATA"]`,
4. otherwise the locale functions raise `Rhoella::CldrError` naming the
   remedy: install the rhoella-cldr gem (or set `RHOELLA_CLDR_DATA`, or
   pass `Rhoella::Cldr.data_path = ...`).

Install both when the locale surfaces are needed:

```
gem "rhoella"
gem "rhoella-cldr"
```

Pattern resolution without the locale surfaces — messages, variables,
NUMBER, exact-string selects — never reads the package. The monorepo's
committed `vendor/cldr/` remains the dev/test fixture (the sealed
bytes); CI diffs it against the published rhoella-cldr tag so the
fixture and the package can never drift.

The engine API (Kaleidl-style module functions): `Rhoella.spellout(n,
locale:, ruleset:)`, `Rhoella.ordinal(n, locale:, ruleset:)`,
`Rhoella.calendar_symbols(locale)`, `Rhoella.plural_category(n,
locale:, type:)` and `Rhoella.list(items, locale:, conj:, style:)`.
Rule syntax the RBNF evaluator does not implement raises
`Rhoella::Rbnf::UnsupportedRuleError` — the evaluator renders the
baked rule shapes (base values, `<<`/`>>`, ruleset references, decimal
formats, `[optional]` and the TR35 `[left|right]` alternative,
`$(cardinal,…)$` agreement; integers) and fails loudly on anything
else, never silently wrong.

## Selectors, plurals and isolation

- selector matching is exact string equality first; a numeric selector
  value with no exact match falls back to the **CLDR plural category**
  for the bundle locale (`[one]`/`[other]`-style keys). The plural
  rules are the compact CLDR rule strings, package-fed from the sealed
  data (no ICU dependency; `Rhoella::PluralRules`, cardinal + ordinal
  tables, `RULES` as the locale-keyed override table)
- **isolation** is on by default, like fluent.js and fluent-rs
  (`Bundle.new(use_isolating: false)` to switch off): a placeable in a
  multi-element pattern is wrapped in U+2068/U+2069 — except bare
  message references, bare term references and string literals, per
  the fluent-rs rule

## The number config (the one number surface the engine keeps)

Numbers **render in plurimath** — the STEM algorithm (radix conversion,
hex capitalization, padding, digit budgets, notation coefficients) is
plurimath's, and so are the publication conventions (ISO 80000-1, ITU,
SI Brochure) as plurimath data. rhoella owns the **l10n number config**:
what CLDR says about a locale, handed to the renderer.

```ruby
Rhoella.number_format("hi")
#=> { "cldr_release" => "49.0.0", "locale" => "hi",
#     "default_numbering_system" => "latn",
#     "symbols" => { "decimal" => ".", "group" => ",", "plusSign" => "+",
#                    "minusSign" => "-", "percentSign" => "%" },
#     "minimum_grouping_digits" => 1,
#     "patterns" => { "decimal" => "#,##,##0.###" },
#     "grouping" => { "primary" => 3, "secondary" => 2 } }

Rhoella.number_symbols("de")
#=> the raw sealed record: the symbols, "minimum_grouping_digits" ("1"),
#    "decimal_pattern" ("#,##0.###") — unchanged (rhoella#25)
```

`grouping` is read off the decimal pattern — `primary` is the rightmost
group, `secondary` the fixed size before it (`hi`/`en-IN` 3 / 2; `null`
everywhere else) — and `minimum_grouping_digits` is the CLDR rule that
keeps four-digit numbers ungrouped in `es`/`it`/`pl`/… (2). Locales the
package lacks resolve to `nil` through the subtag ladder, like every
other locale function; the data is the optional `rhoella-cldr` gem.

### Removed in 0.3.0: the number-profile renderer (rhoella#36)

The number-profile renderer (`Rhoella.render_number`,
`Rhoella::Profiles`, and the napi/PyO3 equivalents) is **removed**.
Numbers render in
[plurimath](https://rubygems.org/gems/plurimath) — the STEM algorithm
and the publication conventions (ISO 80000-1, ISO 2533, ITU, SI
Brochure) live there now — and rhoella keeps only the CLDR number
config above. The `rhoella-dictionaries` package is deprecated.

## Fluent semantics preserved

- a missing variable renders as `{$name}`
- a reference to an unknown message or attribute renders the literal
  source `{id}` / `{id.attr}`; a function call resolves through the
  bundle's registry, and an unregistered name renders `{FN()}` (name
  only, per upstream)
- a direct format of a message with no value returns **nil** — the
  null value, like fluent.js and fluent-rs (the ruling is recorded in
  `tools/run_behavior.rb`); unknown messages, unknown attributes and
  resolution errors still raise
- term parameters bind as variables inside the term; outer variables
  are NOT inherited into term resolution — only the call arguments are
- cyclic references fall back to their source form and resolution
  continues; the number of placeable resolutions per format is bounded
  (`ResolutionError`); there is no depth cap — deep acyclic chains
  resolve
- a selector without a default arm is a parse error

## Contract

`testsuite/` holds the conformance layers: `upstream/` (the
cross-implementation parser fixtures of the Fluent spec, classified in
`manifest.json`, and the fluent-rs resolution fixtures under
`upstream/behavior/`, run by `tools/run_behavior.rb` — every skip
carries a class, and the summary prints per-class counts:
whole-suite (bomb, context, transform, with named reasons) plus the
upstream fixture skip flags) and `semantics/` (resolution vectors: FTL
resources plus the expected resolutions generated by the Ruby
reference, `tools/gen_vectors.rb`, at the engine defaults — isolation
on, en plurals, the default function registry). Every runtime must
reproduce the parse classification and every resolution vector
exactly. Each runtime runs both layers in CI.

Regenerating the vectors after an intentional semantic change:

    ruby tools/gen_vectors.rb

## Runtimes

    ruby -I reference/ruby -e 'require "rhoella"; puts Rhoella::Bundle.new.add_resource(File.read("testsuite/semantics/resources/core.ftl")).format("hello", "name" => "TSE")'
    # and in the sibling repositories:
    #   rhoella-py: python3 test_parity.py
    #   rhoella-rs: cargo test
    #   rhoella-ts: npm test
