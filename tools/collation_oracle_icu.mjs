// The per-locale collation oracle (rhoella#38): ICU's own collator —
// the CLDR tailorings as implemented by the reference library — over a
// corpus supplied on stdin as JSON { locale: [strings, ...] }. Prints
// JSON { locale: { "n": count, "signs": "<flat upper-triangle signs>" }
// } where signs[i*n + j - (i+1)(i+2)/2] is '-' / '0' / '+' for the pair
// (i < j). The Ruby gate compares these against the engine's
// comparator; CLDR-version drift between ICU's bundled CLDR and the
// pinned bake is reported, never hidden.
import { readFileSync } from "node:fs";

const input = JSON.parse(readFileSync(0, "utf8"));
const out = {};
for (const [locale, strings] of Object.entries(input)) {
  const collator = new Intl.Collator(locale, { usage: "sort" });
  const n = strings.length;
  const signs = [];
  for (let i = 0; i < n; i += 1) {
    for (let j = i + 1; j < n; j += 1) {
      const c = collator.compare(strings[i], strings[j]);
      signs.push(c < 0 ? "-" : c > 0 ? "+" : "0");
    }
  }
  out[locale] = { n, signs: signs.join("") };
}
process.stdout.write(JSON.stringify(out));
