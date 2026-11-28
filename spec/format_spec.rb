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

  it "raises on references outside the catalog" do
    expect { described_class.format("{ nowhere }") }
      .to raise_error(Rhoella::ResolutionError, /nowhere/)
  end
end
