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

    # The UCA sort key bytes for one string (the root collation — no
    # locale tailoring yet). Raises Rhoella::Collation::Error when no
    # data source resolves.
    def sort_key(str)
      comparator.sort_key(str.each_codepoint.to_a)
    end

    # Byte-level collation of two strings: -1 / 0 / 1 per the root
    # table.
    def compare(a, b)
      comparator.compare(a.each_codepoint.to_a, b.each_codepoint.to_a)
    end

    def data_path=(path)
      @data_path = path
      @comparator = nil
    end

    def reset!
      @comparator = nil
    end

    def comparator
      @comparator ||= Comparator.new(root_data)
    end

    def root_data
      JSON.parse(File.read(root_path))
    end

    def root_path
      [@data_path, gem_data_path, ENV["RHOELLA_COLLATION_DATA"]]
        .compact.filter_map do |c|
        expanded = File.expand_path(c)
        next expanded if File.file?(expanded)

        joined = File.join(expanded, "collation", "root.json")
        joined if File.file?(joined)
      end.first or raise Error, MISSING_DATA_MESSAGE
    end

    def gem_data_path
      require "rhoella/cldr"
      path = if defined?(::Rhoella::Cldr::Data)
               ::Rhoella::Cldr::Data::PATH
             else
               require "rubygems"
               spec = Gem::Specification.find_by_name("rhoella-cldr")
               File.join(spec.gem_dir, "data")
             end
      File.join(path, "collation", "root.json")
    rescue LoadError, NameError, Gem::LoadError
      nil
    end

    # ------------------------------------------------------------------
    # the comparator (the reference port of the gate-validated harness)
    # ------------------------------------------------------------------
    class Comparator
      attr_reader :table

      def initialize(root_json)
        @table = root_json["weights"]
        @ccc_table = root_json["combining_classes"] || {}
        # contraction keys indexed by FIRST codepoint, longest-first —
        # the greedy match then scans only that bucket
        @sequences = @table.keys.select { |k| k.include?(" ") }
                           .group_by { |k| k.split(" ").first.hex }
                           .transform_values { |ks| ks.sort_by { |k| -k.count(" ") } }
      end

      def sequences_for(cp)
        @sequences[cp] || []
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
          els.concat(implicit_weights(cp))
        end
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
          sequences_for(cps[i]).each do |k|
            consumed = match_contraction(k, cps, i, cps.length)
            next unless consumed

            emit_matched(els, consumed)
            i = consumed[:pos]
            matched = true
            break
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

      def sort_key(cps)
        sort_key_cps(cps)
      end
    end
  end
end
