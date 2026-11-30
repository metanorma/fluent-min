# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "rhoella"

# The committed vendor/cldr/ tree is the DEV/TEST fixture (the sealed
# bytes, drift-proof). The installed gem ships CODE only — specs point
# the loader at the fixture explicitly, exactly as the shipped loader
# requires its consumers to.
Rhoella::Cldr.data_path = File.expand_path("../vendor/cldr", __dir__)
