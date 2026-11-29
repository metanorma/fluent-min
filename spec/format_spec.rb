# frozen_string_literal: true

require "rhoella"

# The direct pattern-formatting entry point: hosts whose catalogs live
# outside FTL resources (label vocabularies carrying message values).
# Regression: the v2 parser rewrite dropped Parser.pattern_of and left
# this entry point broken; nothing in the parse suite exercises it.
RSpec.describe Rhoella do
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
    expect(described_class.format("Hi { $absent }", {})).to eq("Hi {$absent}")
    expect(described_class.format("N { NUMBER($n, min: 2) }", "n" => 3))
      .to eq("N {NUMBER()}")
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
