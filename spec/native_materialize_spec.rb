# frozen_string_literal: true

require "fileutils"
require "spec_helper"
require "tmpdir"

# TEMPORARY (tamatebako/tebako#1192): the windows payload runtime serves
# the image's VFS to Ruby only, so the Rust core cannot read a data
# package inside the payload. The binding copies the package out with
# Ruby IO and points the core at the host copy. Reverted with the
# runtime fix.
RSpec.describe "Rhoella::Native package materialization", if: Rhoella::Native.available? do
  let(:fixture) { File.expand_path("../vendor/cldr", __dir__) }

  it "copies a sealed package to a host dir, once per source" do
    copy = Rhoella::Native.materialize_package(fixture)
    expect(copy).not_to be_nil
    expect(File.expand_path(copy)).not_to eq(fixture)
    expect(File.file?(File.join(copy, "manifest.json"))).to be(true)
    expect(FileUtils.compare_file(File.join(fixture, "manifest.json"),
                                  File.join(copy, "manifest.json"))).to be(true)
    expect(Rhoella::Native.materialize_package(fixture)).to eq(copy)
  end

  it "refuses a source without a seal" do
    Dir.mktmpdir("rhoella-unsealed") do |dir|
      expect(Rhoella::Native.materialize_package(dir)).to be_nil
    end
  end

  it "retries on the host copy when the windows runtime hides the package from the core" do
    allow(Gem).to receive(:win_platform?).and_return(true)
    failed = false
    allow(RhoellaNative::Cldr).to receive(:calendar_symbols).and_wrap_original do |original, *args|
      unless failed
        failed = true
        raise RuntimeError, %(CldrError: cannot read manifest.json from "#{fixture}/manifest.json")
      end
      original.call(*args)
    end
    expect(Rhoella.calendar_symbols("en").dig("months", "format", "wide", "1")).to eq("January")
  end

  it "leaves the failure alone outside the windows shape" do
    allow(RhoellaNative::Cldr).to receive(:calendar_symbols)
      .and_raise(RuntimeError, %(CldrError: cannot read manifest.json from "nonexistent"))
    expect { Rhoella.calendar_symbols("en") }
      .to raise_error(Rhoella::CldrError, /no CLDR data package found/)
  end
end
