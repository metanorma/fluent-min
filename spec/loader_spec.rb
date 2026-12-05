# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "tmpdir"
require "rhoella"

# The loader seam (the owner's architecture decision, rhoella#24): the
# gem ships CODE only; the CLDR data is the OPTIONAL rhoella-cldr
# companion. The resolution order — explicit path, installed
# rhoella-cldr gem, ENV["RHOELLA_CLDR_DATA"] — and the data-absent
# state: the locale functions raise the named CldrError with the
# install hint, while core Fluent resolution keeps working untouched.
RSpec.describe "the Rhoella::Cldr loader seam" do
  FIXTURE = File.expand_path("../vendor/cldr", __dir__)
  ABSENT = File.join(Dir.mktmpdir("rhoella-absent"), "no-such-package")

  before do
    # Each example starts from the resolution it is testing: no explicit
    # path, no ENV — the gem step resolves to nil in the bundle (the
    # data gem is not a declared dependency of the test bundle; the
    # installed-gem arm runs in a fresh process, below).
    Rhoella::Cldr.data_path = nil
    ENV.delete("RHOELLA_CLDR_DATA")
  end

  after do
    ENV.delete("RHOELLA_CLDR_DATA")
    Rhoella::Cldr.data_path = FIXTURE
  end

  it "serves the locale functions through an explicit data_path" do
    Rhoella::Cldr.data_path = FIXTURE
    expect(Rhoella.spellout(42, locale: "en")).to eq("forty-two")
    expect(Rhoella::Cldr.release).to eq("49.0.0")
  end

  it "serves the locale functions through RHOELLA_CLDR_DATA" do
    ENV["RHOELLA_CLDR_DATA"] = FIXTURE
    expect(Rhoella.spellout(42, locale: "ja")).to eq("四十二")
    expect(Rhoella.ordinal(1, locale: "en")).to eq("first")
    expect(Rhoella.list(%w[a b c])).to eq("a, b, and c")
    expect(Rhoella.plural_category(1, "en")).to eq("one")
    expect(Rhoella.calendar_symbols("en").dig("months", "format", "wide", "1")).to eq("January")
  end

  it "serves the locale functions through the installed rhoella-cldr gem" do
    # The arm a host gets by default, and the one this bundle cannot
    # exercise in-process: a fresh ruby — no explicit path, no ENV, no
    # bundler setup — over a GEM_HOME where rhoella-cldr is installed.
    # The fresh process must select the same engine as this one, so the
    # example covers the Rust core wherever the extension is built.
    Dir.mktmpdir("rhoella-gemhome") do |home|
      FileUtils.mkdir_p(File.join(home, "gems", "rhoella-cldr-0.2.4"))
      FileUtils.cp_r(FIXTURE, File.join(home, "gems", "rhoella-cldr-0.2.4", "data"))

      script = <<~RUBY
        require "rhoella"
        engine = Rhoella::Native.engine
        abort("engine is \#{engine}, expected \#{ARGV[0]}") unless engine == ARGV[0]
        puts Rhoella.spellout(42, locale: "en")
        puts Rhoella.list(%w[a b c])
        puts Rhoella.calendar_symbols("ja").dig("months", "format", "wide", "1")
        puts Rhoella::Collation.compare("ä", "z", locale: "sv")
        puts Rhoella::Cldr.gem_data_path.end_with?("rhoella-cldr-0.2.4/data")
      RUBY
      env = {
        # A plain installed-gem process: GEM_HOME/GEM_PATH carry only the
        # fake install (a host gem dir left visible would supply its own
        # rhoella or rhoella-cldr), and every Bundler hook the spec runner
        # hands down is dropped — RUBYOPT=-rbundler/setup on bundler 2/3,
        # and on bundler 4 BUNDLER_SETUP, which RubyGems auto-requires at
        # startup. Left in place, either one re-points GEM_HOME/GEM_PATH at
        # the bundle, where the data gem is not. No explicit path, no ENV
        # data source.
        "GEM_HOME" => home, "GEM_PATH" => home,
        "RUBYOPT" => nil,
        "RUBYLIB" => nil,
        "RHOELLA_CLDR_DATA" => nil, "RHOELLA_COLLATION_DATA" => nil
      }
      ENV.each_key { |key| env[key] = nil if key.start_with?("BUNDLE", "BUNDLER") }
      lib_dir = File.expand_path("../reference/ruby", __dir__)
      out = IO.popen([env, RbConfig.ruby, "-I", lib_dir, "-e", script, Rhoella::Native.engine], &:read)
      expect($?.exitstatus).to eq(0)
      expect(out.lines.map(&:strip)).to eq(["forty-two", "a, b, and c", "1月", "1", "true"])
    end
  end

  it "prefers the explicit data_path over ENV" do
    ENV["RHOELLA_CLDR_DATA"] = ABSENT
    Rhoella::Cldr.data_path = FIXTURE
    expect(Rhoella.spellout(1, locale: "en")).to eq("one")
  end

  it "raises the named install hint when no data source resolves" do
    Rhoella::Cldr.data_path = ABSENT
    expect { Rhoella.spellout(42, locale: "en") }.to raise_error(
      Rhoella::CldrError,
      /no CLDR data package found — install the rhoella-cldr gem \(or set RHOELLA_CLDR_DATA, or pass Rhoella::Cldr\.data_path = \.\.\.\)/
    )
  end

  it "raises the install hint for the module-level locale surface, per call" do
    Rhoella::Cldr.data_path = ABSENT
    aggregate_failures do
      expect { Rhoella.ordinal(1) }.to raise_error(Rhoella::CldrError, /rhoella-cldr/)
      expect { Rhoella.list(["a"]) }.to raise_error(Rhoella::CldrError, /rhoella-cldr/)
      expect { Rhoella.plural_category(1, "en") }.to raise_error(Rhoella::CldrError, /rhoella-cldr/)
      expect { Rhoella.calendar_symbols("en") }.to raise_error(Rhoella::CldrError, /rhoella-cldr/)
    end
  end

  it "keeps package-free Fluent resolution working with the data absent" do
    Rhoella::Cldr.data_path = ABSENT
    bundle = Rhoella::Bundle.new.add_resource(<<~FTL)
      greeting = Hello, { $name }!
      pick = { $tier -> [gold] gold *[other] standard }
    FTL
    expect(bundle.format("greeting", "name" => "rhoella")).to eq("Hello, rhoella!")
    expect(bundle.format("pick", "tier" => "silver")).to eq("standard")
    expect(Rhoella.format("{ NUMBER($n) }", { "n" => "1234.5" })).to eq("1,234.5")
  end

  it "raises the named error for the numeric plural SELECT arm with the data absent" do
    Rhoella::Cldr.data_path = ABSENT
    bundle = Rhoella::Bundle.new.add_resource("pick = { $n -> [one] one thing *[other] {$n} things }")
    expect { bundle.format("pick", "n" => 2) }.to raise_error(Rhoella::CldrError, /rhoella-cldr/)
  end

  it "fails loudly on an existing directory that carries no seal" do
    broken = Dir.mktmpdir("rhoella-broken")
    Rhoella::Cldr.data_path = broken
    expect { Rhoella.spellout(1, locale: "en") }.to raise_error(
      Rhoella::CldrError, %r{carries no manifest\.json — not a sealed package}
    )
  end

  it "fails loudly when a sealed artifact is tampered with" do
    Dir.mktmpdir("rhoella-tampered") do |dir|
      FileUtils.cp(File.join(FIXTURE, "manifest.json"), File.join(dir, "manifest.json"))
      File.write(File.join(dir, "number-symbols.json"), "{}\n")
      Rhoella::Cldr.data_path = dir
      expect { Rhoella.number_symbols("en") }.to raise_error(
        Rhoella::CldrError, /checksum mismatch for "number-symbols\.json"/
      )
    end
  end

  it "serves the first locale call in a fresh process under 100 ms with seal intact" do
    require "rbconfig"
    lib_dir = File.expand_path("../reference/ruby", __dir__)
    script = <<~RUBY
      require "rhoella"
      Rhoella::Cldr.data_path = ARGV[0]
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      rec = Rhoella.number_symbols("en")
      elapsed_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
      abort("missing en symbols") unless rec && rec.dig("symbols", "decimal") == "."
      puts format("%.2f", elapsed_ms)
    RUBY
    out = IO.popen([RbConfig.ruby, "-I", lib_dir, "-e", script, FIXTURE], &:read)
    expect($?.exitstatus).to eq(0)
    expect(out.strip.to_f).to be < 100.0
  end
end
