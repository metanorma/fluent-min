# frozen_string_literal: true

require "rb_sys/extensiontask"

# The native:x86_64-linux / native:arm64-darwin / ... tasks the cross-gem
# build calls. rb-sys drives the Rust build through extconf.rb; the
# extension installs to lib/rhoella/rhoella_native (the require path
# Rhoella::Native tries first).
RbSys::ExtensionTask.new("rhoella_native", Gem::Specification.load("rhoella.gemspec")) do |ext|
  ext.lib_dir = "lib/rhoella"
end
