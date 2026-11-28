# frozen_string_literal: true

# Reference conformance runner: parses every upstream fixture and
# asserts the classification matches testsuite/manifest.json. The
# manifest is the contract; a runtime whose behavior drifts from it
# fails here.
#
# Usage: ruby tools/run_conformance.rb

require_relative "../reference/ruby/rhoella"
require "json"

manifest = JSON.parse(File.read("testsuite/manifest.json"))
failures = []

manifest.each do |name, entry|
  path = "testsuite/upstream/fixtures/#{name}"
  begin
    Rhoella::Parser.parse(File.read(path))
    ours = "accept"
  rescue Rhoella::Error
    ours = "reject"
  end
  next if ours == entry["rhoella"]

  failures << "#{name}: manifest says #{entry["rhoella"]}, got #{ours}"
end

abort failures.join("\n") unless failures.empty?
warn "upstream conformance: #{manifest.size} fixtures match the manifest"
