# frozen_string_literal: true

# The Rust-core binding (rhoella#31/#32, the owner ruling 2026-12-05:
# rhoella-rs is the engine, the Ruby leg is a runtime over it, built
# with magnus). The extension is optional at runtime: when it is not
# installed the Ruby reference remains the engine, so the gem's public
# API never breaks. RHOELLA_ENGINE=ruby forces the reference (the
# conformance-vector generator is the arbiter and does exactly that).

require "fileutils"
require "json"
require "tmpdir"

module Rhoella
  module Native
    AVAILABLE = begin
      # The installed platform gem carries a versioned extension
      # (lib/rhoella/<major.minor>/rhoella_native); the source gem and
      # the dev build put it at lib/rhoella/rhoella_native. Then the dev
      # bundle in lib/rhoella_native.
      ruby_version = RUBY_VERSION.split(".").take(2).join(".")
      begin
        require "rhoella/#{ruby_version}/rhoella_native"
        true
      rescue LoadError
        require "rhoella/rhoella_native"
        true
      end
    rescue LoadError
      begin
        require_relative "../../../lib/rhoella_native/rhoella_native"
        true
      rescue LoadError
        begin
          require "rhoella_native/rhoella_native"
          true
        rescue LoadError
          false
        end
      end
    end

    ERRORS = {
      "ParseError" => Rhoella::ParseError,
      "ResolutionError" => Rhoella::ResolutionError,
      "FunctionError" => Rhoella::FunctionError,
      "CldrError" => Rhoella::CldrError,
      "UnsupportedRuleError" => Rhoella::Error,
      "ProfileError" => Rhoella::Error
    }.freeze
    class << self
      def available?
        AVAILABLE
      end

      # The engine in effect: "rust" when the binding is installed and
      # not explicitly disabled, "ruby" otherwise.
      def active?
        AVAILABLE && ENV.fetch("RHOELLA_ENGINE", "rust") != "ruby"
      end

      def engine
        active? ? "rust" : "ruby"
      end

      # The explicit seam (Cldr.data_path= / Collation.data_path=): point
      # the core at a package directory; nil detaches it.
      def set_data_dir(path)
        @core_data_dir = path && File.expand_path(path)
        RhoellaNative::Cldr.set_data_dir(path&.to_s) if AVAILABLE
      end

      # TEMPORARY — revert when the payload runtime serves native file
      # APIs (tamatebako/tebako#1192). On windows payloads the runtime
      # interposes file access for Ruby only: the Rust core opens files
      # with OS APIs that reach the host filesystem, where a package
      # inside the payload image does not exist, while Ruby reads the
      # same path through the VFS. This copies the sealed package the
      # Ruby reference resolved into a host temp dir so the core can read
      # it, once per source directory per process. Ruby's IO serves the
      # image's bytes, so the copy is the same sealed artifacts. nil when
      # the source carries no seal (or cannot be read).
      def materialize_package(source_dir)
        return nil unless source_dir

        expanded = File.expand_path(source_dir)
        @materialized ||= {}
        return @materialized[expanded] if @materialized.key?(expanded)
        return nil unless File.file?(File.join(expanded, "manifest.json"))

        copy = Dir.mktmpdir("rhoella-cldr-")
        FileUtils.copy_entry(expanded, copy)
        at_exit do
          begin
            FileUtils.remove_entry(copy)
          rescue StandardError
            nil
          end
        end
        @materialized[expanded] = copy
      rescue SystemCallError
        nil
      end

      def release
        invoke(cldr, :release)
      end

      def locales
        parse(invoke(cldr, :locales))
      end

      def verify
        invoke(cldr, :verify)
      end

      def plural_rules(locale, type = :cardinal)
        parse(invoke(cldr, :plural_rules, locale.to_s, type.to_s))
      end

      def plural_category(number, locale = "en-US", type = :cardinal)
        invoke(cldr, :plural_category, number.to_s, locale.to_s, type.to_s)
      end

      def calendar_symbols(locale)
        parse(invoke(cldr, :calendar_symbols, locale.to_s))
      end

      def list_patterns
        parse(invoke(cldr, :list_patterns))
      end

      def list(items, locale = "en-US", conj: "and", style: "standard")
        invoke(cldr, :list, JSON.generate(items), locale.to_s, conj.to_s, style.to_s)
      end

      def number_symbols(locale)
        parse(invoke(cldr, :number_symbols, locale.to_s))
      end

      def number_format(locale)
        parse(invoke(cldr, :number_format, locale.to_s))
      end

      def rbnf(locale)
        parse(invoke(cldr, :rbnf, locale.to_s))
      end

      def display_name(code, locale = "en-US", kind: :language)
        invoke(cldr, :display_name, code.to_s, locale.to_s, kind.to_s)
      end

      def spellout(number, locale = "en-US", ruleset = "spellout-cardinal")
        raise Rhoella::Rbnf::UnsupportedRuleError, "not an integer: #{number.inspect}" unless number.is_a?(Integer)

        invoke(cldr, :spellout, number, locale.to_s, ruleset.to_s)
      end

      def ordinal(number, locale = "en-US", ruleset = "spellout-ordinal")
        raise Rhoella::Rbnf::UnsupportedRuleError, "not an integer: #{number.inspect}" unless number.is_a?(Integer)

        invoke(cldr, :ordinal, number, locale.to_s, ruleset.to_s)
      end

      def collation_sort_key(input, locale: nil)
        invoke(collation, :sort_key, input.to_s, locale&.to_s)
      end

      def collation_compare(a, b, locale: nil)
        invoke(collation, :compare, a.to_s, b.to_s, locale&.to_s)
      end

      def format(pattern, vars, messages, locale = "en-US", use_isolating: false)
        invoke(fluent, :format_with_options, pattern.to_s,
               JSON.generate(vars.transform_values(&:to_s)), JSON.generate(messages),
               locale.to_s, use_isolating)
      end

      private

      def cldr
        seed(Rhoella::Cldr)
        RhoellaNative::Cldr
      end

      def collation
        seed(Rhoella::Collation)
        RhoellaNative::Collation
      end

      # The core reads ONE package directory — the one set explicitly
      # above, else RHOELLA_CLDR_DATA — and knows nothing of an installed
      # gem. The modules' data_path= covers the explicit arm only, so
      # before a bound call hand the core the package the Ruby reference
      # resolves for that surface (explicit path → installed rhoella-cldr
      # gem → ENV). Pointed only when a directory resolves and it moved:
      # the core's set_data_dir drops every cache, and an unresolved
      # surface leaves the core to its own ENV arm (or its own error).
      # A materialized copy (windows payload workaround, above) stands in
      # for its source.
      def seed(mod)
        dir = mod.resolved_package_dir
        dir = @materialized[dir] if dir && @materialized&.key?(dir)
        set_data_dir(dir) if dir && dir != @core_data_dir
      end

      def fluent
        RhoellaNative::Fluent
      end

      def parse(json)
        deep_freeze(json && JSON.parse(json))
      end

      # The sealed package is immutable; the binding returns freshly
      # parsed JSON, so freeze it to the reference's contract.
      def deep_freeze(value)
        case value
        when Hash then value.each_value { |item| deep_freeze(item) }
        when Array then value.each { |item| deep_freeze(item) }
        end
        value.freeze
      end

      # The binding raises a Ruby RuntimeError carrying the core's error
      # kind; re-raise it as the engine's public error class with the
      # reference's messages for the data-source failures. One temporary
      # recovery: on the windows payload runtime, a core read of a
      # package the Ruby reference CAN read is materialized to a host
      # copy and the call retried once (tamatebako/tebako#1192).
      def invoke(mod, name, *args)
        retried = false
        begin
          mod.public_send(name, *args)
        rescue RuntimeError => e
          kind = e.message[/\A([A-Za-z]+Error):/, 1]
          message = e.message.sub(/\A(?:[A-Za-z]+Error: )+/, "")
          if !retried && materialize_for?(mod, message) &&
             (copy = materialize_package(package_for(mod).resolved_package_dir))
            retried = true
            set_data_dir(copy)
            retry
          end
          raise(error_class(kind, mod, message), translate(message))
        end
      end

      # The Ruby module owning the package behind this bound surface.
      def package_for(mod)
        mod.equal?(RhoellaNative::Collation) ? Rhoella::Collation : Rhoella::Cldr
      end

      # Only the windows payload shape materializes: the core could not
      # read a package the Ruby reference resolved (tamatebako/tebako#1192).
      def materialize_for?(mod, message)
        Gem.win_platform? &&
          (message.include?("cannot read manifest.json") ||
           message.include?("no CLDR data available")) &&
          !package_for(mod).resolved_package_dir.nil?
      end

      def error_class(kind, mod, message)
        return Rhoella::Collation::Error if mod.equal?(RhoellaNative::Collation) ||
                                             message.include?("checksum mismatch for \"collation/")
        return Rhoella::Rbnf::UnsupportedRuleError if kind == "UnsupportedRuleError"

        ERRORS.fetch(kind, Rhoella::Error)
      end

      # The core names the manifest read; the reference names the
      # package state. Keep the public hints.
      def translate(message)
        if (match = message.match(/cannot read manifest\.json from "([^"]+)"/))
          path = match[1]
          return File.exist?(path) ? "the CLDR data path #{path.inspect} carries no " \
                                      "manifest.json — not a sealed package" \
                                    : Rhoella::Cldr::MISSING_PACKAGE_MESSAGE
        end
        return Rhoella::Cldr::MISSING_PACKAGE_MESSAGE if message.include?("no CLDR data available")

        message
      end
    end
  end
end
