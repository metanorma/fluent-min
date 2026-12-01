# frozen_string_literal: true

require "rhoella"

# The direct pattern-formatting entry point: hosts whose catalogs live
# outside FTL resources (label vocabularies carrying message values).
# Regression: the v2 parser rewrite dropped Parser.pattern_of and left
# this entry point broken; nothing in the parse suite exercises it.
RSpec.describe Rhoella do
  # The default is isolation OFF (normative publication — see
  # Bundle's default); hosts wanting fluent's bidi isolation pass
  # use_isolating: true.
  it "formats variables" do
    expect(described_class.format("Hello, { $name }!", "name" => "TSE"))
      .to eq("Hello, TSE!")
  end

  it "formats number literals" do
    expect(described_class.format("Note { $n } to entry", "n" => 1))
      .to eq("Note 1 to entry")
  end

  it "resolves message references against the catalog" do
    expect(described_class.format(
      "Welcome to { -product } { $version }.",
      {"version" => "2.1"},
      {"-product" => "Metanorma"},
    )).to eq("Welcome to Metanorma 2.1.")
  end

  it "combines surrogate pairs straddling adjacent string literals" do
    expect(described_class.format("{\"\\uD83D\"}{\"\\uDE02\"}")).to eq("😂")
  end

  it "falls back to the literal source for references outside the catalog" do
    expect(described_class.format("See { nowhere } here")).to eq("See {nowhere} here")
  end

  it "isolates interpolated placeables when use_isolating is on" do
    bundle = Rhoella::Bundle.new(use_isolating: true).add_resource(<<~FTL)
      hi = Hi { $name }!
      ref = { $name } { intro }
      intro = brand
      literal = Hi { "you" }!
      term = { -brand-short }
      -brand-short = Metanorma
    FTL
    # Variables interpolate isolated; bare message references, bare
    # term references and string literals do not (fluent-rs rule).
    expect(bundle.format("hi", "name" => "TSE")).to eq("Hi ⁨TSE⁩!")
    expect(bundle.format("ref", "name" => "TSE")).to eq("⁨TSE⁩ brand")
    expect(bundle.format("literal")).to eq("Hi you!")
    expect(bundle.format("term")).to eq("Metanorma")
  end

  it "skips isolation with useIsolating: false" do
    bundle = Rhoella::Bundle.new(use_isolating: false).add_resource("hi = Hi { $name }!")
    expect(bundle.format("hi", "name" => "TSE")).to eq("Hi TSE!")
    expect(described_class.format("Hi { $name }!", {"name" => "TSE"}, {}, use_isolating: false))
      .to eq("Hi TSE!")
  end

  it "lists a pattern's message and term references" do
    expect(Rhoella::Parser.new(
      "See { intro } and { key.attr } with { -t(k: 1) } { $v } " \
      "{ $sel -> [x] { deep } *[o] { -other } }",
    ).references).to eq(%w[intro key -t deep -other])
  end

  it "raises on unknown top-level messages in a bundle" do
    bundle = Rhoella::Bundle.new
    expect { bundle.format("absent") }
      .to raise_error(Rhoella::ResolutionError, /absent/)
  end

  it "returns the null value for a direct format of a no-value message" do
    bundle = Rhoella::Bundle.new.add_resource(<<~FTL)
      attr-only =
          .attr = the attribute
    FTL
    expect(bundle.format("attr-only")).to be_nil
    expect(bundle.format("attr-only", {}, "attr")).to eq("the attribute")
    expect { bundle.format("attr-only", {}, "absent") }
      .to raise_error(Rhoella::ResolutionError)
  end

  it "resolves term parameters and member references" do
    bundle = Rhoella::Bundle.new.add_resource(<<~FTL)
      -product = Metanorma
      intro = See { key.attr } details.
      key = Welcome to { -product(full: "ISO") }.
        .attr = the introduction
    FTL
    expect(bundle.format("key")).to eq("Welcome to Metanorma.")
    expect(bundle.format("intro")).to eq("See the introduction details.")
  end

  it "renders missing variables and unknown functions as source fallbacks" do
    expect(described_class.format("Hi { $absent }", {}, {}, use_isolating: false))
      .to eq("Hi {$absent}")
    expect(described_class.format(
      "N { UNREGISTERED($n, min: 2) }", {"n" => 3}, {}, use_isolating: false,
    )).to eq("N {UNREGISTERED()}")
  end

  it "participates registered functions in call expressions" do
    bundle = Rhoella::Bundle.new
    bundle.register("SHOUT", lambda do |*args, **|
      raise Rhoella::FunctionError, "SHOUT takes one argument" unless args.length == 1

      args.first.to_s.upcase
    end)
    bundle.add_resource("loud = { SHOUT($word) }")
    expect(bundle.format("loud", "word" => "quiet")).to eq("QUIET")
  end

  it "renders the argument-error fallback without braces" do
    bundle = Rhoella::Bundle.new.register("NEEDS_ONE", lambda do |*args, **|
      raise Rhoella::FunctionError, "one argument required" unless args.length == 1

      args.first
    end)
    bundle.add_resource("bad = { NEEDS_ONE() }")
    expect(bundle.format("bad")).to eq("NEEDS_ONE()")
  end

  it "formats NUMBER with grouping and precision options" do
    off = { use_isolating: false }
    expect(described_class.format("N { NUMBER($n) }", {"n" => 3}, {}, off)).to eq("N 3")
    expect(described_class.format("N { NUMBER($n) }", {"n" => "1234.5"}, {}, off))
      .to eq("N 1,234.5")
    expect(described_class.format(
      "N { NUMBER($n, minimumFractionDigits: 2) }", {"n" => 3}, {}, off,
    )).to eq("N 3.00")
    expect(described_class.format(
      "N { NUMBER($n, maximumFractionDigits: 1) }", {"n" => "3.14159"}, {}, off,
    )).to eq("N 3.1")
    expect(described_class.format(
      "N { NUMBER($n, minimumIntegerDigits: 4) }", {"n" => 3}, {}, off,
    )).to eq("N 0,003")
    expect(described_class.format(
      'N { NUMBER($n, useGrouping: "false") }', {"n" => "1234.5"}, {}, off,
    )).to eq("N 1234.5")
    expect(described_class.format("N { NUMBER($n) }", {"n" => "-1234.5"}, {}, off))
      .to eq("N -1,234.5")
  end

  it "localizes NUMBER signs against the package when a locale is given" do
    off = { use_isolating: false }
    # de: dot group, comma decimal; the no-locale path stays en-US.
    expect(described_class.format(
      "N { NUMBER($n, locale: \"de\") }", {"n" => "1234.5"}, {}, off,
    )).to eq("N 1.234,5")
    expect(described_class.format(
      "N { NUMBER($n, locale: \"de-CH\") }", {"n" => "1234567.25"}, {}, off,
    )).to eq("N 1'234'567.25")
    # ja: en-shaped symbols — byte-identical to the no-locale path.
    expect(described_class.format(
      "N { NUMBER($n, locale: \"ja\") }", {"n" => "-1234.5"}, {}, off,
    )).to eq("N -1,234.5")
    # minimumGroupingDigits: min2 locales (es, it, pt-PT…) keep short
    # integers ungrouped; 4-digit numbers group from 10 000 up.
    expect(described_class.format(
      "N { NUMBER($n, locale: \"es\", maximumFractionDigits: 0) }", {"n" => "9999"}, {}, off,
    )).to eq("N 9999")
    expect(described_class.format(
      "N { NUMBER($n, locale: \"es\", maximumFractionDigits: 0) }", {"n" => "10000"}, {}, off,
    )).to eq("N 10.000")
    expect {
      described_class.format("N { NUMBER($n, locale: \"xx\") }", {"n" => 1}, {}, off)
    }.to raise_error(Rhoella::CldrError, /number symbols/)
  end

  it "rounds NUMBER with decimal-string math, no Float artifacts" do
    expect(described_class.format(
      "N { NUMBER($n, maximumFractionDigits: 2) }", {"n" => "0.995"}, {},
      use_isolating: false,
    )).to eq("N 1")
    expect(described_class.format(
      "N { NUMBER($n, maximumFractionDigits: 2) }", {"n" => "0.994"}, {},
      use_isolating: false,
    )).to eq("N 0.99")
  end

  it "renders the function fallback for a non-numeric NUMBER input" do
    expect(described_class.format(
      "N { NUMBER($n) }", {"n" => "soon"}, {}, use_isolating: false,
    )).to eq("N NUMBER()")
  end

  it "matches plural categories for numeric selectors" do
    bundle = Rhoella::Bundle.new.add_resource(<<~FTL)
      items = { $count ->
          [one] One item
         *[other] Many items
      }
      exact = { $count ->
          [3] Exactly three
         *[other] Many items
      }
    FTL
    expect(bundle.format("items", "count" => 1)).to eq("One item")
    expect(bundle.format("items", "count" => 2)).to eq("Many items")
    expect(bundle.format("items", "count" => 1.5)).to eq("Many items")
    expect(bundle.format("items", "count" => 1.0)).to eq("Many items")
    expect(bundle.format("items", "count" => "one")).to eq("One item")
    expect(bundle.format("exact", "count" => 3)).to eq("Exactly three")
  end

  it "routes plural categories through the bundle locale" do
    bundle = Rhoella::Bundle.new(locales: ["en-US"])
    expect(bundle.locales).to eq(["en-US"])
    expect(Rhoella::PluralRules.category("1", "en-US")).to eq("one")
    expect(Rhoella::PluralRules.category("0", "en-US")).to eq("other")
    expect(Rhoella::PluralRules.category("1.0", "en-US")).to eq("other")
    expect(Rhoella::PluralRules.category("21", "en")).to eq("other")
  end

  it "falls back to the source form on reference cycles and keeps resolving" do
    bundle = Rhoella::Bundle.new.add_resource(<<~FTL)
      a = { b }
      b = { c }
      c = { a }
      deep1 = 1
      deep2 = { deep1 }
      deep3 = { deep2 }
      deep4 = { deep3 }
      deep5 = { deep4 }
      deep6 = { deep5 }
      deep7 = { deep6 }
      deep8 = { deep7 }
    FTL
    expect(bundle.format("a")).to eq("{a}")
    expect(bundle.format("deep8")).to eq("1")
  end

  it "does not leak outer variables into term resolution" do
    bundle = Rhoella::Bundle.new.add_resource(<<~FTL)
      -named = { $name } Metanorma
      shadowed = { -named }
      bound = { -named(name: "ISO") }
    FTL
    expect(bundle.format("shadowed", "name" => "EXTERNAL")).to eq("{$name} Metanorma")
    expect(bundle.format("bound", "name" => "EXTERNAL")).to eq("ISO Metanorma")
  end
end
