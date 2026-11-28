# frozen_string_literal: true

# Triages the upstream Fluent parser fixtures against the Ruby
# reference and emits testsuite/manifest.json.
#
# Upstream expectations come from the official AST dumps: each fixture
# mixes valid entries and Junk entries (the official parsers isolate
# malformed constructs as Junk and keep parsing). Per fixture we
# record the upstream entry counts and our whole-file behavior:
#
#   conformant   upstream fully valid and we accept, or fully invalid
#                and we reject
#   gap          upstream fully valid and we reject — a parser gap to
#                close (tracked workstream)
#   partial-gap  upstream mixed and we reject the whole file — needs
#                junk recovery
#   lenient      upstream carries junk and we accept the whole file —
#                we are more permissive than the reference parser
#
# Usage: ruby tools/gen_manifest.rb   (rewrites testsuite/manifest.json)

require "json"
require_relative "../reference/ruby/fluent_min"

fixtures = Dir["testsuite/upstream/fixtures/*.ftl"].sort

manifest = {}
fixtures.each do |ftl|
  name = File.basename(ftl)
  json_path = ftl.sub(/\.ftl\z/, ".json")
  dump = File.exist?(json_path) ? JSON.parse(File.read(json_path)) : nil
  body = dump.is_a?(Hash) ? Array(dump["body"]) : []
  valid_entries = body.count { |e| e["type"] != "Junk" }
  junk_entries = body.count { |e| e["type"] == "Junk" }

  begin
    FluentMin::Parser.parse(File.read(ftl))
    ours = "accept"
  rescue FluentMin::Error
    ours = "reject"
  end

  upstream =
    if junk_entries.zero? then "valid"
    elsif valid_entries.zero? then "invalid"
    else "mixed"
    end

  status =
    case [upstream, ours]
    when ["valid", "accept"], ["invalid", "reject"] then "conformant"
    when ["valid", "reject"] then "gap"
    when ["mixed", "reject"] then "partial-gap"
    else "lenient"
    end

  manifest[name] = {
    "upstream_entries" => { "valid" => valid_entries, "junk" => junk_entries },
    "upstream" => upstream,
    "fluent_min" => ours,
    "status" => status,
  }
end

File.write("testsuite/manifest.json", JSON.pretty_generate(manifest))
tally = Hash.new(0)
manifest.each_value { |e| tally[e["status"]] += 1 }
warn tally.inspect
warn "gaps:    #{manifest.select { |_, e| e['status'] == 'gap' }.keys.inspect}"
warn "partial: #{manifest.select { |_, e| e['status'] == 'partial-gap' }.keys.inspect}"
