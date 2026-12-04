# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "Rhoella unit surfaces" do
  it "names units in a locale and form" do
    expect(Rhoella.unit_name("length-kilometer", locale: "en")).to eq("kilometers")
    expect(Rhoella.unit_name("length-kilometer", locale: "en", form: :short)).to eq("km")
    expect(Rhoella.unit_name("length-kilometer", locale: "en", form: :narrow)).to eq("km")
    expect(Rhoella.unit_name("length-kilometer", locale: "fr")).to eq("kilomètres")
    expect(Rhoella.unit_name("length-kilometer", locale: "ja")).to eq("キロメートル")
    expect(Rhoella.unit_name("length-kilometer", locale: "zh")).to eq("公里")
    expect(Rhoella.unit_name("length-kilometer", locale: "ru")).to eq("километры")
    expect(Rhoella.unit_name("length-kilometer", locale: "ar")).to eq("كيلومتر")
  end

  it "resolves subtag locales through the ladder and nil for unknown ones" do
    expect(Rhoella.unit_name("length-kilometer", locale: "en-US")).to eq("kilometers")
    expect(Rhoella.unit_name("length-kilometer", locale: "xx-YY")).to be_nil
    expect(Rhoella.unit_pattern("length-kilometer", count: 2, locale: "xx-YY")).to be_nil
    expect(Rhoella.unit_compound_pattern(:per, locale: "xx-YY")).to be_nil
  end

  it "selects the pluralized pattern by the count's CLDR category" do
    expect(Rhoella.unit_pattern("length-kilometer", count: 1, locale: "en"))
      .to eq("{0} kilometer")
    expect(Rhoella.unit_pattern("length-kilometer", count: 2, locale: "en"))
      .to eq("{0} kilometers")
    expect(Rhoella.unit_pattern("length-kilometer", count: 1.5, locale: "en"))
      .to eq("{0} kilometers")
    expect(Rhoella.unit_pattern("length-kilometer", count: 1, locale: "fr"))
      .to eq("{0} kilomètre")
    expect(Rhoella.unit_pattern("length-kilometer", count: 2, locale: "fr"))
      .to eq("{0} kilomètres")
    expect(Rhoella.unit_pattern("length-kilometer", count: 21, locale: "ru"))
      .to eq("{0} километр")
    expect(Rhoella.unit_pattern("length-kilometer", count: 2, locale: "ru"))
      .to eq("{0} километра")
    expect(Rhoella.unit_pattern("length-kilometer", count: 5, locale: "ru"))
      .to eq("{0} километров")
    expect(Rhoella.unit_pattern("mass-kilogram", count: 2, locale: "de"))
      .to eq("{0} Kilogramm")
  end

  it "serves the compound patterns per form" do
    expect(Rhoella.unit_compound_pattern(:per, locale: "en")).to eq("{0} per {1}")
    expect(Rhoella.unit_compound_pattern(:per, locale: "en", form: :short)).to eq("{0}/{1}")
    expect(Rhoella.unit_compound_pattern(:per, locale: "fr")).to eq("{0} par {1}")
    expect(Rhoella.unit_compound_pattern(:per, locale: "ja")).to eq("{0}毎{1}")
    expect(Rhoella.unit_compound_pattern(:times, locale: "en")).to eq("{0}-{1}")
    expect(Rhoella.unit_compound_pattern(:times, locale: "fr", form: :short)).to eq("{0}-{1}")
    expect(Rhoella.unit_compound_pattern(:power2, locale: "en")).to eq("square {0}")
    expect(Rhoella.unit_compound_pattern(:power2, locale: "en", form: :short)).to eq("{0}²")
    expect(Rhoella.unit_compound_pattern(:power2, locale: "ja")).to eq("平方{0}")
    expect(Rhoella.unit_compound_pattern(:power3, locale: "en")).to eq("cubic {0}")
  end

  it "raises loudly for a unit the package does not carry — never an English fallback" do
    expect { Rhoella.unit_name("length-nonesuch", locale: "en") }
      .to raise_error(Rhoella::CldrError, /carries no unit "length-nonesuch"/)
    expect { Rhoella.unit_pattern("length-nonesuch", count: 2, locale: "en") }
      .to raise_error(Rhoella::CldrError, /carries no unit "length-nonesuch"/)
    expect { Rhoella.unit_name("duration-day-person", locale: "en") }
      .to raise_error(Rhoella::CldrError, /carries no unit "duration-day-person"/)
  end

  it "raises loudly when a partially-defined unit lacks the requested surface" do
    # CLDR 49's de draft carries unit patterns but no display name for
    # duration-day-person.
    expect { Rhoella.unit_name("duration-day-person", locale: "de") }
      .to raise_error(Rhoella::CldrError, /no display name/)
    expect(Rhoella.unit_pattern("duration-day-person", count: 2, locale: "de"))
      .to eq("{0} Tage")
    expect { Rhoella.unit_compound_pattern(:perUnit, locale: "en") }
      .to raise_error(Rhoella::CldrError, /no compound unit pattern :perUnit/)
  end

  it "raises the named error for an unknown form" do
    expect { Rhoella.unit_name("length-kilometer", locale: "en", form: :wide) }
      .to raise_error(Rhoella::CldrError, /unknown unit form/)
    expect { Rhoella.unit_pattern("length-kilometer", count: 1, locale: "en", form: :wide) }
      .to raise_error(Rhoella::CldrError, /unknown unit form/)
    expect { Rhoella.unit_compound_pattern(:per, locale: "en", form: :wide) }
      .to raise_error(Rhoella::CldrError, /unknown unit form/)
  end

  it "raises the named install hint when no package resolves" do
    fixture = Rhoella::Cldr.instance_variable_get(:@data_path)
    Rhoella::Cldr.data_path = File.join(Dir.mktmpdir("rhoella-absent"), "none")
    expect { Rhoella.unit_name("length-kilometer", locale: "en") }
      .to raise_error(Rhoella::CldrError, /no CLDR data package found/)
  ensure
    Rhoella::Cldr.data_path = fixture
  end
end
