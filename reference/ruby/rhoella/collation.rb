# frozen_string_literal: true

# The UTS#10 collation comparator over the sealed root table
# (rhoella#27): the UCA CollationTest's normative ordering semantics —
# per-codepoint NFD decomposition; combining clusters (head + nonzero-
# ccc mark run) canonically reordered BEFORE matching; contraction
# matching, longest candidate first, with S2.1.2/D33/D34 discontiguous
# seeking (nonzero-ccc tails only; same-ccc and ccc-0 marks block);
# skipped marks' elements after the contraction's; UCA implicit
# weights. The Ruby module is the reference engine — the PRODUCTION
# comparator lives in rhoella-rs and byte-matches these keys.
#
# Data resolution mirrors Rhoella::Cldr: the explicit path
# (Rhoella::Collation.data_path =), the rhoella-cldr gem's sealed
# package (data/collation/root.json), then RHOELLA_COLLATION_DATA.

require "digest"
require "json"
require "unicode_normalize/normalize"

module Rhoella
  module Collation
    MISSING_DATA_MESSAGE = "no collation data found — install the rhoella-cldr gem " \
      "(or set RHOELLA_COLLATION_DATA, or pass Rhoella::Collation.data_path = ...)".freeze

    class Error < StandardError; end

    # UTS#10 Table 16 implicit weights (two collation elements
    # [.AAAA.0020.0002][.BBBB.0000.0000]) for codepoints the table does
    # not carry.
    # the Table-16 "Core Han" row covers ONLY the CJK_Unified_Ideographs
    # (4E00-9FFF) and CJK_Compatibility_Ideographs (F900-FAFF) blocks;
    # ext-A (3400-4DB5) is "All other Han" (the file's own FA29/3400
    # ordering proves it)
    HAN_CORE_RANGES = [[0x4E00, 0x9FFF], [0xF900, 0xFAFF]].freeze
    HAN_OTHER_RANGES = [[0x3400, 0x4DBF], [0x20000, 0x2FA1F], [0x30000, 0x3134F],
                        [0x31350, 0x323AF]].freeze

    module_function

    # the AAAA/BBBB primary pair per Table 16
    def implicit_primaries(cp)
      if cp.between?(0x17000, 0x187FF) || cp.between?(0x18D00, 0x18D0F)
        [0xFB00, (cp - 0x17000) | 0x8000] # Tangut (+ Supplement)
      elsif cp.between?(0x18800, 0x18AFF)
        [0xFB01, (cp - 0x18800) | 0x8000] # Tangut Components
      elsif cp.between?(0x1B170, 0x1B2FF)
        [0xFB02, (cp - 0x1B170) | 0x8000] # Nushu
      elsif cp.between?(0x18B00, 0x18CFF)
        [0xFB03, (cp - 0x18B00) | 0x8000] # Khitan Small Script
      elsif cp.between?(0x18E00, 0x18F8F)
        [0xFB04, (cp - 0x18E00) | 0x8000] # Jurchen
      elsif HAN_CORE_RANGES.any? { |lo, hi| cp.between?(lo, hi) }
        [0xFB40 + (cp >> 15), (cp & 0x7FFF) | 0x8000] # core Han
      elsif HAN_OTHER_RANGES.any? { |lo, hi| cp.between?(lo, hi) }
        [0xFB80 + (cp >> 15), (cp & 0x7FFF) | 0x8000] # other Han
      else
        [0xFBC0 + (cp >> 15), (cp & 0x7FFF) | 0x8000] # unassigned
      end
    end

    def implicit_weights(cp)
      aaaa, bbbb = implicit_primaries(cp)
      [{ "p" => aaaa, "s" => 0x0020, "t" => 0x0002, "v" => 0 },
       { "p" => bbbb, "s" => 0x0000, "t" => 0x0000, "v" => 0 }]
    end

    # The comparator for a locale (rhoella#38): the locale's baked
    # tailoring resolved through the subtag ladder onto the root table —
    # fallback = root (a locale without a baked tailoring sorts by
    # root), loud only when a baked tailoring is corrupt. The root
    # comparator when `locale` is nil.
    def for_locale(locale = nil)
      comparators[locale&.to_s] ||= Comparator.new(root_data, tailoring: tailoring_for(locale))
    end

    # The UCA sort key bytes for one string under the locale's
    # collation (root when `locale` is nil). Raises
    # Rhoella::Collation::Error when no data source resolves.
    def sort_key(str, locale: nil)
      return Native.collation_sort_key(str, locale: locale) if Native.active?

      for_locale(locale).sort_key(str.each_codepoint.to_a)
    end

    # Byte-level collation of two strings: -1 / 0 / 1 under the
    # locale's collation (root when `locale` is nil).
    def compare(a, b, locale: nil)
      return Native.collation_compare(a, b, locale: locale) if Native.active?

      for_locale(locale).compare(a.each_codepoint.to_a, b.each_codepoint.to_a)
    end

    def data_path=(path)
      @data_path = path
      reset!
      Native.set_data_dir(path) if Native.available?
    end

    def reset!
      @root_path = nil
      @comparators = nil
    end

    def comparator
      for_locale(nil)
    end

    def comparators
      @comparators ||= {}
    end

    def root_data
      JSON.parse(File.binread(root_path))
    end

    # The sealed per-locale tailoring payload (data/collation/
    # <locale>.json), checksum-verified against the package manifest;
    # nil when the locale (through the subtag ladder) has no baked
    # tailoring. Loud when a baked artifact fails its seal.
    def tailoring_for(locale)
      return nil if locale.nil?

      dir = package_dir
      return nil unless dir

      key = resolve(locale, tailoring_locales(dir))
      return nil unless key

      relative = "collation/#{key}.json"
      entry = manifest(dir)["artifacts"][relative]
      unless entry
        raise Error, "tailoring #{relative.inspect} is not in the package manifest"
      end

      raw = File.binread(File.join(dir, relative))
      actual = Digest::SHA256.hexdigest(raw)
      unless actual == entry["sha256"]
        raise Error, "checksum mismatch for #{relative.inspect}: expected #{entry['sha256']}, " \
                     "got #{actual} — the sealed package was modified; re-run tools/bake_collation.rb"
      end
      raw.force_encoding(Encoding::UTF_8)
      JSON.parse(raw)
    end

    def tailoring_locales(dir)
      manifest(dir)["artifacts"].keys
                           .grep(%r{\Acollation/(.+)\.json\z}) { Regexp.last_match(1) }
                           .reject { |key| key == "root" }
    end

    def manifest(dir)
      (@manifests ||= {})[dir] ||= JSON.parse(File.read(File.join(dir, "manifest.json")))
    end

    # Locale resolution: exact key first, then subtags stripped from the
    # right ("zh-Hant-TW" → "zh-Hant" → "zh") — the Cldr fallback law.
    def resolve(locale, available)
      parts = locale.to_s.tr("_", "-").split("-")
      until parts.empty?
        candidate = parts.join("-")
        return candidate if available.include?(candidate)

        parts.pop
      end
      nil
    end

    # The sealed package directory (the one carrying manifest.json and
    # collation/), or nil when the root table was resolved to a bare
    # file (no package → no tailorings).
    def package_dir
      sealed_package_dir(root_path)
    end

    # The package directory the Rust core reads for the collation
    # surfaces: root_path's resolution without raising — nil when nothing
    # resolves, or when the root table is a bare file outside a sealed
    # package (the core verifies the seal and cannot read one). Native's
    # seeding seam: the core resolves only an explicit directory or
    # RHOELLA_CLDR_DATA, and knows nothing of an installed gem.
    def resolved_package_dir
      path = resolved_root_path
      sealed_package_dir(path) if path
    end

    def root_path
      resolved_root_path or raise Error, MISSING_DATA_MESSAGE
    end

    # The root table's resolution order — the explicit path, the
    # installed rhoella-cldr gem, ENV["RHOELLA_COLLATION_DATA"] — nil
    # when nothing resolves. Memoized per resolution (reset! clears it):
    # the native engine resolves it before every bound call.
    def resolved_root_path
      @root_path ||= check_root_candidate(@data_path) ||
        check_root_candidate(gem_data_path) ||
        check_root_candidate(ENV["RHOELLA_COLLATION_DATA"])
    end

    def sealed_package_dir(root_json_path)
      dir = File.directory?(root_json_path) ? root_json_path : File.dirname(File.dirname(root_json_path))
      File.file?(File.join(dir, "manifest.json")) ? dir : nil
    end

    def check_root_candidate(candidate)
      return nil unless candidate

      expanded = File.expand_path(candidate)
      return expanded if File.file?(expanded)

      joined = File.join(expanded, "collation", "root.json")
      joined if File.file?(joined)
    end

    def gem_data_path
      require "rhoella/cldr"
      path = ::Rhoella::Cldr.gem_data_path
      path && File.join(path, "collation", "root.json")
    rescue LoadError, NameError
      nil
    end

    # ------------------------------------------------------------------
    # the comparator (the reference port of the gate-validated harness)
    # ------------------------------------------------------------------
    class Comparator
      attr_reader :table

      # tailoring: the sealed per-locale payload (rhoella#38) — "weights"
      # ({ key => [[p, ps, s, ss, t, ts, v], ...] }), "prefixes" ({ target
      # key => { prefix key => elements } }), "reorder_map" ([[lo, hi,
      # delta], ...]), "backwards_secondary", "case_first",
      # "suppress_contractions". With no tailoring the elements stay the
      # root 4-field hashes and the legacy key encoding — root keys are
      # byte-identical to the pre-tailoring engine.
      def initialize(root_json, tailoring: nil)
        @tailoring = tailoring
        @assigned_ranges = root_json["assigned_ranges"] || []
        @ccc_table = root_json["combining_classes"] || {}
        if tailoring
          @seven = true
          @table = {}
          root_json["weights"].each do |key, els|
            @table[key] = els.map { |el| [el["p"], 0, el["s"], 0, el["t"], 0, el["v"]] }
          end
          (tailoring["weights"] || {}).each { |key, els| @table[key] = els }
          @prefixes = tailoring["prefixes"] || {}
          @reorder_map = tailoring["reorder_map"] || []
          @backwards_secondary = !!tailoring["backwards_secondary"]
          @case_first = tailoring["case_first"]
          @alternate_shifted = tailoring["alternate"] == "shifted"
          @suppress = (tailoring["suppress_contractions"] || []).to_h { |hex| [hex.to_i(16), true] }
        else
          @seven = false
          @table = root_json["weights"]
          @prefixes = {}
          @reorder_map = []
          @backwards_secondary = false
          @case_first = nil
          @alternate_shifted = false
          @suppress = {}
        end
        # contraction keys indexed by FIRST codepoint, longest-first —
        # the greedy match then scans only that bucket
        @sequences = @table.keys.select { |k| k.include?(" ") && !suppressed?(k) }
                           .group_by { |k| k.split(" ").first.hex }
                           .transform_values { |ks| ks.sort_by { |k| -k.count(" ") } }
        # prefix rules indexed by the target's FIRST codepoint
        @prefix_targets = @prefixes.keys.group_by { |k| k.split(" ").first.hex }
      end

      def suppressed?(key)
        !@suppress.empty? && key.split(" ").any? { |hex| @suppress[hex.to_i(16)] }
      end

      def sequences_for(cp)
        @sequences[cp] || []
      end

      def prefix_rules_for(cp)
        @prefix_targets[cp] || []
      end

      # A prefix rule `prefix|target` matches when the text at i is the
      # target and the immediately preceding decomposed code points are
      # the prefix (already emitted — only the target consumes input).
      # Returns [elements, target_codepoint_count] or nil.
      def match_prefix_rule(target_key, cps, i)
        seq = target_key.split(" ").map { |h| h.to_i(16) }
        return nil unless cps[i, seq.length] == seq

        @prefixes[target_key].each do |prefix_key, els|
          prefix = prefix_key.split(" ").map { |h| h.to_i(16) }
          return [els, seq.length] if cps[i - prefix.length, prefix.length] == prefix
        end
        nil
      end

      def ccc(cp)
        @ccc_table[cp.to_s(16)].to_i
      end

      # per-codepoint canonical decomposition (NFD's expansion half, no
      # reordering) — memoized; surrogates have no decompositions and
      # ccc 0
      def decompose(cp)
        @decompose ||= {}
        @decompose[cp] ||= begin
          s = [cp].pack("U*")
          cps = s.valid_encoding? ? s.unicode_normalize(:nfd).each_codepoint.to_a : [cp]
          cps
        end
      end

      def implicit_weights(cp)
        Collation.implicit_weights(cp)
      end

      def emit_own(els, cp)
        if (entry = @table[cp.to_s(16)])
          els.concat(entry)
        else
          els.concat(@seven ? implicit_seven(cp) : implicit_weights(cp))
        end
      end

      # The 7-field form of the implicit weights (tailored mode)
      def implicit_seven(cp)
        aaaa, bbbb = Collation.implicit_primaries(cp)
        [[aaaa, 0, 0x0020, 0, 0x0002, 0, 0], [bbbb, 0, 0, 0, 0, 0, 0]]
      end

      def emit_matched(els, consumed)
        els.concat(@table[consumed[:key]])
        consumed[:skipped].each { |c| emit_own(els, c) }
      end

      # one contraction-candidate match attempt over cps[i...] (UTS#10
      # S2.1.2 + D33/D34): the starter must match exactly; a tail is
      # sought discontiguously ONLY when its ccc is nonzero (ccc-0
      # tails match contiguously only); a non-matching intervening mark
      # is skipped iff its ccc is nonzero AND differs from the sought
      # tail's ccc. Skipped marks' elements follow the contraction's.
      def match_contraction(key, cps, i, bound)
        seq = key.split(" ").map { |h| h.hex }
        pos = i + 1
        skipped = []
        seq[1..].each do |expected|
          seek_ccc = ccc(expected)
          seek = !seek_ccc.zero?
          found = false
          while pos < bound
            c = cps[pos]
            if c == expected
              found = true
              pos += 1
              break
            elsif seek && (ccc2 = ccc(c)) != 0 && ccc2 != seek_ccc
              skipped << c
              pos += 1
            else
              break
            end
          end
          return nil unless found
        end
        { key: key, pos: pos, skipped: skipped }
      end

      def elements_cps(cps)
        els = []
        cps = cps.flat_map { |cp| decompose(cp) }
        i = 0
        while i < cps.length
          # the combining cluster: the head (a ccc-0 starter or a mark
          # at the segment start) plus its following mark run (nonzero
          # ccc); any ccc-0 code point ends the run. The reorderable
          # range is canonically reordered BEFORE matching — canonical
          # equivalence demands permuted clusters weigh identically.
          j = i + 1
          j += 1 while j < cps.length && !ccc(cps[j]).zero?
          head_is_mark = !ccc(cps[i]).zero?
          lo = head_is_mark ? i : i + 1
          canonical_sort!(cps, lo...j) if j > lo

          matched = false
          # prefix contextual rules first (X|Y: Y weighted after the
          # preceding context X — the prefix is already emitted, only
          # the target consumes input)
          unless @prefix_targets.empty? || head_is_mark
            prefix_rules_for(cps[i]).each do |target_key|
              rule = match_prefix_rule(target_key, cps, i)
              next unless rule

              els.concat(rule[0])
              i += rule[1]
              matched = true
              break
            end
          end
          unless matched
            sequences_for(cps[i]).each do |k|
              consumed = match_contraction(k, cps, i, cps.length)
              next unless consumed

              emit_matched(els, consumed)
              i = consumed[:pos]
              matched = true
              break
            end
          end
          unless matched
            emit_own(els, cps[i]) unless head_is_mark
            # no contraction at the head: the mark run is re-walked
            # with contraction attempts at each mark; unmatched marks
            # weigh individually
            rewalk_end = j
            if j > lo
              m = lo
              while m < j
                consumed = nil
                sequences_for(cps[m]).each do |k|
                  consumed = match_contraction(k, cps, m, cps.length)
                  break if consumed
                end
                if consumed
                  emit_matched(els, consumed)
                  rewalk_end = consumed[:pos] if consumed[:pos] > rewalk_end
                  m = consumed[:pos]
                else
                  emit_own(els, cps[m])
                  m += 1
                end
              end
            end
            i = rewalk_end
          end
        end
        els
      end

      # stable canonical ordering of a non-starter run (UTS#15)
      def canonical_sort!(cps, range)
        segment = cps[range]
        cps[range] = segment.each_index.sort_by { |j| ccc(segment[j]) }
                            .map { |j| segment[j] }
      end

      # the UCA sort key: shifted variable-length weight encoding
      # (1-byte hi 0x01, 2-byte hi+1), levels separated by 0x01, the
      # variable-order tiebreak last
      def sort_key_cps(cps)
        return sort_key_tailored(cps) if @seven

        els = elements_cps(cps)
        key = +""
        [0, 1, 2].each do |level|
          field = %w[p s t][level]
          els.each do |el|
            w = el[field]
            next if w.zero?

            if w > 0xFFFF
              lead = 0xE000 + ((w - 0x10000) >> 8)
              key << [lead].pack("n") << [0xFF].pack("n") << [(w & 0xFF) + 1].pack("n")
            elsif w > 0xFF
              key << [(w >> 8) + 1].pack("C") << [w & 0xFF].pack("C")
            else
              key << [1].pack("C") << [w].pack("C")
            end
          end
          key << [1].pack("C")
        end
        key << [els.sum { |el| el["v"] }].pack("C")
        key
      end

      # the UCA comparison runs on the ELEMENT STREAMS, level by level
      # (the byte encoding cannot represent DUCET primaries >= 0xFF00)
      def compare(a, b)
        return compare_tailored(a, b) if @seven

        ea = elements_cps(a)
        eb = elements_cps(b)
        [0, 1, 2].each do |level|
          field = %w[p s t][level]
          wa = ea.filter_map { |el| el[field] }.reject(&:zero?)
          wb = eb.filter_map { |el| el[field] }.reject(&:zero?)
          return wa <=> wb unless wa == wb
        end
        ea.sum { |el| el["v"] } <=> eb.sum { |el| el["v"] }
      end

      # Sorts strings under this comparator's collation (stable; ties
      # fall back to code-point order so the result is total).
      def sort(strings)
        strings.sort_by { |s| [sort_key(s), s] }
      end

      def sort_key(cps)
        sort_key_cps(cps)
      end

      # ----------------------------------------------------------------
      # tailored mode (rhoella#38): 7-field elements [p, ps, s, ss, t,
      # ts, v]; each level is a stream of (base, sub) pairs
      # ----------------------------------------------------------------

      # The sort key for a tailored comparator: fixed-width 8-byte
      # weights (base u32 BE, sub u32 BE) per element per level, levels
      # separated by a 4-byte 0x00000000 (every emitted element has a
      # nonzero base, so the separator is unambiguous and sorts first),
      # the variable tiebreak last. The legacy variable-length encoding
      # cannot carry (base, sub) pairs without inversions.
      def sort_key_tailored(cps)
        els = elements_cps(cps)
        key = +""
        [0, 2, 4].each do |level|
          pair_stream(els, level).each do |base, sub|
            key << [base, sub].pack("NN")
          end
          key << [0].pack("N")
        end
        key << [els.sum { |el| el[6] }].pack("C")
        key
      end

      # The (base, sub) stream for one level: primaries reordered by
      # the script map, secondaries reversed under [backwards 2],
      # tertiaries case-swapped under caseFirst=upper; zero pairs are
      # ignorable at that level and emit nothing.
      def pair_stream(els, level)
        pairs = els.filter_map do |el|
          base = el[level]
          sub = el[level + 1]
          next if base.zero? && sub.zero?
          next if level < 4 && @alternate_shifted && el[6] == 1

          if level.zero? && !@reorder_map.empty?
            base = reorder_primary(base)
          elsif level == 4 && @case_first == "upper"
            base = (case_rank(base) << 16) | base
          end
          [base, sub]
        end
        pairs.reverse! if level == 2 && @backwards_secondary
        pairs
      end

      # [reorder ...]: the script permutation as [lo, hi, delta] ranges
      # over the primary space — a primary inside a range shifts by its
      # delta (constant per block, so each script's internal order is
      # preserved).
      def reorder_primary(p)
        @reorder_map.each do |lo, hi, delta|
          return p + delta if p >= lo && p <= hi
        end
        p
      end

      # caseFirst=upper ranks every element's tertiary by its DUCET case
      # band: uppercase (8..13) first, then the caseless/other bands,
      # then lowercase (2..7, and 25 — the final-sigma variant); the
      # weight itself orders within a band. Titlecase digraphs carry an
      # upper band on their first element and a lower band on the next,
      # so they land between the two — ICU's order.
      def case_rank(t)
        if t.between?(8, 13)
          0
        elsif t.between?(2, 7) || t == 25
          2
        else
          1
        end
      end

      # The tailored comparison: level by level over the (base, sub)
      # streams (an array of pairs compares lexicographically), the
      # variable tiebreak last.
      def compare_tailored(a, b)
        compare_elements(elements_cps(a), elements_cps(b))
      end

      # The comparison over precomputed element streams (the gate's
      # building block — one element build per string, many compares).
      def compare_elements(ea, eb)
        return compare_streams(ea, eb) if @seven

        [0, 1, 2].each do |level|
          field = %w[p s t][level]
          wa = ea.filter_map { |el| el[field] }.reject(&:zero?)
          wb = eb.filter_map { |el| el[field] }.reject(&:zero?)
          return wa <=> wb unless wa == wb
        end
        ea.sum { |el| el["v"] } <=> eb.sum { |el| el["v"] }
      end

      def compare_streams(ea, eb)
        [0, 2, 4].each do |level|
          wa = pair_stream(ea, level)
          wb = pair_stream(eb, level)
          return wa <=> wb unless wa == wb
        end
        ea.sum { |el| el[6] } <=> eb.sum { |el| el[6] }
      end
    end
  end
end
