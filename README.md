# rhoella

Rhoella — a minimal Fluent (FTL) engine for Metanorma.

From the Greek ῥοία (*rhoia*, flow, stream): the ideal of fluency in its
oldest root — a stream of well-formed labels. Single implementation
semantic, four runtimes:

- `reference/ruby` — the Ruby reference; the arbiter that generates the
  conformance vectors, and the published `rhoella` gem
- sibling libraries, each vendoring this testsuite at a pinned ref and
  running their own parity + conformance CI:
  [rhoella/rhoella-py](https://github.com/rhoella/rhoella-py) (Python),
  [rhoella/rhoella-rs](https://github.com/rhoella/rhoella-rs) (Rust),
  [rhoella/rhoella-ts](https://github.com/rhoella/rhoella-ts)
  (TypeScript, wasm-deployable pure core)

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

## The number profile system (the audited metanorma vocabulary)

rhoella is more than a Fluent engine: it carries the locale layer for
normative publishing. `Rhoella.render_number` renders numbers under
**declarative YAML number profiles** — the metanorma number-formatting
vocabulary (the de-facto standard) as data, not code:

- **the profile shape** (docs/number-profiles/SPEC.md): a profile is a
  sealed YAML document over one flat typed vocabulary — `decimal`,
  `grouping` (per-side `separator`/`size`/`hanging: isolate|fold`),
  `rounding` (strategy × tie), `precision` (exact / significant /
  fractional / total), `notation` (basic | e | scientific |
  engineering, with threshold `flip`), `exponent` (glyph/times/sign),
  `signs`, `leading_zero`, `radix` (base/case/prefix/postfix) — plus
  `formats`, the profile's named per-purpose delta-sets. Every field
  explicit; no engine defaults.
- **one merge algebra, three axes**: `⊕` is a deep per-node merge with
  nil-cancellation, applied as (1) inheritance — `inherits:` with
  pinned parents, composed at load; (2) specialization — `formats`,
  addressable `(profile, format)`, `extends` composing delta-sets;
  (3) localization — language-keyed symbol maps resolved by document
  language. `base` owns the structure keys; the `languages/*.yml`
  totals own the symbol keys — disjoint, so composition cannot cancel
  accidentally.
- **the audited authorities ship as fixtures** and as the seeds of the
  rhoella-dictionaries package: `iso-80000-1` (comma in every language
  version, ISO/IEC Directives Part 2 §9.1), `si-brochure` (BIPM 5.4.4,
  language-keyed decimal, folded hanging digit), `itu` (apostrophe
  groups), `iso-2533` (the TC 20/SC 6 document family with its named
  formats — the PROFILE + FORMATS pattern)
- **the interpreter** (fixed semantics, profile-driven): parse →
  flip-select on the original value → one-step round/pad (BigDecimal
  arithmetic; away/even ties) → notation composition → signs →
  grouping → radix affixes. Loud `ProfileError` on unknown profiles,
  formats, languages and unknown profile keys — never silently
  defaulted.

```ruby
Rhoella.render_number("60007.12345", profile: "iso-80000-1")
#=> "60 007,123 45"
Rhoella.render_number("60007.12345", profile: "si-brochure", lang: "fr")
#=> "60 007,123 45"
Rhoella.render_number("32232.232", profile: "iso-2533", format: "iso-5")
#=> "3,2232 +4"
```

Profile data resolves like the CLDR package: `Rhoella::Profiles.data_path =`,
the `rhoella-dictionaries` gem, or `ENV["RHOELLA_PROFILES_DATA"]`.
`vendor/profiles/` is the dev/test fixture (the audited corpus vectors
and the property sweep live in `spec/number_profile_spec.rb`).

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
