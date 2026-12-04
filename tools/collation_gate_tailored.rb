# frozen_string_literal: true

# The per-locale collation gate (rhoella#38): ICU's collator (Node's
# Intl.Collator — the CLDR tailorings as the reference library
# implements them) is the ORACLE; the engine's comparator over the
# sealed baked tailorings is the SUBJECT. For every locale in the gate
# set a corpus is built — a base sample over the world's scripts plus
# strings derived from the locale's own baked tailoring entries — and
# every pair's ordering must agree.
#
#   ruby tools/collation_gate_tailored.rb            # the gate set
#   GATE_LOCALES=de,fr,sv ruby tools/collation_gate_tailored.rb
#
# A strict disagreement (both non-zero, opposite signs) or a lost
# distinction (oracle non-zero, ours zero) FAILS. A finer distinction
# (oracle zero, ours non-zero) is reported, not failed: ICU's default
# strength may fold distinctions the engine keeps. ICU's bundled CLDR
# may lag the pinned bake — the drift is reported per locale, never
# hidden (the pinned release wins).

$LOAD_PATH.unshift(File.expand_path("../reference/ruby", __dir__))
require "json"
require "open3"
require "rhoella"

DATA_DIR = ENV["RHOELLA_CLDR_DATA"] || File.expand_path("../vendor/cldr", __dir__)
ORACLE = File.expand_path("collation_oracle_icu.mjs", __dir__)
Rhoella::Collation.data_path = DATA_DIR

GATE_LOCALES = (ENV["GATE_LOCALES"] || "de,fr,fr-CA,sv,da,es,it,ru,pl,cs,hr,lt,nl,pt," \
  "fi,nb,hu,ro,sl,sk,bg,uk,sr,tr,ar,he,hi,th,vi,id,ms,fil,ko,ja,zh,zh-Hant").split(",")

BASE = (
  %w[a A b B c C d D e E f F g G h H i I j J k K l L m M n N o O p P q Q r R s S t T u U v V
     w W x X y Y z Z æ Æ ø Ø å Å ä Ä ö Ö ü Ü ß é É è È ê Ê ë Ë á Á à À â Â ã Ã ç Ç í Í ì Ì
     î Î ï Ï ñ Ñ ó Ó ò Ò ô Ô õ Õ ú Ú ù Ù û Û ý Ý ÿ š Š ž Ž č Č ć Ć đ Đ ħ Ħ ă Â ĺ Ĺ ń Ń
     ŕ ť Ť ů ż Ż ą Ą ę Ę ś Ś ź Ŕ ǐ Ǒ ǔ ē Ě ī Ī ō Ō ū Ū ț Ț ș Ș] +
  %w[α β γ δ ε ζ η θ ι κ λ μ ν ξ ο π ρ σ τ υ φ χ ψ ω Α Β Γ Δ Ε Ζ Η Θ Ι Κ Λ Μ Ν Ξ Ο Π Ρ Σ Τ Υ Φ Χ Ψ Ω] +
  %w[а б в г д е ё ж з и й к л м н о п р с т у ф х ц ч ш щ ъ ы ь э ю я
     А Б В Г Д Е Ё Ж З И Й К Л М Н О П Р С Т У Ф Х Ц Ч Ш Щ Ъ Ы Ь Э Ю Я] +
  %w[א ב ג ד ה ו ז ח ט י כ ל מ נ ס ע פ צ ק ר ש ת] +
  %w[ا ب ت ث ج ح خ د ذ ر ز س ش ص ض ط ظ ع غ ف ق ك ل م ن ه و ي ة ى ء أ ئ ؤ إ آ] +
  %w[ก ข ค ง จ ฉ ช ซ ฌ ญ ฎ ฏ ฐ ฑ ฒ ณ ด ต ถ ท ธ น บ ป ผ ฝ พ ฟ ภ ม ย ร ล ว ส ห ฬ อ ฮ ะ า ำ] +
  %w[अ आ इ ई उ ऊ ऋ ए ऐ ओ औ क ख ग घ ङ च छ ज झ ञ ट ठ ड ढ ण त थ द ध न प फ ब भ म य र ल व श ष स ह] +
  %w[가 나 다 라 마 바 사 아 자 차 카 타 파 하 각 낙 닥 락 막 박 삭 악 작 착 칵 탁 팍 학] +
  %w[あ か さ た な は ま や ら わ ん い き し ち に ひ み り ゐ う く す つ ぬ ふ む ゆ る え け せ て ね へ め れ ゑ お こ そ と の ほ も よ ろ を
     ア カ サ タ ナ ハ マ ヤ ラ ワ ヷ ン イ キ シ チ ニ ヒ ミ リ ヰ ウ ク ス ツ ヌ フ ム ユ ル ヱ エ ケ セ テ ネ ヘ メ レ オ コ ソ ト ノ ホ モ ヨ ロ ヲ ー ヽ ヾ] +
  %w[一 二 三 人 大 中 日 月 火 水 木 金 土 山 川 空 天 地 生 年 亜 唖 娃 阿 哀 愛 挨 悪 握 旭 葦 芦 鯵 梓 圧 斡 宛 姐 虻 飴 絢 綾 鮎 或 粟 袷 安 庵 按 暗 案 闇 鞍 杏 以 伊 位 依 偉 囲 夷 委 威 尉 惟 意 慰 易 椅 為 畏 異 移 維 緯 胃 萎 衣 謂 違 遺 医 井 亥 域 育 郁 磯 壱 溢 逸 稲 茨 芋 鰯 允 印 咽 員 因 姻 引 飲 淫 胤 蔭 院 陰 隠 韻 吋 右 宇 烏 羽] +
  %w[ㄅ ㄆ ㄇ ㄈ ㄉ ㄊ ㄋ ㄌ ㄍ ㄎ ㄏ ㄐ ㄑ ㄒ ㄓ ㄔ ㄕ ㄖ ㄗ ㄘ ㄙ ㄧ ㄨ ㄩ ㄚ ㄛ ㄜ ㄝ ㄞ ㄟ ㄠ ㄡ ㄢ ㄣ ㄤ ㄥ ㄦ] +
  ["0", "1", "2", "3", "9", "10", "100", " ", "-", "–", "(", ")", ".", ",", ";", ":", "!", "?",
   "'", "\"", "/", "\\", "+", "=", "<", ">", "@", "#", "$", "%", "&", "*", "~", "^", "_", "|"]
).uniq.freeze

# a deterministic sub-sample (sorted, then strided) of a locale's baked
# tailoring entries as strings — the characters the tailoring touches
def tailoring_strings(locale, limit)
  payload = Rhoella::Collation.tailoring_for(locale)
  return [] unless payload

  keys = (payload["weights"] || {}).keys.sort
  keys = keys.each_slice([keys.size / limit, 1].max).map(&:first).first(limit) if keys.size > limit
  keys.filter_map do |key|
    cps = key.split(" ").map { |h| h.to_i(16) }
    cps.pack("U*").unicode_normalize(:nfc)
  rescue RangeError, ArgumentError
    nil
  end.uniq
end

def corpus(locale)
  strings = BASE.dup
  strings += tailoring_strings(locale, 110)
  strings += %w[aáàäåãæ b B zZ ö Ø aa Aa ae Ae ä Ä oe œ ß ss ch Ch ll Ll ñ Ñ].flat_map do |s|
    [s, s.upcase, s.downcase]
  end
  strings.uniq.first(230)
end

# the engine's pairwise signs over precomputed element streams
def engine_signs(comparator, strings)
  streams = strings.map { |s| comparator.elements_cps(s.unicode_normalize(:nfd).each_codepoint.to_a) }
  n = strings.length
  signs = +""
  (0...n).each do |i|
    ((i + 1)...n).each do |j|
      c = comparator.compare_elements(streams[i], streams[j])
      signs << (c.negative? ? "-" : c.positive? ? "+" : "0")
    end
  end
  signs
end

corpora = GATE_LOCALES.to_h { |l| [l, corpus(l)] }
oracle_json, = Open3.capture2("node", ORACLE, stdin_data: JSON.generate(corpora))
oracle = JSON.parse(oracle_json)

total_pairs = 0
total_strict = 0
total_lost = 0
failed_locales = []
puts format("%-8s %6s %8s %8s %8s %7s", "locale", "pairs", "strict", "lost", "finer", "equal")
GATE_LOCALES.each do |locale|
  strings = corpora[locale]
  n = strings.length
  ours = engine_signs(Rhoella::Collation.for_locale(locale), strings)
  theirs = oracle.fetch(locale)["signs"]
  strict = 0
  lost = 0
  finer = 0
  equal = 0
  samples = []
  idx = 0
  (0...n).each do |i|
    ((i + 1)...n).each do |j|
      o = ours[idx]
      t = theirs[idx]
      idx += 1
      equal += 1 if o == t
      if t == "0"
        finer += 1 if o != "0"
      elsif o == "0"
        lost += 1
      elsif o != t
        strict += 1
        samples << "#{strings[i].inspect} vs #{strings[j].inspect}: oracle #{t} ours #{o}" if samples.size < 4
      end
    end
  end
  pairs = n * (n - 1) / 2
  total_pairs += pairs
  total_strict += strict
  total_lost += lost
  if (strict + lost).positive?
    failed_locales << locale
    puts format("%-8s %6d %8d %8d %8d %7d  FAIL", locale, pairs, strict, lost, finer, equal)
    samples.each { |s| puts "           #{s}" }
  else
    puts format("%-8s %6d %8d %8d %8d %7d  ok", locale, pairs, strict, lost, finer, equal)
  end
rescue StandardError => e
  failed_locales << locale
  puts format("%-8s ERROR %s: %s", locale, e.class, e.message[0, 120])
end

puts
puts "GATE[tailored]: #{GATE_LOCALES.size} locales, #{total_pairs} pairs — " \
     "#{total_strict} strict disagreements, #{total_lost} lost distinctions"
if failed_locales.empty?
  puts "GATE[tailored]: PASS"
else
  puts "GATE[tailored]: FAIL — #{failed_locales.join(', ')}"
  exit 1
end
