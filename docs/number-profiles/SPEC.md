# The rhoella number profile system — SPEC (design record, v15)

> **DEPRECATED (rhoella#36, owner ruling 2026-12-03).** Number rendering is
> plurimath's algorithm and the publication conventions below are plurimath
> data (plurimath#657); rhoella keeps only the CLDR number config
> (`Rhoella.number_format`, rhoella#35). The renderer this spec describes is
> deprecated and removed in a later release, together with the
> `rhoella-dictionaries` package. This document stays for the deprecation
> cycle only.

Status: design frozen at fifteen passes of record; implementation begins with the
executable lab (`tools/number_profile_lab.rb`). Normative source order: this spec,
then isodoc/plurimath CODE, then corpus vectors. The metanorma.org pages are
informative only (three logged defects).

## 1. Core

One total rule-set + one delta-merge algebra + three axes.

- **Vocabulary**: the flat typed record in §3. Every field explicit; no engine defaults.
- **Algebra** `⊕`: deep per-node map merge; `nil` is a removal marker; scalar node
  replaces a map node. Seal-time composition is associative (verified over both
  nil orderings).
- **Axes** (all are `⊕`):
  1. Inheritance: `inherits: {profile, pin}` — pins are resolved-seal sha256 digests.
  2. Specialization: `formats` (named delta-sets), `extends` (composes at PACKAGE
     BAKE; engines never see it), selection.
  3. Localization: language-keyed symbol maps, resolved by document language.

## 2. Trees and the resolution chain

- `base` = delta-root, TOTAL over STRUCTURE keys: rounding, precision, notation,
  exponent, signs, leading_zero, radix.
- `languages/<lang>.yml` = TOTAL over SYMBOL keys: decimal, grouping (separators,
  sizes, hanging), exponent.glyph/.times. Disjoint from base — composition cannot
  cancel accidentally. Totality = union coverage, checked at seal.
- Authorities = deltas. **An authority overrides the language only in keys it sets;
  omission = language pass-through.** (ISO sets `decimal ","`; BIPM sets the en/fr
  map; ITU omits decimal entirely.)
- Chain: `language ⊕ base ⊕ authority ⊕ format ⊕ element`.
- Language maps: keys are ISO 639 codes or `*`; resolution exact → `*` → invalid (loud).
  Language-keyable fields only: decimal, grouping.*.separator, exponent.glyph,
  exponent.times, signs.negative/.positive, radix.prefix/.postfix. Structure fields
  are never language-keyed.

## 3. Options vocabulary

```yaml
decimal: ","                          # symbol | lang-map
grouping:
  integer:  {separator: " ", size: 3, hanging: isolate}   # isolate | fold
  fraction: {separator: " ", size: 3, hanging: isolate}
rounding:   {strategy: round, tie: away}                  # round|truncate × away|even
precision:  {policy: exact, count: null}                  # exact|significant|fractional|total
notation:   {primary: basic, flip: null}                  # basic|e|scientific|engineering
                                                            # flip: [{above|below: "1e6", use: e}, …]
exponent:   {glyph: "E", times: "×", sign: none}          # sign: none|plus (positive exponents only)
signs:      {negative: "-", positive: null}               # "+" input auto-sets positive
leading_zero: true
radix:      {base: 10, case: lower, prefix: null, postfix: null}   # 2|8|10|16
```

## 4. Interpreter (fixed semantics; schema version carries behavior)

Order is normative: **parse → flip-select (on the ORIGINAL value) → round/pad →
compose → signs → grouping → affixes.**

1. Parse the metanorma input grammar (decimal; 0x/0o/0b incl. fractional;
   e-notation), en-US.
2. Flip: `notation.flip` conditions evaluated on the original value; else `primary`.
3. Round/pad — one step from the original value, never cascaded:

   | policy      | budget                                  | after rounding |
   |-------------|------------------------------------------|----------------|
   | exact       | none                                     | metanorma normalise (trim input noise, keep entered fraction) |
   | significant | N sig digits from first significant      | TRIM trailing zeros |
   | fractional  | N digits after the point                 | PAD zeros to exactly N |
   | total       | N digits of the significand (exponent modes) / whole number (basic) | PAD to exactly N |

   Zero bypasses the significant budget. Tie rules: `away` (metanorma de-facto:
   1.005→1.01) | `even` (Annex B Rule A — pinned by authorities only when the
   corpus parity gate proves it).
4. Compose: basic = plain; e/scientific = 1-integer-digit mantissa + `glyph`;
   engineering = exponent multiple of three + `times`; `exponent.sign=plus` renders
   "+" for positive exponents only. Mantissa carry (9.999→10.000) and the exact
   e/scientific rendering split are CODE-PINNED open items — decided by corpus.
5. Signs: negative/positive attached with no space; leading zero for |n| < 1.
6. Grouping: integer side right-to-left, fraction side left-to-right; per-side
   separator/size; `fold` merges a group ONLY when its size is 1, outermost
   singleton merging toward the decimal ("1234 567"; "765 4321"). Base-agnostic
   (applies to rendered digits in any base).
7. Radix affixes: prefix before, postfix after grouping.

## 5. Errors

`ProfileError` (alongside `CldrError`), loud everywhere: seal-time — unknown key,
schema mismatch, extends cycle/missing name/unverified pin, totality violation,
lang-map without resolution, vector/schema mismatch; runtime — unresolvable
language, impossible states (none by construction).

## 6. Verification

- `profiles/<authority>/<name>.yml` + sibling `<name>.vectors.yml` (split), both
  sealed; package-level corpus vector files allowed.
- Vectors = goldens, run on all four runtimes — equality.
- Sweep vectors = generated deterministically by a PURE function of the resolved
  profile (flip thresholds step at their own scale: 1e6 → 999 999 / 1 000 001;
  tie .5 cases; hanging at 3k/3k+1/3k+2 per side; radix boundaries + case pairs) —
  cross-runtime AGREEMENT.
- Sources are informative attribution; vectors are the machine-checked anchor.
- Acceptance gate: corpus parity — ISO 2533 + mn-samples-iso byte-identical
  old-vs-new engine before any switch flips.

## 7. Version axes

profile schema (field vocabulary) / engine semantics (interpreter behavior) /
package release (data + seals). No compat flags; cutover = the parity gate.

## 8. Pinned by execution against plurimath (2026-12-01, lab 25→34 vectors)

- **e vs scientific resolved**: `e` = coefficient + glyph + exponent;
  scientific AND engineering = coefficient + " " + times + " 10^exp"
  (literal caret, no trailing caret — the docs' ^...^ is AsciiDoc
  superscript). They differ only in exponent/mantissa computation.
- **Exponent zero is never signed** (even with `exponent_sign=plus`).
- **Zero shapes**: e → "0E0" (glyph default "E", metanorma's documented
  default; plurimath's own default "e" applies only when metanorma does
  not supply one); scientific/engineering → "0 × 10^0".
- **Mantissa carry renormalizes under exponent notation** (999999 total 5
  → 1.0000E6); in basic notation the budget is unenforceable across a
  carry — the rounded value renders whole ("1000000"), documented, not
  hidden.
- **Mantissa decimals localize** (the decimal glyph applies to
  exponent-notation coefficients).
- **Radix**: prefix "auto" (default 0b/0o/0x for base ≠ 10); explicit nil
  omits; a string overrides; case NEVER touches prefix/postfix;
  grouping is base-agnostic (counts from the decimal sign in the
  rendered digits).

**Remaining open (corpus parity arbitrates):** Rule A adoption for ISO;
large_notation flip semantics vs the defective docs examples (normative
source: isodoc code).
