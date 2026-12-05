# frozen_string_literal: true

# Installs the built gem and proves the Rust engine is the runtime:
# the extension loads, the engine selector reports rust, and one call
# per bound surface (CLDR, collation, display names, Fluent) returns the
# expected value. Data comes from RHOELLA_CLDR_DATA (the smoke jobs clone
# the pinned rhoella-cldr release) or from an installed rhoella-cldr gem —
# the smoke runs both.
require "rhoella"

abort "native extension missing" unless Rhoella::Native.available?
abort "engine is #{Rhoella::Native.engine}, expected rust" unless Rhoella::Native.active?

checks = {
  "spellout" => Rhoella.spellout(42, locale: "en") == "forty-two",
  "display_name" => Rhoella.display_name("de", locale: "fr") == "allemand",
  "list" => Rhoella.list(%w[a b c]) == "a, b, and c",
  "collation" => Rhoella::Collation.compare("ä", "z", locale: "sv") == 1,
  "format" => Rhoella.format("Hello, { $name }!", "name" => "rhoella") == "Hello, rhoella!"
}

failed = checks.reject { |_name, ok| ok }
abort "failed: #{failed.keys.join(', ')}" unless failed.empty?

puts "installed gem OK (#{Rhoella::Native.engine}, #{Rhoella::Native.release})"
