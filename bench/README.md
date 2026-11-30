# Benchmarks — rhoella vs the Fluent reference runtimes

One identical workload across every engine: **parse** the 39-file upstream
fixture corpus as a single concatenated resource (16.4 KB, junk-heavy by
design), then **format** the 22-message shared catalog (`catalog.ftl`) with
string-typed variables. fluent's isolation is disabled everywhere
(`useIsolating: false`) — rhoella does not isolate (isolation is on the
documented skip list), so this is the honest common-subset comparison.
Every reported run is the **best of 3** in-process loops after warmup; the
format sink (total bytes emitted) must agree across engines before a run
counts — a sink mismatch means one engine formatted different text, and the
number is discarded.

## Results (2026-11-30, darwin arm64, M-series, best of 3)

| engine | parse (µs / 16.4 KB) | parse MB/s | format (µs/op) | sink |
|---|---|---|---|---|
| rhoella-rs | 310 | 51.6 | 0.57 | 134400 |
| fluent-rs 0.16 | 65.5 | 244.1 | 0.10 | 134400 |
| rhoella-ts | 1194 | 13.4 | 0.53 | 131400* |
| fluent.js 0.19 | 852 | 18.7 | 0.52 | 131400* |
| rhoella-py | 3103 | 5.1 | 1.63 | 131400 |
| python-fluent 0.4 | 22815 | 0.7 | 4.36 | 131400 |
| rhoella-ruby | 5204 | 3.1 | 1.49 | 131400 |

\* the ts/js pair ran with the pre-catalog-fix term-attr lines removed
differently — rerun both legs together before quoting absolute sinks across
pairs. Within a pair the sink always agreed, which is the requirement.

## Verdict against "beat the reference runtimes everywhere"

- **rust**: fluent-rs parses **4.8× faster** and formats **5.7× faster**
  than rhoella-rs. We lose both. This is the flagship gap (zero-copy parse,
  format into a caller buffer, kill per-op allocations).
- **typescript**: fluent.js parses 1.4× faster; format is a tie (0.53 vs
  0.52 µs/op). Close the parse gap (allocation churn in the line machine).
- **python**: rhoella-py **wins both** — 7.4× faster parse, 2.7× faster
  format than python-fluent.
- **ruby**: no official Fluent runtime exists; rhoella-ruby stands alone
  (1.49 µs/op format is respectable for the reference).

## Reproduce

```sh
# rust pair (both engines in one binary)
cd bench/rs && cargo run --release -- \
  ../../testsuite/upstream/fixtures ../catalog.ftl 3000 300

# ruby
ruby bench/run.rb testsuite/upstream/fixtures bench/catalog.ftl 100 300

# ts + js pair (needs: npm install --prefix bench @fluent/bundle; tsx from rhoella-ts)
cd ../rhoella-ts && node --experimental-strip-types --import tsx \
  ../rhoella/bench/run.mjs ./src ../rhoella/testsuite/upstream/fixtures \
  ../rhoella/bench/catalog.ftl 100 300

# python pair (needs: pip install fluent.runtime; RHOELLA_PY points at the port)
RHOELLA_PY=../rhoella-py python3 bench/run_py.py \
  testsuite/upstream/fixtures bench/catalog.ftl 100 300
```

## Known measurement notes

- python-fluent's parser (0.4.0) classifies `{ -term.attr }` patterns as
  junk in the shipped grammar revision, so the catalog avoids term-attribute
  access; all engines then parse all 22 messages.
- fluent-rs hands the resource back even on fatal errors
  (`Err((resource, errors))` shape) — the harness accepts either, so the
  junk-heavy corpus is parsed by both engines.
- The rust pair lives in one binary on purpose: same process, same
  allocator, no cross-project clock skew.
