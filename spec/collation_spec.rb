# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "spec_helper"

RSpec.describe Rhoella::Collation do
  FIXTURE = File.expand_path("../vendor/cldr", __dir__)

  before do
    described_class.data_path = FIXTURE
  end

  after do
    described_class.data_path = FIXTURE
  end

  it "preserves byte-identical root UCA sort keys" do
    goldens = {
      "a" => "24800101200101020100",
      "Ab" => "2480249a010120012001010801020100",
      "l!" => "25bc0369010120012001010201020101",
      "①" => "227e0101200101060100",
    }
    goldens.each do |str, want|
      expect(described_class.sort_key(str).unpack1("H*")).to eq(want)
    end
  end

  it "orders Swedish å, ä, ö after z" do
    items = %w[ä z å ö a b]
    sorted = items.sort { |x, y| described_class.compare(x, y, locale: "sv") }
    expect(sorted).to eq(%w[a b z å ä ö])
    expect(described_class.sort_key("z", locale: "sv")).to be < described_class.sort_key("ö", locale: "sv")
  end

  it "orders Spanish ñ between n and o" do
    expect(described_class.compare("n", "ñ", locale: "es")).to eq(-1)
    expect(described_class.compare("ñ", "o", locale: "es")).to eq(-1)
    expect(described_class.compare("nz", "ña", locale: "es")).to eq(-1)
  end

  it "distinguishes German standard (ä = a) vs phonebook (ä = ae)" do
    expect(described_class.compare("ä", "ab", locale: "de")).to eq(-1)
    expect(described_class.compare("ad", "ä", locale: "de-u-co-phonebk")).to eq(-1)
    expect(described_class.compare("ä", "af", locale: "de-u-co-phonebk")).to eq(-1)
    expect(described_class.compare("ae", "ä", locale: "de-u-co-phonebk")).to eq(-1)
  end

  it "applies backwards secondary accents for fr-CA" do
    words = %w[côté coté côte cote]
    sorted = words.sort { |x, y| described_class.compare(x, y, locale: "fr-CA") }
    expect(sorted).to eq(%w[cote côte coté côté])
  end

  it "applies caseFirst=upper and æ/ø/å ordering for da" do
    expect(described_class.compare("A", "a", locale: "da")).to eq(-1)
    expect(described_class.compare("Æ", "æ", locale: "da")).to eq(-1)
    expect(described_class.compare("z", "æ", locale: "da")).to eq(-1)
    expect(described_class.compare("æ", "ø", locale: "da")).to eq(-1)
    expect(described_class.compare("ø", "å", locale: "da")).to eq(-1)
  end

  it "reorders Cyrillic before Latin for ru" do
    expect(described_class.compare("а", "a", locale: "ru")).to eq(-1)
    expect(described_class.compare("я", "a", locale: "ru")).to eq(-1)
  end

  it "orders zh by pinyin and zh-Hant by stroke count" do
    # 丁 (ding, 2 strokes) vs 一 (yi, 1 stroke)
    expect(described_class.compare("丁", "一", locale: "zh")).to eq(-1)
    expect(described_class.compare("一", "丁", locale: "zh-Hant")).to eq(-1)
    # subtag ladder: zh-Hant-TW inherits zh-Hant stroke order
    expect(described_class.compare("一", "丁", locale: "zh-Hant-TW")).to eq(-1)
  end

  it "applies Norwegian tailoring via nb -> no inheritance" do
    expect(described_class.compare("z", "å", locale: "nb")).to eq(-1)
  end

  it "falls back silently to root for locales without a tailoring" do
    expect(described_class.sort_key("abc", locale: "xx-YY")).to eq(described_class.sort_key("abc"))
  end

  it "raises Collation::Error loudly when a baked tailoring fails its sha256 seal" do
    Dir.mktmpdir("rhoella-bad-collation") do |dir|
      FileUtils.cp_r("#{FIXTURE}/.", dir)
      File.write(File.join(dir, "collation", "sv.json"), "{}\n")
      described_class.data_path = dir
      expect { described_class.compare("z", "ö", locale: "sv") }.to raise_error(
        Rhoella::Collation::Error, /checksum mismatch for "collation\/sv\.json"/
      )
    end
  end

  it "keeps sort_key strictly consistent with compare across tailored locales" do
    %w[sv es fr-CA da ru ja zh zh-Hant].each do |loc|
      words = %w[a A b z å ä ö ñ cote côte coté côté а я 一 丁 あ ア]
      by_cmp = words.sort { |x, y| described_class.compare(x, y, locale: loc) }
      by_key = words.sort_by { |w| described_class.sort_key(w, locale: loc) }
      expect(by_key).to eq(by_cmp), "sort_key vs compare mismatch for #{loc}"
    end
  end
end
