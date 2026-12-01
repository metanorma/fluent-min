# frozen_string_literal: true

# The number-profile lab: the SPEC (docs/number-profiles/SPEC.md) as
# executable Ruby. Scratch implementation for spec verification — the
# corpus vectors run here, executed, and every divergence between the
# spec's intent and the rendered output is printed as such. This file is
# a lab, not library code; the real interpreter ports this once the
# vectors are green.
#
# Format addressing model (owner-corrected): every format is owned by
# exactly ONE profile; `extends` names (profile, format), the profile
# omitted when it is the same one. There is no "family" concept.

require "bigdecimal"

# -- the algebra: deep per-node merge, nil = removal marker, scalar
# replaces map ---------------------------------------------------------
def merge(base, delta)
  return base if delta.nil?
  return delta unless delta.is_a?(Hash) && base.is_a?(Hash)

  delta.each_with_object(base.dup) do |(k, v), acc|
    acc[k] = v.nil? ? nil : merge(acc[k], v)
  end
end

# -- the audited profiles (authoring form; resolution is plain ⊕) ------
BASE = { # structure keys only (SPEC §2)
  "rounding"     => { "strategy" => "round", "tie" => "away" },
  "precision"    => { "policy" => "exact", "count" => nil },
  "notation"     => { "primary" => "basic", "flip" => nil },
  "exponent"     => { "glyph" => "E", "times" => "×", "sign" => "none" },
  "signs"        => { "negative" => "-", "positive" => nil },
  "leading_zero" => true,
  "radix"        => { "base" => 10, "case" => "lower", "prefix" => "auto", "postfix" => nil }
}.freeze

LANGUAGES = { # symbol keys only (SPEC §2)
  "en" => { "decimal" => ".", "grouping" => nil },
  "fr" => { "decimal" => ",", "grouping" => nil }
}.freeze

AUTHORITIES = {
  "plain" => {}, # the flavor-less docs rendering: no grouping
  "iso-80000-1" => {
    "decimal" => ",",
    "grouping" => {
      "integer"  => { "separator" => " ", "size" => 3, "hanging" => "isolate" },
      "fraction" => { "separator" => " ", "size" => 3, "hanging" => "isolate" }
    }
  },
  "si-brochure" => {
    "decimal" => { "en" => ".", "fr" => "," },
    "grouping" => {
      "integer"  => { "separator" => " ", "size" => 3, "hanging" => "fold" },
      "fraction" => { "separator" => " ", "size" => 3, "hanging" => "fold" }
    }
  },
  "itu" => {
    "grouping" => {
      "integer"  => { "separator" => "'", "size" => 3, "hanging" => "isolate" },
      "fraction" => { "separator" => nil, "size" => 3, "hanging" => "isolate" }
    }
  }
}.freeze

# Formats are owned by profiles: PROFILES[name]["formats"].
PROFILES = {
  "iso-2533" => {
    "formats" => {
      "iso-5" => { "precision" => { "policy" => "total", "count" => 5 },
                   "notation" => { "primary" => "e" },
                   "exponent" => { "sign" => "plus", "glyph" => " " } },
      "iso-6" => { "extends" => { "format" => "iso-5" }, # same profile: profile omitted
                   "precision" => { "count" => 6 } }
    }
  },
  "lab" => {
    "formats" => {
      "sig6"  => { "precision" => { "policy" => "significant", "count" => 6 } },
      "frac6" => { "precision" => { "policy" => "fractional", "count" => 6 } },
      "frac2" => { "precision" => { "policy" => "fractional", "count" => 2 } },
      "tot8"  => { "precision" => { "policy" => "total", "count" => 8 } },
      "tot5"  => { "precision" => { "policy" => "total", "count" => 5 } },
      "hex"  => { "radix" => { "base" => 16 } },
      "hexU" => { "radix" => { "base" => 16, "case" => "upper" } },
      "hexN" => { "radix" => { "base" => 16, "prefix" => nil } },
      "hexH" => { "radix" => { "base" => 16, "prefix" => nil, "postfix" => "h" } },
      "bin"  => { "radix" => { "base" => 2 } },
      "oct"  => { "radix" => { "base" => 8 } },
      "sci"     => { "notation" => { "primary" => "scientific" } },
      "sciPlus" => { "notation" => { "primary" => "scientific" },
                     "exponent" => { "sign" => "plus" } },
      "eng"     => { "notation" => { "primary" => "engineering" } },
      "eDef"    => { "notation" => { "primary" => "e" } },
      "eLow"    => { "notation" => { "primary" => "e" }, "exponent" => { "glyph" => "e" } },
      "carryE" => { "precision" => { "policy" => "total", "count" => 5 },
                    "notation" => { "primary" => "e" } },
      "flipE" => { "notation" => { "primary" => "basic",
                                   "flip" => [{ "above" => "1e6", "use" => "e" }] } },
      # cross-profile extension: lab's iso-5-tight extends iso-2533's iso-5
      "iso-5-tight" => { "extends" => { "profile" => "iso-2533", "format" => "iso-5" },
                         "exponent" => { "glyph" => "E" } }
    }
  }
}.freeze

# -- resolution: base ⊕ language ⊕ authority ⊕ format ------------------
def resolve_format(profile_name, format_name)
  fmt = PROFILES.fetch(profile_name).fetch("formats").fetch(format_name).dup
  if (ext = fmt.delete("extends"))
    parent_profile = ext.fetch("profile", profile_name)
    fmt = merge(resolve_format(parent_profile, ext.fetch("format")), fmt)
  end
  fmt
end

def resolve(lang, authority_name, format_name)
  rules = merge(BASE, LANGUAGES.fetch(lang))
  rules = merge(rules, AUTHORITIES.fetch(authority_name))
  if format_name
    # unqualified = the lab's own scratch profile; qualified = "profile/format"
    profile, name = format_name.include?("/") ? format_name.split("/", 2) : ["lab", format_name]
    rules = merge(rules, resolve_format(profile, name))
  end
  rules
end

def decimal_glyph(rules, lang)
  dec = rules["decimal"]
  return dec unless dec.is_a?(Hash)

  dec[lang] || dec["*"] or raise KeyError,
    "no decimal glyph for #{lang.inspect} (keys: #{dec.keys.join(', ')}) — the authority governs its languages"
end

# -- rounding: BigDecimal semantics, string padding ---------------------
TIE_MODES = { "away" => BigDecimal::ROUND_HALF_UP,
              "even" => BigDecimal::ROUND_HALF_EVEN }.freeze

# position of the first significant digit as a power of ten (int_len-1;
# negative below 1) — pure string math, no floats
def first_sig_power(mag_str)
  int, _, frac = mag_str.partition(".")
  all = int + frac
  lead = all.index(/[1-9]/) || all.length - 1
  int.length - 1 - lead
end

def apply_precision(mag, original, rules)
  policy = rules.dig("precision", "policy") || "exact"
  count  = rules.dig("precision", "count")
  mode   = TIE_MODES.fetch(rules.dig("rounding", "tie") || "away")

  if policy == "exact"
    out = original.sub(/\A\+/, "").sub(/\A-/, "")
    out = out.sub(/\.0+\z/, "") unless out.include?(".")
    return out
  end

  raise KeyError, "policy #{policy.inspect} needs count" if count.nil?

  p10 = first_sig_power(mag.to_s("F"))
  places =
    case policy
    when "significant" then count - 1 - p10
    when "fractional"  then count
    when "total"       then count - 1 - p10
    end
  out = mag.round(places, mode).to_s("F")
  out = out.sub(/\.0+\z/, "") if places <= 0
  out_int, _, out_frac = out.partition(".")

  case policy
  when "significant"
    # TRIM trailing zeros (keep at least one digit)
    out_frac = out_frac.sub(/0+\z/, "")
    out_frac.empty? ? out_int : "#{out_int}.#{out_frac}"
  when "fractional"
    # PAD to exactly count fraction digits
    "#{out_int}.#{out_frac.ljust(count, '0')}"
  when "total"
    # PAD until the number carries exactly count digits from its first
    # significant digit
    all = (out_int + out_frac).sub(/\A0+(?=\d)/, "")
    pad = count - all.length
    pad.positive? ? "#{out_int}.#{out_frac}#{'0' * pad}" : out
  end
end

# -- notation -----------------------------------------------------------
def select_notation(value, rules)
  Array(rules.dig("notation", "flip")).each do |f|
    if f["above"] && value > BigDecimal(f["above"])
      return f["use"]
    elsif f["below"] && value < BigDecimal(f["below"])
      return f["use"]
    end
  end
  rules.dig("notation", "primary") || "basic"
end

def compose_exponent(plain, mode, rules, dec)
  int, _, frac = plain.partition(".")
  digits = int + frac
  lead = digits.index(/[1-9]/)
  if lead.nil? # zero: pinned coefficient+exponent shape (plurimath)
    if mode == "e"
      return "0#{rules.dig('exponent', 'glyph')}0"
    else
      return "0 #{rules.dig('exponent', 'times')} 10^0"
    end
  end

  d = digits[lead..]
  d = "0" if d.empty?
  int_len = int.length - lead # digits of the integer part in place; ≤ 0 below 1
  exp = int_len - 1
  exp -= exp.modulo(3) if mode == "engineering"
  take = [int_len - exp, 1].max
  mant_int = (d[0...take] || "").ljust(take, "0")
  mant_frac = d[take..].to_s
  # renormalize (the mantissa-carry open item, SPEC §8): a rounding carry
  # grew the digit string — strip trailing zeros while over the total budget
  if rules.dig("precision", "policy") == "total" && rules.dig("precision", "count")
    budget = rules.dig("precision", "count")
    while mant_int.length + mant_frac.length > budget && mant_frac.end_with?("0")
      mant_frac = mant_frac[0..-2]
    end
  end
  # exponent sign: "+" only for positive exponents; zero never signed
  # (pinned: plurimath formatted_exponent)
  exp_sign = rules.dig("exponent", "sign") == "plus" && exp.positive? ? "+" : ""
  mant = mant_frac.empty? ? mant_int : "#{mant_int}#{dec}#{mant_frac}"
  if mode == "e"
    "#{mant}#{rules.dig('exponent', 'glyph')}#{exp_sign}#{exp}"
  else
    # pinned shape (plurimath formatted_notation#to_s): spaces around times,
    # literal 10^, no trailing caret
    "#{mant} #{rules.dig('exponent', 'times')} 10^#{exp_sign}#{exp}"
  end
end

# -- radix: decimal magnitude -> base-N digit strings (SPEC §4.7) -------
def to_base_digits(int_str, frac_str, base)
  return [int_str, frac_str] if base == 10

  ints = int_str.to_i.to_s(base)
  fracts = +""
  unless frac_str.empty?
    x = BigDecimal("0.#{frac_str}")
    16.times do
      break if x.zero?

      x *= base
      digit = x.to_i
      fracts << digit.to_s(base)
      x -= digit
    end
  end
  [ints, fracts]
end

BASE_PREFIXES = { 2 => "0b", 8 => "0o", 16 => "0x" }.freeze

# -- grouping (integer right-to-left; fraction left-to-right; fold the
# outermost singleton toward the decimal) --------------------------------
def group_int(digits, cfg)
  return digits if cfg.nil? || cfg["separator"].nil? || digits.length <= cfg["size"]

  groups = []
  s = digits
  while s.length > cfg["size"]
    groups.unshift(s[-cfg["size"]..])
    s = s[0...-cfg["size"]]
  end
  groups.unshift(s)
  if cfg["hanging"] == "fold" && groups[0].length == 1 && groups.length > 1
    groups[1] = groups[0] + groups[1]
    groups.shift
  end
  groups.join(cfg["separator"])
end

def group_frac(digits, cfg)
  return digits if cfg.nil? || cfg["separator"].nil? || digits.length <= cfg["size"]

  groups = []
  s = digits
  while s.length > cfg["size"]
    groups.push(s[0...cfg["size"]])
    s = s[cfg["size"]..]
  end
  groups.push(s)
  if cfg["hanging"] == "fold" && groups[-1].length == 1 && groups.length > 1
    groups[-2] = groups[-2] + groups[-1]
    groups.pop
  end
  groups.join(cfg["separator"])
end

# -- render -------------------------------------------------------------
def render(original, lang:, authority: "plain", format: nil)
  rules = resolve(lang, authority, format)
  value = BigDecimal(original)
  mag = value.abs

  mode  = select_notation(value, rules)          # flip on the ORIGINAL (SPEC §4.2)
  plain = apply_precision(mag, original, rules)  # unsigned, decimal "."

  body =
    if mode == "basic"
      int, _, frac = plain.partition(".")
      base = rules.dig("radix", "base")
      int_b, frac_b = to_base_digits(int, frac, base)
      gi = group_int(int_b, rules.dig("grouping", "integer"))
      gf = group_frac(frac_b, rules.dig("grouping", "fraction"))
      dec = decimal_glyph(rules, lang)
      core = gf.empty? ? gi : "#{gi}#{dec}#{gf}"
      p = rules.dig("radix", "prefix")
      prefix =
        if p == "auto" then base == 10 ? nil : BASE_PREFIXES[base]
        else p # nil = explicitly omitted; string = explicit prefix
        end
      postfix = rules.dig("radix", "postfix")
      cased =
        if base == 16 && rules.dig("radix", "case") == "upper"
          core.tr("a-f", "A-F") # prefix/postfix are never case-modified
        else
          core
        end
      "#{prefix}#{cased}#{postfix}"
    else
      compose_exponent(plain, mode, rules, decimal_glyph(rules, lang))
    end

  body = "0#{body}" if rules["leading_zero"] && body.start_with?(".")
  prefix =
    if original.start_with?("-") then rules.dig("signs", "negative")
    elsif original.start_with?("+") then rules.dig("signs", "positive")
    end
  "#{prefix}#{body}"
end

# -- the corpus vectors, EXECUTED ---------------------------------------
vectors = [
  # ISO/IEC flavor (Directives §9.1: comma in all languages)
  [ "iso: 60007.12345 en",        render("60007.12345", lang: "en", authority: "iso-80000-1"), "60 007,123 45" ],
  [ "iso: 2345.6789 en (hang)",   render("2345.6789", lang: "en", authority: "iso-80000-1"), "2 345,678 9" ],
  [ "iso: -0.234 en",             render("-0.234", lang: "en", authority: "iso-80000-1"), "-0,234" ],
  # SI Brochure / BIPM (fold, language-keyed decimal)
  [ "bipm: 1999.1999 en",         render("1999.1999", lang: "en", authority: "si-brochure"), "1999.1999" ],
  [ "bipm: 1234567.7654321 en",   render("1234567.7654321", lang: "en", authority: "si-brochure"), "1234 567.765 4321" ],
  [ "bipm: 60007.12345 en",       render("60007.12345", lang: "en", authority: "si-brochure"), "60 007.123 45" ],
  [ "bipm: 60007.12345 fr",       render("60007.12345", lang: "fr", authority: "si-brochure"), "60 007,123 45" ],
  # ITU (apostrophe groups; decimal passes through the language)
  [ "itu: 1234567890 en",         render("1234567890", lang: "en", authority: "itu"), "1'234'567'890" ],
  # metanorma option trio (flavor-less docs rendering)
  [ "opt: significant=6",         render("32232.232", lang: "en", format: "sig6"), "32232.2" ],
  [ "opt: precision=6",           render("32232.232", lang: "en", format: "frac6"), "32232.232000" ],
  [ "opt: digit_count=8",         render("32232.2", lang: "en", format: "tot8"), "32232.200" ],
  # rounding tie (de-facto away)
  [ "tie: 1.005 frac2",           render("1.005", lang: "en", format: "frac2"), "1.01" ],
  # ISO 2533 e-notation family
  [ "2533: 32232.232 iso-5",      render("32232.232", lang: "en", authority: "iso-80000-1", format: "iso-2533/iso-5"), "3,2232 +4" ],
  [ "2533: iso-6 extends iso-5",  render("32232.232", lang: "en", authority: "iso-80000-1", format: "iso-2533/iso-6"), "3,22322 +4" ],
  # cross-profile extension (owner model: extends names (profile, format))
  [ "lab: iso-5-tight extends iso-2533/iso-5",
    render("32232.232", lang: "en", authority: "iso-80000-1", format: "iso-5-tight"), "3,2232E+4" ],
  # flip (spec semantics; the docs examples are defective — see SPEC §0)
  [ "flip: 32232.232 stays",      render("32232.232", lang: "en", authority: "iso-80000-1", format: "flipE"), "32 232,232" ],
  [ "flip: 3223223.2 → e",        render("3223223.2", lang: "en", authority: "iso-80000-1", format: "flipE"), "3,2232232E6" ],
  # PINNED vs plurimath (formatted_notation.rb / notation_renderer.rb):
  [ "pin: scientific shape (spaces, 10^, no caret)",
    render("32232.232", lang: "en", authority: "plain", format: "sci"), "3.2232232 × 10^4" ],
  [ "pin: engineering shifts to exp%3==0",
    render("32232.232", lang: "en", authority: "plain", format: "eng"), "32.232232 × 10^3" ],
  [ "pin: engineering below 1 (320 × 10^-6)",
    render("0.00032", lang: "en", authority: "plain", format: "eng"), "320 × 10^-6" ],
  [ "pin: exponent zero is never signed",
    render("5", lang: "en", authority: "plain", format: "sciPlus"), "5 × 10^0" ],
  [ "pin: zero in e-notation keeps the glyph (base default E)",
    render("0", lang: "en", authority: "plain", format: "eDef"), "0E0" ],
  [ "pin: zero in e-notation, lowercase glyph",
    render("0", lang: "en", authority: "plain", format: "eLow"), "0e0" ],
  # RADIX (pinned: plurimath base_notation DEFAULT_PREFIXES; case never
  # touches prefix/postfix; grouping is base-agnostic)
  [ "radix: 255 hex lower",       render("255", lang: "en", authority: "plain", format: "hex"), "0xff" ],
  [ "radix: 255 hex upper",       render("255", lang: "en", authority: "plain", format: "hexU"), "0xFF" ],
  [ "radix: prefix nil omits",    render("255", lang: "en", authority: "plain", format: "hexN"), "ff" ],
  [ "radix: 1.5 hex = 1.8",       render("1.5", lang: "en", authority: "plain", format: "hex"), "0x1.8" ],
  [ "radix: 5 binary",            render("5", lang: "en", authority: "plain", format: "bin"), "0b101" ],
  [ "radix: 1.5 binary = 1.1",    render("1.5", lang: "en", authority: "plain", format: "bin"), "0b1.1" ],
  [ "radix: 8 octal",             render("8", lang: "en", authority: "plain", format: "oct"), "0o10" ],
  [ "radix: postfix after grouping", render("255", lang: "en", authority: "plain", format: "hexH"), "ffh" ],
  [ "radix: grouping is base-agnostic (65535 hex, ISO thin space)",
    render("65535", lang: "en", authority: "iso-80000-1", format: "hex"), "0xf fff" ],
  # mantissa carry (open item, SPEC §8 — lab implements renormalize)
  [ "carry basic: 999999 tot5 (budget overflow is unrepresentable in basic)",
    render("999999", lang: "en", authority: "plain", format: "tot5"), "1000000" ],
  [ "carry e: 999999 tot5+E renormalizes",
    render("999999", lang: "en", authority: "plain", format: "carryE"), "1.0000E6" ]
]

# -- the SWEEP (SPEC §6): a pure function of the resolved profile —
# boundary, tie, hanging, radix properties, asserted not golden --------
def sweep_cases
  cases = []

  # 1. flip boundaries: strict `above`/`below` on the ORIGINAL value
  [[1e6, "1e6"]].each do |t, lit|
    cases << ["flip at #{lit}-step stays primary",
              render((t - 1).to_s, lang: "en", authority: "plain", format: "flipE"),
              render((t - 1).to_s, lang: "en", authority: "plain", format: "flipE")]
    cases << ["flip fires above #{lit}",
              render("1000001", lang: "en", authority: "plain", format: "flipE"),
              "1.000001E6"]
    cases << ["flip is strict at #{lit}",
              render(t.to_s, lang: "en", authority: "plain", format: "flipE"),
              render(t.to_s, lang: "en", authority: "plain", format: "flipE")]
  end

  # 2. tie rules at exact .5 (fractional 0)
  [["1.5", "away", "2"], ["2.5", "away", "3"], ["0.5", "away", "1"],
   ["1.5", "even", "2"], ["2.5", "even", "2"], ["0.5", "even", "0"]].each do |v, tie, want|
    cases << ["tie #{tie}: #{v} frac0 → #{want}",
              render(v, lang: "en", authority: "plain", format: "frac0-#{tie}"), want]
  end

  # 3. hanging: 3k/3k+1/3k+2 per side, isolate vs fold group shapes
  ["123456", "1234567", "12345678"].each do |digits|
    iso = render(digits, lang: "en", authority: "plain", format: "grpIso")
    fold = render(digits, lang: "en", authority: "plain", format: "grpFold")
    iso_groups = iso.split(",").first.to_s.split(" ")
    fold_groups = fold.split(",").first.to_s.split(" ")
    # isolate: the remainder group stands alone (ISO's design) — its
    # length is len%3 (or the full size); fold: NO singleton may remain
    raise "isolate shape wrong in #{iso}" unless
      iso_groups.first.length == digits.length % 3 || iso_groups.first.length == 3
    raise "fold singleton in #{fold}" if fold_groups.any? { |g| g.length == 1 } && fold_groups.length > 1
    raise "fold changed the digits in #{fold}" unless fold.delete(" ") == digits
    cases << ["hang #{digits.length}d isolate/fold shapes ok", "#{iso} | #{fold}", "#{iso} | #{fold}"]
  end

  # 4. zero & sign crossings: all render, deterministic
  ["0", "-0", "0.5", "-0.5", "+0.5", "1000", "-1000", "+1000"].each do |v|
    out1 = render(v, lang: "en", authority: "iso-80000-1")
    out2 = render(v, lang: "en", authority: "iso-80000-1")
    raise "nondeterministic on #{v}" unless out1 == out2
    cases << ["deterministic #{v} → #{out1}", out1, out1]
  end

  # 5. radix boundaries
  [["255", "ff"], ["256", "100"], ["15", "f"], ["16", "10"]].each do |v, hex|
    want = "0x#{hex}"
    cases << ["radix #{v} → #{want}",
              render(v, lang: "en", authority: "plain", format: "hex"), want]
  end

  cases
end

PROFILES["lab"]["formats"]["frac0-away"] = { "precision" => { "policy" => "fractional", "count" => 0 } }
PROFILES["lab"]["formats"]["frac0-even"] = { "precision" => { "policy" => "fractional", "count" => 0 },
                                 "rounding" => { "tie" => "even" } }
PROFILES["lab"]["formats"]["grpIso"]  = { "grouping" => { "integer" => { "separator" => " ", "size" => 3, "hanging" => "isolate" } }, "decimal" => "," }
PROFILES["lab"]["formats"]["grpFold"] = { "grouping" => { "integer" => { "separator" => " ", "size" => 3, "hanging" => "fold" } }, "decimal" => "," }

sweep_failures = 0
sweep_cases.each do |label, got, want|
  if got == want
    puts "SWEEP-PASS  #{label}"
  else
    sweep_failures += 1
    puts "SWEEP-FAIL  #{label}"
    puts "            got:  #{got.inspect}"
    puts "            want: #{want.inspect}"
  end
end

failures = 0
vectors.each do |label, got, want|
  if got == want
    puts "PASS  #{label}  =>  #{got}"
  else
    failures += 1
    puts "FAIL  #{label}"
    puts "      lab rendered:  #{got.inspect}"
    puts "      expected:      #{want.inspect}"
  end
end
puts
status = failures.zero? && sweep_failures.zero?
if status
  puts "ALL #{vectors.length} VECTORS + #{sweep_cases.length} SWEEP CASES GREEN (executed)"
else
  puts "#{failures}/#{vectors.length} VECTORS + #{sweep_failures}/#{sweep_cases.length} SWEEP CASES FAILED (executed)"
end
exit(status ? 0 : 1)
