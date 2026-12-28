# xArt Contacts — Architecture & Audit Map (v4.3.0)

## File map

| File | Responsibility |
|---|---|
| `lib/main.dart` | App shell, tabs, capsule host, splash host (`_SplashHost`) |
| `lib/core/state.dart` | `AppState`, `OpState`, `applyOpProgress` (per-event, monotonic), pause/retry/list-create orchestration |
| `lib/core/bridge.dart` | MethodChannel `com.xart.contacts/native` client (all calls below) |
| `lib/core/gen.dart` | Pure helpers: validation, naming, `parseImportText` (TXT/CSV/VCF paste) |
| `lib/core/i18n.dart` | fa/en/ar strings |
| `lib/core/theme.dart` | Themes, glass widgets, `AuroraBackground`, buttons |
| `lib/ui/widgets.dart` | `LiveOpPanel` (live counters), `CountUp` (prev-value only), elapsed ticker |
| `lib/ui/capsule.dart` | Top capsule + operation panel (speeds, pause/stop) |
| `lib/ui/splash.dart` | 1.15s intro, tap-to-skip |
| `lib/pages/create.dart` | Range create, import dialog, benchmark dialog, duplicate warning dialog |
| `lib/pages/delete.dart` | Delete-all + delete-by-range, blocked-help card |
| `lib/pages/numbers.dart` | On-device list + History tab (created/deleted/failed per number) |
| `lib/pages/settings.dart` | Theme/glass/flags incl. Ultra-fast mode |
| `android/.../MainActivity.kt` | Native engines (below) |

## MethodChannel contract (`com.xart.contacts/native`)

| Method | Direction | Purpose |
|---|---|---|
| `requestPermissions` | Dart→Native | READ+WRITE_CONTACTS |
| `createContacts` | → | Range create (`startPhone, baseName, count, batchId, allowDuplicates, skipNameRow`) |
| `createContactsIdx` | → | Create specific logical indexes (Retry-Failed), `seqTotal/baseCreated/baseSkipped/baseFailed` chain chunks into one logical op |
| `createFromList` | → | Create from explicit `numbers[]/names[]` (Import), max 20,000/call (UI caps 5,000, Dart chunks at 2,000) |
| `previewCreate` | → | Duplicate count on device + history-only count + samples |
| `listCreated` | → | This app's raw contacts still on device (numbers/names) |
| `listHistory` | → | Latest history status per number + counts |
| `countCreated` | → | On-device count |
| `deleteCreated` / `previewRange` / `deleteRange` | → | Delete engines |
| `benchmark` | → | Create→verify→delete→verify with full timing/memory report |
| `setPaused` | → | Pause/resume worker between batches |
| `stopCreation` | → | Cancel (also unpauses so the worker wakes and exits) |
| `openAppSettings`, `openSupport` | → | Intents |
| `creationProgress`, `deleteProgress` | Native→Dart events | **One event per confirmed contact, in order, never coalesced** |

## Create engine (`createEngine` + `TodoSource`)

Pipelines: Prep (target-key set → one narrow Data-table scan for device keys +
one history scan) → Assembly (duplicate outcomes emitted immediately) →
`applyBatch` with `caller_is_syncadapter=true`, aggregation disabled,
`SOURCE_ID` marker → per-result events → buffered ids+history flush per batch.

- Adaptive batch: starts at 50, EMA of ms/contact, target ≈400ms confirmation
  latency, clamped 10–250. A failed batch is split in half recursively; a
  single-contact failure is isolated, counted Failed, recorded in history,
  returned in `failedIndexes`, and the run continues.
- `skipNameRow` (Ultra-fast setting) drops the StructuredName row (2 ops/contact
  instead of 3); display name then falls back to the phone number.
- A batch is atomic in the provider, so results are knowable only when the
  transaction commits; the engine then streams one `+1` event per confirmed
  contact in order. Dart applies every event immediately (no debounce/throttle)
  and guards monotonicity.

## Delete engine v3 (`deleteJob`)

Stages, each only for survivors of the previous one:
1. Direct `ContentResolver.delete` RawContacts (normal), 500 ids/statement
2. Direct delete RawContacts + syncadapter URI
3. Aggregated Contacts delete (normal) by `CONTACT_ID`
4. Aggregated Contacts delete (+syncadapter)
5. Per-id RawContacts URI (applyBatch, 200/batch)
6. Per-id RawContacts+sync URI
7. Per-id Lookup URI (`Contacts.getLookupUri(contactId, lookupKey)`)

Confirmation: provider row-counts per chunk; partial counts are re-verified by
query; the **final** result is always one fresh re-query of the original ids —
anything still present is reported as Remaining, never Deleted.
Diagnostics on survivors: AppOps WRITE_CONTACTS state + owning account types.
History `DELETED` lines are written only for ids verified gone.

Known platform limits (cannot be coded around): contacts owned by read-only
accounts (some SIM/vendor accounts) may be refused by the provider; MIUI-style
granular permissions can silently deny deletion until enabled in system
settings (the app surfaces this via the blocked-help card + `writeOp` code).

## History schema (append-only log, survives deletion)

`created_number_history.txt`, one line per event:
`phone|epochMs|rawId|STATUS` with STATUS ∈ `CREATED|DELETED|FAILED`.
Legacy v1 lines (bare phone) read as `PREVIOUS`. Latest line per number wins.
This log is the duplicate oracle together with a live device scan: a number
that was created and later deleted is still detected (UI warns; user may
explicitly choose "create all").

## Progress/state flow

Native emits per-contact events → `Bridge.onEvent` → `applyOpProgress`
(monotonic, immediate) → `AppState.op` → only `LiveOpPanel` + capsule rebuild
(forms listen to `runningN`, which flips only on start/stop transitions).
Pause: `OpPhase.paused`; native worker sleeps between batches; counters freeze
and resume exactly. Retry-Failed re-runs only `failedIndexes` via
`createContactsIdx`/`createFromList` with global-counter chaining.

## Benchmark (real numbers on the test device)

Create page → Benchmark: creates N contacts in a chosen range, re-queries the
provider (`verifiedCreated = post − pre`), deletes them by marker/recorded ids,
re-verifies removal, and reports prep/insert/verify/delete ms, verified
overall + insert rates, delete rate, CPU ms, PSS delta, device/Android/API,
provider errors. Benchmark numbers enter history like any real creation.

## Speed expectations (honest)

The provider serializes writes behind its own database lock; the engine keeps
one worker (no blind parallelism), minimizes round-trips (1 applyBatch per
batch, 1 narrow scan per run, buffered file IO flushed per batch), and avoids
sync-adapter wake-ups. Achievable contacts/sec depends on the device ROM and
its ContactsProvider (flagships report 200+/s in similar bulk-insert setups;
some vendor providers cap far lower). The in-app benchmark is the measurement
of record for a given device.
