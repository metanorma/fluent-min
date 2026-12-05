# frozen_string_literal: true

# The Rust extension targets the CRuby C API through rb-sys/magnus. On
# engines without a C-extension toolchain (JRuby, TruffleRuby) or when a
# pure-Ruby install is requested, emit a no-op Makefile so the gem
# installs cleanly; Rhoella::Native falls back to the reference engine at
# runtime (the parsanol-ruby pattern).
if ENV["RHOELLA_PURE_RUBY"] == "1" || ENV["RHOELLA_NATIVE"] == "0" || RUBY_ENGINE != "ruby"
  File.write("Makefile", <<~MAKEFILE)
    all:
    install:
    clean:
  MAKEFILE
  warn "rhoella: skipping the Rust extension on #{RUBY_ENGINE} (the reference engine will be used)"
  exit 0
end

require "mkmf"
require "rb_sys/mkmf"

create_rust_makefile("rhoella/rhoella_native") do |rust|
  rust.profile = ENV.fetch("RB_SYS_CARGO_PROFILE", :dev).to_sym
end
