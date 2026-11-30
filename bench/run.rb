#!/usr/bin/env ruby
# frozen_string_literal: true

# Benchmark: rhoella (Ruby reference) — parse + format over the shared
# workload. Usage: ruby bench/run.rb <fixtures-dir> <catalog-file> [parse-iters] [format-iters]
$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"
require "json"

fixtures = Dir[File.join(ARGV[0], "*.ftl")].sort
resource = fixtures.map { |f| File.read(f) }.join("\n")
catalog = File.read(ARGV[1])
parse_iters = (ARGV[2] || 100).to_i
format_iters = (ARGV[3] || 2_000).to_i

def vars
  { "name" => "Ronald", "date" => "Tuesday", "n" => "3", "p" => "2",
    "letter" => "A", "caption" => "Architecture overview",
    "action" => "compile the corpus" }
end

ids = catalog.scan(/^([a-z][a-z0-9-]*) = /).flatten

t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
parse_iters.times do
  # Isolation off everywhere on the bench (see README) — rhoella
  # gains the same switch as fluent.
  bundle = Rhoella::Bundle.new(use_isolating: false)
  bundle.add_resource(resource)
end
t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)

bundle = Rhoella::Bundle.new
bundle.add_resource(catalog)
sink = 0
t2 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
format_iters.times do
  ids.each do |id|
    sink += bundle.format(id, vars).to_s.length
  end
end
t3 = Process.clock_gettime(Process::CLOCK_MONOTONIC)

kb = resource.bytesize / 1024.0
puts JSON.generate({
  "engine" => "rhoella-ruby",
  "parse_us" => ((t1 - t0) / parse_iters * 1_000_000).round(1),
  "resource_kb" => kb.round(1),
  "parse_mb_s" => (kb / 1024.0 / ((t1 - t0) / parse_iters)).round(1),
  "format_us_per_op" => ((t3 - t2) / (format_iters * ids.size) * 1_000_000).round(2),
  "sink" => sink,
})
