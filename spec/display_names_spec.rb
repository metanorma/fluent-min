# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Rhoella.display_name" do
  it "names languages, scripts and territories in a locale" do
    expect(Rhoella.display_name("de", locale: "en")).to eq("German")
    expect(Rhoella.display_name("de", locale: "fr")).to eq("allemand")
    expect(Rhoella.display_name("DE", locale: "en", kind: :territory)).to eq("Germany")
    expect(Rhoella.display_name("Latn", locale: "en", kind: :script)).to eq("Latin")
    expect(Rhoella.display_name("Latn", locale: "ja", kind: :script)).to eq("ラテン文字")
    expect(Rhoella.display_name("de", locale: "ja")).to eq("ドイツ語")
  end

  it "accepts the CLDR table names as kinds" do
    expect(Rhoella.display_name("de", locale: "en", kind: "languages")).to eq("German")
    expect(Rhoella.display_name("DE", locale: "en", kind: "territories")).to eq("Germany")
  end

  it "resolves subtag locales through the ladder (zh-Hant, en-US)" do
    expect(Rhoella.display_name("zh-Hant", locale: "fr")).to eq("chinois traditionnel")
    expect(Rhoella.display_name("de", locale: "en-US")).to eq("German")
  end

  it "returns nil for unknown codes and locales — the fallback law" do
    expect(Rhoella.display_name("xx", locale: "en")).to be_nil
    expect(Rhoella.display_name("zzz", locale: "en", kind: :script)).to be_nil
    expect(Rhoella.display_name("de", locale: "xx-YY")).to be_nil
  end

  it "raises the named error for an unknown kind" do
    expect { Rhoella.display_name("de", locale: "en", kind: :planet) }
      .to raise_error(Rhoella::CldrError, /unknown display-name kind/)
  end

  it "raises the named install hint when no package resolves" do
    fixture = Rhoella::Cldr.instance_variable_get(:@data_path)
    Rhoella::Cldr.data_path = File.join(Dir.mktmpdir("rhoella-absent"), "none")
    expect { Rhoella.display_name("de", locale: "en") }
      .to raise_error(Rhoella::CldrError, /no CLDR data package found/)
  ensure
    Rhoella::Cldr.data_path = fixture
  end
end
