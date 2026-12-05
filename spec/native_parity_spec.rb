# frozen_string_literal: true

require "spec_helper"

# The Rust-core binding (rhoella#31, the owner ruling 2026-12-05): the
# same engine behind the Ruby runtime. This gate runs wherever the
# magnus extension is built; the pure-reference suite is unchanged.
RSpec.describe "the Rust engine binding", if: Rhoella::Native.available? do
  it "selects the engine from RHOELLA_ENGINE" do
    if ENV["RHOELLA_ENGINE"] == "ruby"
      expect(Rhoella::Native).not_to be_active
      expect(Rhoella::Native.engine).to eq("ruby")
    else
      expect(Rhoella::Native).to be_active
      expect(Rhoella::Native.engine).to eq("rust")
    end
  end

  it "verifies the sealed package through the core" do
    expect(Rhoella::Native.verify).to be(true)
    expect(Rhoella::Native.release).to eq(Rhoella::Cldr.release)
    expect(Rhoella::Native.locales).to eq(Rhoella::Cldr.locales)
  end

  it "matches the reference spellout, ordinal and list surfaces" do
    %w[en fr de ja zh ru].each do |locale|
      [0, 1, 2, 5, 21, 100, 1234].each do |number|
        expect(Rhoella::Native.spellout(number, locale)).to eq(Rhoella::Cldr.spellout(number, locale: locale))
        expect(Rhoella::Native.ordinal(number, locale)).to eq(Rhoella::Cldr.ordinal(number, locale: locale))
      end
    end
    expect(Rhoella::Native.list(%w[a b c], "en")).to eq(Rhoella::Cldr.list(%w[a b c], locale: "en"))
    expect(Rhoella::Native.list(%w[a b c], "fr", conj: "or")).to eq(Rhoella::Cldr.list(%w[a b c], locale: "fr", conj: "or"))
  end

  it "matches the reference display-name, calendar and number surfaces" do
    %w[en fr ja].each do |locale|
      expect(Rhoella::Native.calendar_symbols(locale)).to eq(Rhoella::Cldr.calendar_symbols(locale))
      expect(Rhoella::Native.number_symbols(locale)).to eq(Rhoella::Cldr.number_symbols(locale))
      expect(Rhoella::Native.number_format(locale)).to eq(Rhoella::Cldr.number_format(locale))
      expect(Rhoella::Native.display_name("de", locale)).to eq(Rhoella::Cldr.display_name("de", locale))
      expect(Rhoella::Native.display_name("JP", locale, kind: "territory"))
        .to eq(Rhoella::Cldr.display_name("JP", locale, kind: :territory))
    end
    expect(Rhoella::Native.list_patterns).to eq(Rhoella::Cldr.list_patterns)
    expect(Rhoella::Native.plural_rules("ru")).to eq(Rhoella::Cldr.plural_rules("ru"))
    expect(Rhoella::Native.rbnf("ja")).to eq(Rhoella::Cldr.rbnf("ja"))
  end

  it "matches the reference collation keys and comparisons" do
    pairs = [["a", "b"], ["é", "e"], ["å", "z"], ["ä", "z"], ["日", "月"], ["ﬁ", "fi"]]
    [nil, "de", "sv", "ja", "zh"].each do |locale|
      pairs.each do |a, b|
        expect(Rhoella::Native.collation_sort_key(a, locale: locale))
          .to eq(Rhoella::Collation.sort_key(a, locale: locale))
        expect(Rhoella::Native.collation_compare(a, b, locale: locale))
          .to eq(Rhoella::Collation.compare(a, b, locale: locale))
      end
    end
  end

  it "matches the reference Fluent resolution" do
    cases = [
      ["Hello, { $name }!", { "name" => "rhoella" }, {}],
      ["{ NUMBER($n) }", { "n" => "1234.5" }, {}],
      ["{ $count -> [one] one thing *[other] { $count } things }", { "count" => "1" }, {}],
      ["{ $count -> [one] one thing *[other] { $count } things }", { "count" => "2" }, {}],
      ["{ -term }", {}, { "-term" => "a term" }],
      ["{ greeting }", { "name" => "x" }, { "greeting" => "Hi, { $name }!" }]
    ]

    cases.each do |pattern, vars, messages|
      native = Rhoella::Native.format(pattern, vars, messages)
      reference = with_ruby_engine { Rhoella.format(pattern, vars, messages) }
      expect(native).to eq(reference), pattern
    end
  end

  it "matches the reference locale-aware format" do
    native = Rhoella::Native.format("{ NUMBER($n) }", { "n" => "1234.5" }, {}, "fr")
    reference = with_ruby_engine do
      Rhoella.format("{ NUMBER($n) }", { "n" => "1234.5" }, {}, locale: "fr")
    end
    expect(native).to eq(reference)
  end

  it "matches the reference isolation option" do
    pattern = "Hi, { $name }!"
    native = Rhoella::Native.format(pattern, { "name" => "X" }, {}, "en-US", use_isolating: true)
    reference = with_ruby_engine do
      Rhoella.format(pattern, { "name" => "X" }, {}, use_isolating: true)
    end
    expect(native).to eq(reference)
    expect(native).to include("⁨X⁩")
  end

  def with_ruby_engine
    previous = ENV["RHOELLA_ENGINE"]
    ENV["RHOELLA_ENGINE"] = "ruby"
    yield
  ensure
    ENV["RHOELLA_ENGINE"] = previous
  end
end
