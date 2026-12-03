# frozen_string_literal: true

require "rhoella"

# The number profile interpreter (docs/number-profiles/SPEC.md): the
# audited corpus vectors and the SPEC §6 property sweep, run against
# the engine surface. Goldens are the authorities' own published
# examples; the sweep asserts the profile-driven properties (flip
# strictness, tie rules, hanging shapes, determinism, radix bounds).
RSpec.describe Rhoella::Profiles do
  before :all do
    described_class.data_path = File.expand_path("../vendor/profiles", __dir__)
    # the Rust core via magnus (rhoella#31): the native path renders the
    # SAME corpus through the same engine the ts/py/rs suites run.
    require "rbconfig"
    ext = File.expand_path("../lib/rhoella_native/rhoella_native_ext.bundle", __dir__)
    if File.exist?(ext)
      $LOAD_PATH.unshift(File.dirname(ext))
      described_class.native!
    end
  end

  def render(value, **opts)
    Rhoella.render_number(value, **opts)
  end

  # -- the audited corpus vectors ----------------------------------------

  it "renders the ISO/IEC flavor (comma in every language, hanging digit isolated)" do
    expect(render("60007.12345", profile: "iso-80000-1")).to eq("60 007,123 45")
    expect(render("2345.6789", profile: "iso-80000-1")).to eq("2 345,678 9")
    expect(render("-0.234", profile: "iso-80000-1")).to eq("-0,234")
  end

  it "renders the BIPM flavor (fold, language-keyed decimal)" do
    expect(render("1999.1999", profile: "si-brochure")).to eq("1999.1999")
    expect(render("1234567.7654321", profile: "si-brochure")).to eq("1234 567.765 4321")
    expect(render("60007.12345", profile: "si-brochure", lang: "en")).to eq("60 007.123 45")
    expect(render("60007.12345", profile: "si-brochure", lang: "fr")).to eq("60 007,123 45")
  end

  it "renders the ITU flavor (apostrophe groups; decimal passes through)" do
    expect(render("1234567890", profile: "itu")).to eq("1'234'567'890")
  end

  it "serves the metanorma option trio (flavor-less)" do
    expect(render("32232.232", profile: "plain", format: "lab/sig6")).to eq("32232.2")
    expect(render("32232.232", profile: "plain", format: "lab/frac6")).to eq("32232.232000")
    expect(render("32232.2", profile: "plain", format: "lab/tot8")).to eq("32232.200")
  end

  it "rounds ties away by default and to even when pinned" do
    expect(render("1.005", profile: "plain", format: "lab/frac2")).to eq("1.01")
    expect(render("2.5", profile: "plain", format: "lab/frac0-away")).to eq("3")
    expect(render("2.5", profile: "plain", format: "lab/frac0-even")).to eq("2")
  end

  it "renders the ISO 2533 e-notation family through extends" do
    expect(render("32232.232", profile: "iso-2533", format: "iso-5")).to eq("3,2232 +4")
    expect(render("32232.232", profile: "iso-2533", format: "iso-6")).to eq("3,22322 +4")
    expect(render("32232.232", profile: "iso-2533", format: "lab/iso-5-tight")).to eq("3,2232E+4")
  end

  it "selects flip on the original value, strictly" do
    expect(render("32232.232", profile: "iso-80000-1", format: "lab/flipE")).to eq("32 232,232")
    expect(render("3223223.2", profile: "iso-80000-1", format: "lab/flipE")).to eq("3,2232232E6")
    expect(render("1000000", profile: "iso-80000-1", format: "lab/flipE")).to eq("1 000 000")
  end

  it "pins the plurimath notation shapes (SPEC §8)" do
    expect(render("32232.232", profile: "plain", format: "lab/sci")).to eq("3.2232232 × 10^4")
    expect(render("32232.232", profile: "plain", format: "lab/eng")).to eq("32.232232 × 10^3")
    expect(render("0.00032", profile: "plain", format: "lab/eng")).to eq("320 × 10^-6")
    expect(render("5", profile: "plain", format: "lab/sciPlus")).to eq("5 × 10^0")
    expect(render("0", profile: "plain", format: "lab/eDef")).to eq("0E0")
  end

  it "renormalizes mantissa carry under exponent notation only" do
    expect(render("999999", profile: "plain", format: "lab/carryE")).to eq("1.0000E6")
    expect(render("999999", profile: "plain", format: "lab/tot5")).to eq("1000000")
  end

  it "renders radix with prefixes, case and base-agnostic grouping" do
    expect(render("255", profile: "plain", format: "lab/hex")).to eq("0xff")
    expect(render("255", profile: "plain", format: "lab/hexU")).to eq("0xFF")
    expect(render("255", profile: "plain", format: "lab/hexN")).to eq("ff")
    expect(render("1.5", profile: "plain", format: "lab/hex")).to eq("0x1.8")
    expect(render("65535", profile: "iso-80000-1", format: "lab/hex")).to eq("0xf fff")
    expect(render("255", profile: "plain", format: "lab/hexH")).to eq("ffh")
  end

  # -- loud failures (SPEC §5) --------------------------------------------

  it "fails loudly on unknown profiles, formats and languages" do
    expect { render("1", profile: "xx") }.to raise_error(Rhoella::ProfileError, /unknown profile/)
    expect { render("1", format: "lab/xx") }.to raise_error(Rhoella::ProfileError, /unknown format/)
    expect { render("1", lang: "xx") }.to raise_error(Rhoella::ProfileError, /language/)
  end

  # -- the property sweep (SPEC §6) ----------------------------------------

  it "holds the sweep properties" do
    aggregate_failures do
      # flip strictness: at the bound the primary stays; one step above fires
      expect(render("1000000", profile: "iso-80000-1", format: "lab/flipE")).not_to include("E")
      expect(render("1000001", format: "lab/flipE")).to include("E")

      # hanging shapes: isolate keeps the remainder group; fold has no singleton
      %w[123456 1234567 12345678].each do |digits|
        iso_str = render(digits, profile: "plain", format: "lab/grpIso")
        fold_str = render(digits, profile: "plain", format: "lab/grpFold")
        iso = iso_str.split(",").first.split(" ")
        fold = fold_str.split(",").first.split(" ")
        expect(iso.first.length).to eq(digits.length % 3).or eq(3)
        expect(fold.group_by(&:length).keys).not_to include(1)
        expect(fold_str.delete(" ")).to eq(digits)
      end

      # determinism
      ["0", "-0", "0.5", "-0.5", "+0.5", "1000", "-1000", "+1000"].each do |v|
        expect(render(v, profile: "iso-80000-1")).to eq(render(v, profile: "iso-80000-1"))
      end

      # radix boundaries
      { "255" => "0xff", "256" => "0x100", "15" => "0xf", "16" => "0x10" }.each do |v, want|
        expect(render(v, format: "lab/hex")).to eq(want)
      end
    end
  end
end

describe "the inline format delta (plurimath#652 — the runtime-caller seam)" do
  it "does exactly what the equivalent named format does" do
    expect(Rhoella.render_number("60007.12345", profile: "iso-80000-1", delta: { "grouping" => nil }))
      .to eq("60007,12345")
    expect(Rhoella.render_number("60007.12345", profile: "plain",
                  delta: { "decimal" => ",",
                           "grouping" => { "integer" => { "separator" => " ", "size" => 3 } } }))
      .to eq("60 007,12345")
    expect(Rhoella.render_number("9.80616", profile: "plain",
                  delta: { "precision" => { "policy" => "fractional", "count" => 2 } }))
      .to eq("9.81")
  end

  it "leaves the plain render untouched when no delta is given" do
    expect(Rhoella.render_number("60007.12345", profile: "iso-80000-1")).to eq("60 007,123 45")
  end

  it "raises ProfileError for a non-mapping delta" do
    expect { Rhoella.render_number("1", profile: "plain", delta: "not a mapping") }
      .to raise_error(Rhoella::ProfileError)
  end
end

# rhoella#36: number rendering lives in plurimath; the engine keeps the
# CLDR number config (Rhoella.number_format). Every entry point of the
# profile renderer warns — never a silent retirement.
RSpec.describe "the number-profile renderer deprecation (rhoella#36)" do
  before :all do
    Rhoella::Profiles.data_path = File.expand_path("../vendor/profiles", __dir__)
  end

  it "warns on render_number, naming the replacement" do
    expect { Rhoella.render_number("1", profile: "plain") }
      .to output(/Rhoella\.render_number .*deprecated.*Rhoella\.number_format/m).to_stderr
  end

  it "warns exactly once per call (render does not re-warn through resolve)" do
    expect { Rhoella.render_number("1", profile: "plain") }
      .to output(/\Arhoella: Rhoella\.render_number[^\n]*\n\z/).to_stderr
  end

  it "warns on Profiles.resolve and Profiles.data_path=" do
    expect { Rhoella::Profiles.resolve(profile: "plain") }
      .to output(/Profiles\.resolve is deprecated/).to_stderr
    expect { Rhoella::Profiles.data_path = File.expand_path("../vendor/profiles", __dir__) }
      .to output(/Profiles\.data_path= is deprecated/).to_stderr
  end
end
