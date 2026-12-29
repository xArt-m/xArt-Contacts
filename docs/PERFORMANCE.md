# Performance baseline & regression guard

## Reference measurements (user-reported, reference device)

| Build | Insert path | Batch policy | Observed speed |
|---|---|---|---|
| v4.1.0 | Plain URIs, 3 ops/contact, aggregation disabled | Fixed 200 contacts/transaction | ~40–50 contacts/s |
| v4.2.0 / v4.3.0 | `caller_is_syncadapter=true` URIs | **Latency-targeted adaptive** (target 180→400ms/batch, min 5–10) | ~4 contacts/s |
| v4.3.1 | Plain URIs again (v4.1 path) | **Throughput-seeking `BatchSizer`** (probes 200/100/300/200, exploits best measured, floor = best) | to be re-measured with in-app benchmark |

## Root cause of the 40 → 4 regression

Provider transaction time ≈ `F + B·w` (F = fixed per-transaction cost —
provider wakeup, journal commit, sync/aggregation machinery; w = per-contact
work; B = contacts per batch). Throughput is `B / (F + B·w)`, which is
**maximized by large B** whenever F dominates.

The v4.2/v4.3 sizer instead targeted a *latency* per batch. With a large F
the EMA per-contact time at small B is `(F + B·w)/B ≈ F/B`, so the target
`B_next = targetMs / perContactMs` collapses towards the minimum clamp
(5–10). At B=10 with F≈2s, w≈5ms: throughput = 10/2.05s ≈ **4.9/s** — exactly
the observed collapse. At B=200: 200/3.0s ≈ 66/s (order of the v4.1 figure;
exact F/w vary by ROM). The latency-targeted controller was mathematically
guaranteed to spiral down on such providers.

The `caller_is_syncadapter` insert flag was introduced in the same release
without a measurement on the reference device; v4.3.1 reverts inserts to the
proven plain-URI path (the flag remains only in delete fallbacks, where it is
one of several verified stages).

## The fix: `BatchSizer` (pure Kotlin, `MainActivity.kt`)

- Starts at the proven B=200, probes [200, 100, 300, 200], then exploits the
  size with the best measured contacts/sec; re-probes 1.5×best every 40 batches.
- Batch 0 and partial/tail batches are ineligible for "best" (one-off marker
  query / fixed-cost poisoning).
- Never sizes below the best measured size → the collapse spiral is impossible
  by construction.
- Unit tests: `android/app/src/test/java/com/xart/contacts/BatchSizerTest.kt`
  (fixed-cost-dominant provider, moderate provider, fast provider, tail-batch
  poisoning, periodic exploration). CI runs `:app:testDebugUnitTest` **before**
  the release build; a failure blocks the APK.

## Release gate (manual, device-side)

CI has no Android device, so the numeric gate is the in-app benchmark
(Create page → Benchmark), which reports *verified* rates
(`verifiedCreated = present-after − present-before`, re-queried from the
provider). Before publishing a release:

1. Run the benchmark (1,000 contacts) on the reference device.
2. Compare `createRate` (verified) against the last recorded reference value
   for that device. If it dropped >30%, do not release — investigate first.
3. Record device model / Android version / provider behavior in the release notes.

Counter correctness is covered independently by Dart tests
(`test/op_progress_test.dart`: exact +1 sequence, monotonicity, pause/retry)
and by the benchmark's verify-by-requery step (correctness ≠ speed evidence).
