# Agent Integration Design — one intelligent design for all of Richard's agents

Date: 2026-12-12. Status: **design only — no source, test, roster, or listing file was changed to produce this document.**

Ordered by Richard, 2026-12-12: integrate ALL his agents — including Muse itself — with the quality bar he set the same night: **effectiveness, efficiency, advanced performance, bleeding-edge technology, high quality, intelligent design.**

This document audits how the agents are actually wired today (read from the files, not from memory), turns the bar into concrete engineering rules, and names the integration work in priority order. Anything not verified from a file in this audit is labelled **unverified**.

## 1. Current integration map

### 1.1 The app (Flutter/Dart + Rust core) — the most integrated part

The app already has shared services; the agents are not separate programs. They are personas over one stack:

| Piece | File | What it is | Wired to |
|---|---|---|---|
| Roster | `flutter_app/assets/characters.json` | 49 characters: 1 Danny `configured_voice_uncast`, 9 original cast with no status field (Dan, Rich, Crazy Kelly, Freddy, Tammy, Sally, Leo, Capricorn, Aquarius), 39 `registry_only_unconfigured` | `CharacterRegistry` |
| Chain of command | same file, top-level `chain_of_command` | Richard → Agent Rich → all agents; Chosen One Rich commands the cast day to day; every agent works for Richard directly too | **Nothing** — inert metadata by design; the loader parses only `characters` (see `docs/CHAIN_OF_COMMAND_ROSTER_2026-10-25.md`) |
| Turn engine | `flutter_app/lib/core/roundtable.dart` | `TurnEngine` (interest + addressed + drive + fairness + recency + jitter, seedable); `RoundtableSession.shared` — one table for the whole app | `CharacterAgent`, `InferenceRouter`, `MindStore`, `VoiceEngine`, `DannyChain` |
| Prompt builder | `flutter_app/lib/core/character_agent.dart` | `CharacterAgent.systemPrompt` / `reply` / `roundtablePrompt`; persona lock block gated on the character **carrying** lock data; Danny's moral core / guardrails / self-knowledge ride in every Danny prompt | `InferenceRouter`, `WebSearchService` |
| Inference routing | `flutter_app/lib/core/inference_router.dart` | Task-aware routing: dialogue/dream/interrogation → NVIDIA (or selected OpenAI/Gemini) with probe-then-fallback to local Ollama; embeddings/intent/banter local-only; 30 s probe cache; RPM gate; backoff 60 → 120 → 240 s (cap 900 s), 1 h account-block cooldown | `Tier10SystemController` (real measured latencies only) |
| Danny's chain | `flutter_app/lib/core/danny_chain.dart` | 8 stages: perceive → appraise → discern → draft → critique → revise → respond → reflect; critique/revise mandatory, no toggle | Roundtable (Danny turns only, when a mind is booted and a real stimulus exists), one-to-one chat |
| Mind | `flutter_app/lib/core/persistent_mind.dart` | `MindStore`: affect snapshots + self-models (interactions, affinities, interests, reflections, open loops); Danny's ledger + upgrade controller boot with every mind boot | SharedPreferences `mind_store_v1` |
| Dream | `flutter_app/lib/core/deep_dream.dart` | Per-agent consolidation: recall real memories → one inference call → store reflection + open loop; Danny's reflection drives guardrailed self-upgrade and a DREAM GIFT only when a real open loop formed | Rust daemon recall/remember; 15 min Kotlin tick (§4) |
| Telemetry | `flutter_app/lib/core/tier10_system_controller.dart` | Cloud/edge state machine mirroring the Rust circuit breaker; >250 ms latency counts as a failure signal; failure threshold 3 | `InferenceRouter` |
| Voice | `flutter_app/lib/core/voice_engine.dart` | ElevenLabs REST (needs Richard's key in secure storage) with system-TTS fallback **reported** via `lastPath`, never silent | `SecureKeys`, ElevenLabs voice IDs from the roster (Danny uncast) |
| Turn ledger | `flutter_app/lib/core/room_turn_ledger.dart` | Ordered record of Room turns, max 6 rounds, max 250 turns/room (older roll off and are gone), strict reply-chain rules; records turns only — generates no replies, calls no model | SharedPreferences `room_turns_v1` |
| Call history | `flutter_app/lib/core/call_history.dart` | On-device call record (7/7 tests when built) | Constructed in `avatar_call_view.dart`; whether its contents are surfaced in the UI is **unverified** in this audit |

Verified state of the app: `flutter test` 145/145, `flutter analyze` clean, `cargo test` 93/93, `tools/release_gate.sh --suites` PASS — all run 2026-12-12. Nothing is device-verified: no APK has ever been produced (Gradle loopback TCP blocked in this VM; retry every 20 min).

### 1.2 What is siloed (same project, no connection)

- **Roundtable transcript vs RoomTurnLedger.** The roundtable keeps its transcript in memory (`RoundtableSession.transcript`); the ledger records turns separately in SharedPreferences. A turn generated at the table is not automatically a ledger turn, and a ledger turn is never a generated line. Two ordered records of the same conversation, neither aware of the other.
- **Danny's stores vs everyone else's.** Only Danny has a ledger (`danny_ledger_v1`), an upgrade controller (`danny_upgrades_v1`), and a Lie Detector record (`lie_detector_v1`). The other 9 configured agents have affect + self-models only. No other agent has an accountability log.
- **Live layer vs the rest.** `liveavatar.dart` (no LiveAvatar key — "NOT live-verified"), `livekit_service.dart` (connect gated on the Crew Link flag), `deepgram_client.dart` (throws `no Deepgram API key configured`), `heygen.dart` — all gated on Richard's keys. No live provider call has ever been verified from the app.
- **Persona locks vs Danny.** By design, not a bug: locks are gated on lock data in the roster; Danny carries none, so his truthful self-knowledge is never displaced (§6).

### 1.3 The Collective Council — a separate static page

Lives at `~/workspace/ts-spaces/collective-council/index.html` (single static file, ~140 KB, runtime `static`). 13 seats including Emma (Nuance's own Live persona, not the TikTok Emma). Provider Hub covers Nuance, LiveKit, Deepgram, ElevenLabs, HeyGen; a KEYS page holds one masked field per provider (Nuance takes a token-endpoint address only); keys live **in memory only for the session** — the page states they are never written to localStorage, sessionStorage, cookies, or IndexedDB. Every live seat shows NOT CONNECTED until an endpoint actually answers. The Council Ledger renders from in-page state with a download button — **it does not persist** (§4).

The Council shares nothing with the app: no roster import, no memory, no ledger, no voice IDs, no approval record. It is a second cast in a second room.

### 1.4 Rich Gang OS tree — separate workspace, separate runtimes

`~/workspace/rich_gang_os/` (Python + Rust, not merged into the app):

- **Room** (`room/`, Rust): control plane with NATS/JetStream, `approval.rs` — HumanApproval as an enforced mechanism, not a label. Last recorded: 24/24 tests (2026-11-01; not re-run in this audit).
- **Vault + contracts** (`vault/`, `contracts/`): vault hardened, executor admin proposal-gated, halt/pause immediate; audit-readiness pass done — **not a professional audit**. Last recorded: vault 43/43, contracts 32/32 (2026-11-01; not re-run).
- **Guardrails + killswitch harnesses**: last recorded 12/12 and 5/5 (2026-11-01; not re-run). System-controls evidence only — not a legal compliance certification.
- **Unified routing contract** (`expansion_tier15_18/unified/`): the runnable contract for the whole OS — cognition and presentation as **independent axes**, Fortress as an always-on layer (never a mode), no silent fallback (missing key → explicit `MissingKeyError`, no call; missing photoreal host → `UNAVAILABLE`), upgrades to cloud values are protected actions, default verifier denies all. **9/9 tests, re-run in this audit.**
- **Scaffold/spec only:** UE5 photoreal (no GPU host/stream — `pixel_stream_client.dart` reports UNAVAILABLE), Frontier router (5/5 tests on fake transport only, no live calls), Fortress audit brief (no firm engaged), Sovereign Edge spec, NATS mesh PARKED pending Richard's infrastructure choice. The unified contract is the design; the tiers behind it are mostly not built.
- **Workflows** (`workflows/approval.py`): Ed25519 approval (RFC 8032), operator-key custody plan (no real key generated), HumanApproval enforced in Room and vault layers.

### 1.5 RichGen operator — paper mode, standalone

`~/workspace/rich_gang_os/richgen_operator/`: monitors the two RichGen pages read-only, computes the locked split (2% of net profit actually made and converted, 3% if first profit lands within `deployed_at + 3600 s`; Richard keeps 98%/97%) over a local hash-chained settled-profit ledger (`ledger.json`, **starts empty — verified: `{"events":[],"version":1}`**), tracks stakes (high-value threshold UNSET), runs 09:00–19:00 America/Chicago with time off. **40/40 tests, re-run in this audit.** Approval gate reuses `workflows/approval.py`; paper mode refuses every real-value action even with a valid artifact; live mode cannot be constructed (raises `RuntimeError`). It shares nothing with the app's daemon store or Danny's ledger.

### 1.6 Solana programs — built, never deployed

`richgen_staking` (8 instructions) and `richgen_payout` (10 instructions), `anchor build` passes, tests typecheck clean (8 staking, 15 payout). On-chain 0 run — VM blocks UDP, local validator transactions never confirm. Neither program is deployed anywhere; receiving wallet holds 0 SOL; deploy-payer plan CANCELLED. The payout design (`PAYOUT_RAIL_DESIGN.md`) is a design doc, not a built rail: the vault records gross volume + fees only and has no net-profit recording, no split, no distribution, no agent wallet registry.

## 2. The unified agent contract — the quality bar as engineering rules

Richard's bar, translated into rules every agent — app, Council, OS, operator, and Muse — must satisfy. A rule is either enforced by a test/gate or it is a wish; the enforcement column says which.

| Bar | Rule | Enforcement |
|---|---|---|
| Effectiveness | An agent call either completes its job or fails loudly with a named reason. No silent no-op, no fabricated line to keep the show going. (Roundtable already does this: inference throws → session `failed`, stops.) | Existing failure discipline in `roundtable.dart`, `danny_chain.dart`, `deep_dream.dart`; extend to every new integration point. Test: failure-path test per integration. |
| Efficiency | One inference call per task where the design allows it; shared probes cached (30 s today); no duplicated work — when a chain runs, its stages replace the generic equivalents, never double them (the Danny-roundtable wiring is the pattern). | Code review + the `danny_roundtable_test.dart` pattern (assert the generic path did NOT run). |
| Advanced performance | Latencies are measured, never invented. The 250 ms cloud-failure signal and the Tier-10 controller are the model. **No per-agent latency budget exists today; no memory-size budget; no dream-cycle cost budget.** Those budgets are gaps, not numbers — §5 P1 proposes them as Richard's call, not as invented figures. | `tier10_system_controller.dart` records only measured durations; the pasted 12.4/1.2 ms figures were deliberately never reproduced. |
| Bleeding-edge technology | Use the best available tooling and keep it current — but only what is real. LiteRT-LM is the locked on-device inference choice **after** APK + device verification; until then there is no on-device LLM runtime and the code must say so (it does: `edge_inference.rs` returns explicit errors). Frontier/photoreal stay gated behind keys and hosts that do not exist yet. | `docs/FLAGSHIP_PROGRAM_2026-10-23.md` locked decisions; release gate. |
| High quality | No change is called integrated, staged, or ready until verified: `flutter test` + `analyze` clean, `cargo test` where Rust changed, `release_gate.sh` after any core/`native_bridge.dart` change, live page/listing/repo checked — not claimed. | `~/AGENTS.md` release-gate convention; §5 (Muse). |
| Intelligent design | One routing contract (unified axes, §1.4) for every agent; no silent fallback anywhere (the router falls back to Ollama only as an explicit, reported routing event that trips the Tier-10 state); side effects are approval-gated; memory is one durable store (§4); persona is data, never an id list. | Unified contract tests (9/9); approval gates in Room, vault, workflows, operator. |

## 3. Shared services vs per-agent

**Shared across all agents (one implementation, one owner):**

- **Inference routing** — `InferenceRouter.shared` (app). The OS unified contract is the same shape in Python; the two must converge on one contract, not two dialects (§5 P2).
- **Memory / ledger** — the rusqlite single store + dream consolidation (§4). One durable store, per-agent scoping by key namespace.
- **Approval gating** — one decision record shape (hash-bound, single-use, expiring, human-signed) across Room, vault, workflows, and the operator gate. Today there are three implementations of the same idea; §5 P3 unifies the record, not the enforcement.
- **Voice resolution** — `VoiceEngine` (ElevenLabs → system TTS, path reported). One place decides which voice path a line took.
- **Telemetry** — `Tier10SystemController` semantics (measured latency, failure counts, cloud/edge state). The Council and operator have no telemetry today; they get the same vocabulary, not a second one.
- **Failure discipline** — fail loudly, stop, never fabricate (§2).

**Stays per-agent (never shared, never flattened):**

- **Persona locks** — data carried in the roster per character; gated on presence of the data. Never a global lock, never an id list.
- **Danny's chain** — his 8-stage configuration, his moral core, his guardrails, his truthful self-knowledge. No other agent gets the chain by inheritance, and no lock ever touches Danny.
- **Danny's ledger, upgrades, Lie Detector record** — his accountability is his own. Other agents' accountability, when built, is per-agent stores with the same append-only shape (§4), not writes into Danny's ledger.
- **Self-models / affect** — per-agent slices of the shared mind store; one agent's affinities and open loops are never another's.
- **The Council's seats** — 13 distinct personas with their own voice pickers; the Council deliberates as a body but each seat keeps its own voice and brief.

## 4. Persistence — long-term memory for all agents (first-class pillar)

### 4.1 What exists today (verified from the files)

| Store | What it actually persists | Where it lives on disk | Survives restart? | Survives rebuild? | Survives uninstall / data clear? |
|---|---|---|---|---|---|
| Rusqlite single conversation store (`rich_gang_ai_core/src/store.rs`, FFI `rga_store_*`, ABI 2) | Conversation memories (`remember`/`recall`, lexical token-overlap — not semantic embeddings), dream reflections (`dream-<id>-<ts>`), Danny's dream gifts (`gift-danny-<ts>`), runtime provenance (`runtime.config_schema`, `runtime.last_boot_at`). Single-table key-value behind a mutex; journal mode read back from SQLite, never assumed. | App-private support dir: `<supportDir>/rich_gang_ai/daemon_store.sqlite3`. The shipped asset `daemon_config.json` names **no** `store_path`; `main.dart` injects it at boot via `DaemonConfig.withStorePath`. The Kotlin dream-cycle handle deliberately strips `store_path` — tick-only, never a second writer. | Yes | Yes — the file is in the app support dir, **not** in `build/`, `target/`, or `.dart_tool/` | No (app-private data goes with the app) |
| MindStore (`persistent_mind.dart`) | Each agent's affect (PAD + when felt, decayed by real elapsed time on restore) + self-models (interactions, affinities, learned interests, reflections, open loops). A failed load returns fresh state and reports nothing restored — never a fabricated history. | SharedPreferences `mind_store_v1` (app-private data dir) | Yes | Yes | No |
| Danny's ledger (`danny_ledger.dart`) | Appraisal events as dated gratitude/slight entries with speaker + reason (120-char excerpt cap). Append-only. | SharedPreferences `danny_ledger_v1` | Yes | Yes | No |
| Danny's upgrades (`danny_upgrades.dart`) | Self-upgrade tuning state + trophy shelf + append-only accountability log; self-note bounded to 280 chars. | SharedPreferences `danny_upgrades_v1` | Yes | Yes | No |
| Lie Detector record (`lie_detector.dart`) | Statements checked, per-claim verdicts, speaker credibility. | SharedPreferences `lie_detector_v1` | Yes | Yes | No |
| RoomTurnLedger (`room_turn_ledger.dart`) | Room turns (user turns, character turns, replies) with strict chain rules. **Not append-only forever:** max 250 turns/room, older turns roll off and are gone. Records turns only — generates no replies. | SharedPreferences `room_turns_v1` | Yes | Yes | No |
| Call history (`call_history.dart`) | Call records. | SharedPreferences `call_history_v1` | Yes | Yes | No |
| RichGen operator ledger (`richgen_operator/ledger.json`) | Settled-profit events, append-only, hash-chained (SHA-256); tampering breaks the chain and is detected on load. **Starts empty** — verified `{"events":[],"version":1}`. | Workspace file (not on-device) | Yes | Yes | n/a (file, not app data) |
| Council Ledger (`ts-spaces/collective-council/index.html`) | **Nothing persists.** Renders from in-page state; keys are never written to localStorage/sessionStorage/cookies/IndexedDB; the only way anything leaves the page is the DOWNLOAD THE LEDGER button (export). A refresh wipes it. | In-memory only | No | No | No |

Two facts matter most. First: **the durable store is honest about itself** — `NativeBridge.storeState()` reports `{"persistent":bool,...}`; when the support dir cannot be resolved the daemon boots session-only and says so in the log instead of pretending to be durable. Second: **no durable state lives in regenerable output** — the Nov 6 cleanup trashed `target/` (22 GB), `build/`, `.dart_tool/` and nothing of value was lost, because the stores live in app-private dirs and workspace files. That is the invariant §4.3 protects.

Dream consolidation today: the Kotlin `DreamCycleService` ticks every 15 min (`TICK_MS = 15L * 60L * 1000L`); Dart `DeepDream` recalls each agent's real stored memories by interest topic, runs one inference call per agent that has memories, stores the reflection via `remember`, and adds it to the agent's self-model. **No memories → writes nothing.** Danny's reflection additionally drives his guardrailed self-upgrade and a DREAM GIFT only when the reflection names a real open loop.

### 4.2 The gap: what each agent remembers vs forgets

- **Danny remembers the most and the longest.** Ledger + upgrades + Lie Detector record + self-model + daemon-store memories + dream gifts. No other agent has a ledger or an accountability log; their past is affect + self-model + whatever the daemon store recalls by lexical overlap.
- **The 39 registry-only characters remember nothing.** They have no mind boot, no affect, no self-model, no dream pass. They are roster entries, not agents, until configured.
- **The Council remembers nothing at all.** Thirteen seats deliberate, vote, and the verdict is delivered — then a refresh erases the Ledger. The Council's memory is a download button.
- **The operator remembers only money.** Its ledger holds settled-profit events and nothing else; it cannot see Danny's ledger, the daemon store, or any conversation.
- **The Room forgets on a schedule.** The turn ledger caps at 250 turns per room; the roundtable transcript lives only in memory for the session. A long Room conversation has two partial records and no single ordered history.
- **Everything is siloed by storage mechanism.** Five-plus separate stores (rusqlite, six SharedPreferences keys, a workspace JSON file, in-page JS state) with no cross-references except one: Danny's ledger entries are written from roundtable appraisals. There is no way to ask "what does agent X remember about Y" across stores.
- **No namespacing enforcement.** Daemon-store keys are prefixed by convention (`dream-<id>-...`), not by schema. Any caller can write any key.
- **No retention or pruning policy.** The rusqlite store has `delete` but no pruning, no cap, no retention rule — it grows until someone deletes by hand. The turn ledger is the only store with a cap, and its cap deletes history.
- **No backup or migration.** No export for the app store (roundtable text export is transcript-only), no backup copy, no schema-migration story beyond the `runtime.config_schema` version key (v1). A schema change today has no path.
- **No per-agent privacy boundary in the store.** Shared and private memories live under the same flat key space with no enforced distinction.

### 4.3 The design: one durable long-term memory

**One store.** The rusqlite daemon store is the single durable memory for all agents — app, Council (once connected), and operator (by reference, not by moving its financial ledger). SharedPreferences keeps only small, hot state (affect snapshots, self-model caches, Danny's ledger/upgrades) as today; anything that must be remembered long-term goes to the rusqlite store. The operator's `ledger.json` stays the financial ledger of record — it is not merged into the app store — but its events are cross-referenced by hash from shared memory, so a profit event and the conversation that led to it can be joined.

**Key namespaces (enforced, not conventional).** Keys must match one of:

- `agent:<id>:memory:<key>` — an agent's own memories (conversations, reflections, gifts).
- `agent:<id>:ledger:<seq>` — append-only ledger entries for agents that have one (Danny today; others later). Ledger keys are never pruned and never overwritten; a write to an existing ledger key is an explicit error.
- `shared:fact:<key>` — facts about Richard, the world, and the business, attributable to their source (speaker + time). The Council's verdicts land here once the Council is connected.
- `shared:decision:<key>` — HumanApproval decisions (who approved, what, when, hash-bound), cross-referencing the approval records in Room/vault/workflows.
- `runtime:<key>` — provenance and schema (exists today: `runtime.config_schema`, `runtime.last_boot_at`).

Writes with an unscoped key are rejected with an explicit error — the same fail-loud discipline as the rest of the stack. Recall is scoped: an agent recalls its own namespace plus `shared:*` by default; another agent's `agent:<id>:` namespace is never returned to it.

**What's shared vs private.**

- Shared: `shared:fact` and `shared:decision` — the room's common knowledge. Council verdicts, Richard's standing instructions, verified facts about the business.
- Private to an agent: its `agent:<id>:` namespace — its memories, its ledger, its reflections, its open loops. Danny's ledger stays Danny-only; no other agent reads or writes it.
- Never shared, never stored: provider keys, secrets, and anything the KEYS page holds in memory only. Memory is about events, not credentials.

**Dream consolidation is the mechanism.** The 15-minute cycle and `DeepDream` stay as they are — recall real memories, consolidate with one inference call, store the reflection, write nothing when there is nothing to consolidate. Extended to: every configured agent gets a dream pass over its own namespace; shared facts are consolidated into `shared:fact` only when the reflection names a fact attributable to a real event. The Council gets a dream-equivalent pass only after it is connected (§5 P4); until then it has no memory to consolidate, and none is invented for it.

**Retention and pruning.** Ledgers are append-only forever — never pruned, never compacted. Derived memories (`agent:<id>:memory`) are prunable: oldest-first roll-off under a cap, with the cap itself a decision for Richard (no number is set in this design — the policy shape is the deliverable, not an invented figure). Pruning deletes derived memories only; it never deletes ledger entries, provenance, or shared decisions. A prune run writes a receipt (what was removed, when, under which cap) into `runtime:` so the loss is on the record.

**Backup and migration.**

- Export: a store export (JSON dump of all namespaces the exporter is entitled to read) written to a user-chosen file; the Council's download button is the model. Import re-validates every key against the namespace rules and refuses malformed entries — it never merges silently.
- Schema: `runtime.config_schema` carries the version; a bump runs a migration that rewrites keys in place and records the migration in `runtime:`; a store whose schema is newer than the code refuses to boot with an explicit error rather than misreading.
- **The Nov 6 invariant, made a rule:** durable state must never live in a regenerable directory. The store file lives in the app-private support dir; backups live in the support dir's `backup/` subfolder or a user-chosen location — never under `build/`, `target/`, `.dart_tool/`, or any directory the cleanup or a rebuild can delete. The release gate gains a check for this (§5 P1).

**Memory is real events only.** Recall returns stored payloads or nothing. Dream with no memories writes nothing (already true). A memory's source (speaker, time, store key) travels with it, so a recalled fact can always be traced. Persona locks never displace Danny's truthful self-knowledge — the lock block and the self-knowledge block are separate prompt sections, and no memory write touches either.

### 4.4 First implementation slice for persistence (build right after this design lands)

1. **Rust — `rich_gang_ai_core/src/store.rs`.** Add a `created_at` column to the KV table with a migration from the current schema (bump the store schema version; refuse newer-than-code schemas explicitly). Add namespace validation on write: keys must match `agent:<id>:` / `shared:` / `runtime:`; unscoped writes return an explicit `Err`. Add `store_prune(agent_id, keep)` — deletes oldest derived memories for one agent only; ledger keys are excluded by construction. Tests: in-module Rust tests — unscoped write rejected, ledger-key write-once enforced, prune keeps ledger + shared keys, migration upgrades v1 → v2. Run: `cargo test`.
2. **Dart — new `flutter_app/lib/core/long_term_memory.dart`.** One API over `NativeBridge`: `rememberAgent(agentId, text)`, `recallAgent(agentId, query)`, `recallShared(query)`, `recordSharedFact(key, text, source)`, `exportStore()` (JSON dump), `pruneAgent(agentId)`. No other file writes to the store directly after this lands. Tests: `flutter_app/test/long_term_memory_test.dart` — namespacing enforced (agent A cannot recall agent B's namespace), export round-trips, prune keeps ledger keys, unscoped writes throw. Run: `flutter test`.
3. **Dart — `flutter_app/lib/core/daemon_config.dart`.** Add a durability assertion used at boot: the resolved `store_path` must sit under the app support dir and must not contain a regenerable segment (`build/`, `target/`, `.dart_tool/`). A violation fails boot loudly.
4. **Dart — `flutter_app/lib/core/danny_ledger.dart`.** Each ledger entry gains an optional `storeKey` field: the daemon-store key of the source memory when one exists, null otherwise — never invented. Existing entries load with null. Tests: ledger round-trip with and without `storeKey`.
5. **Gate — `tools/release_gate.sh`.** Add a persistence check: assert the store file path resolves under the support dir (static check on `daemon_config.dart` constants + the `storeState().persistent` contract in the Dart test). Run: `release_gate.sh --suites`.
6. **Verification bar for the slice:** `cargo test` 93+ new tests green, `flutter test` 145+ new tests green, `flutter analyze` clean, release gate PASS. No APK/device step is needed for this slice — it is all local and testable in this VM.

## 5. Integration points in priority order (design only — none implemented here)

**P0 — One ordered record of the Room.** `RoundtableSession.step()` writes each generated turn to `RoomTurnLedger` with the real route label (`InferenceTask` name; Danny chain turns labelled as chain turns), and the ledger becomes the transcript's durable backing. Files: `flutter_app/lib/core/roundtable.dart`, `flutter_app/lib/core/room_turn_ledger.dart`; tests: extend `danny_roundtable_test.dart` + new `room_turn_ledger` wiring test (every generated turn appears exactly once, in order; a failed turn writes nothing). Highest leverage: ends the two-records problem and gives every later integration one history to read.

**P1 — Persistence slice (§4.4).** Files and tests as listed there. This is the foundation every other integration reads from; it goes second only because P0 removes the ambiguity about what "the conversation" is.

**P2 — One routing contract, two runtimes.** The Dart `InferenceRouter` and the OS `unified.py` contract converge on one documented table (task → primary → fallback → local-only) with the same no-silent-fallback rule and the same 250 ms failure signal. Files: `flutter_app/lib/core/inference_router.dart`, `rich_gang_os/expansion_tier15_18/unified/unified.py` + `UNIFIED_ARCHITECTURE.md`; tests: a contract-conformance test in each runtime asserting the same table. No behaviour change to either router in this slice — convergence of the contract first, behaviour second.

**P3 — One approval record.** Room (`room/src/approval.rs`), vault, `workflows/approval.py`, and the operator gate keep their own enforcement but emit the same decision record shape (approval id, action, approver, hash-bound artifact, expiry, single-use) into `shared:decision` (§4.3). Files: the four approval implementations + `long_term_memory.dart`; tests: one test per implementation asserting the record shape, plus a cross-reference test (a decision id issued in one layer resolves in the store). This is the piece that makes "Richard is the human approval" one auditable fact instead of four separate mechanisms.

**P4 — Council → app bridge (read-only first).** The Council stays a static page with memory-only keys. Its Ledger gains an export that the app can import into `shared:fact`/`shared:decision` (verdicts, votes) via the §4.3 import path — no live connection, no keys, no server. Files: `ts-spaces/collective-council/index.html` (export format), `long_term_memory.dart` (import validation); tests: export/import round-trip test, malformed-import refusal test. Live Council seats (Nuance token minter, LiveKit agent + token endpoint, provider keys) stay blocked on Richard's keys and his LiveKit Cloud tap — this slice deliberately does not touch them.

**P5 — Operator ledger cross-reference.** The operator's `ledger.json` stays the financial ledger of record; each settled-profit event gains a `memory_ref` (the `shared:fact` key of the conversation/decision it came from, when one exists). Files: `rich_gang_os/richgen_operator/ledger.py`, `richgen_operator.py`; tests: extend the operator suite (40 tests today) with cross-reference round-trip. Paper mode unchanged; no live mode, no value movement.

**P6 — Voice: one resolution, two surfaces.** The app's `VoiceEngine` stays the single voice resolver. The Council's ElevenLabs pickers keep loading from Richard's own account, but a pick is recorded as a `shared:fact` (seat → voice label, no ID stored in the page beyond the session) so the app and the Council cannot disagree about which voice a seat uses. Blocked until Richard picks voices; no ID is ever invented. Files: `flutter_app/lib/core/voice_engine.dart`, Council index.html (picker persistence of the *label* only).

**P7 — Call history surfacing.** Verify first whether `avatar_call_view.dart` surfaces `CallHistory` contents or only constructs it (unverified in this audit), then wire the view to the stored history or delete the dead construction. Files: `flutter_app/lib/views/avatar_call_view.dart`, `flutter_app/lib/core/call_history.dart`; tests: view test asserting stored calls render.

**Not an integration point (blocked outside code):** device verification. The APK build is blocked on the VM's `other_tcp` permission; nothing in this design unblocks it, and no integration claim in this document depends on a device. When the APK lands, P0–P7 get device-verified in order.

## 6. Muse itself — the assistant under the same bar

Muse is one of Richard's agents, so the bar applies to the assistant's own workflow. The conventions already recorded in `~/AGENTS.md`:

- **Release gate** (2026-10-23): after any change to `rich_gang_ai_core/` or `native_bridge.dart`, run `tools/release_gate.sh` (`--suites` for the full run) before calling a build integrated, staged, or ready — because all suites can be green while the staged binary is stale. *Verify-first, not claim-first.*
- **No silent repo drift** (2026-12-12): finished work that passes its tests gets committed and pushed the same turn it lands; the public repo must match the workspace. The incident it encodes: a whole finished feature sat uncommitted while the remote was at `f6426c7`; the fix was verifying 145/145 + analyze clean, committing as `94df006`, pushing to origin main.
- **Quality bar** (2026-12-12): effectiveness, efficiency, advanced performance, bleeding-edge technology, high quality, intelligent design — in practice: verify instead of claiming, pick the best available tooling and keep it current, make fixes durable rather than one-off patches, design so the failure can't recur.

**Where Muse's own workflow still falls short of the bar (gaps, honestly stated):**

- **Cross-chat drift.** This design exists because the integration lives in several heads: the main chat, this side chat, and `MEMORY.md`. There is no automatic state sync between chats; the shared record is curated by hand, and a fact recorded in one chat can sit unrecorded in another for a day. Cure (process, not code): design docs like this one are the single source of truth for cross-cutting decisions; `MEMORY.md` carries the durable facts; every turn that changes a shared fact updates the doc or the memory in the same turn — the same rule as the repo-drift convention, applied to knowledge.
- **Verification depends on remembering to verify.** The release gate is a convention in a file, not an enforced hook. A tired turn can skip it. Cure: the gate check belongs in the commit path — a `pre-push` hook in `rich_gang_ai/.git/hooks/` that refuses a push when the gate has not passed since the last core/`native_bridge.dart` change (hook file, not committed state; install step documented in the repo).
- **The APK retry loop is the opposite of efficient.** It runs the same failing build every 20 minutes and reports the same failure. Effective would be: probe the loopback permission first, and only run the build when the probe passes; back off the cadence when the probe keeps failing. The probe exists (two-process Java loopback); it is not wired into the job. Cure: rewrite the `apk-build-retry` job body to probe-first, build-second — a job-body change Richard has already authorised in substance ("keep trying until it is done" — the trying should be smart, not just frequent).
- **Muse's memory is files it must remember to read.** There is no retrieval guarantee: a relevant memory can sit unread in a daily file while the agent answers from the summary. Cure: the same discipline as the code — check the record before acting (memory search before any claim about prior work), and record decisions in the same turn they are made.

## 7. What stays untouched

- **Danny's chain rules.** 8 stages, critique/revise mandatory with no toggle, discernment against the daemon's witness facts (no facts → NO FACTS AVAILABLE, never a check against nothing), stimulus attributed to its real speaker, failure aborts the chain. No integration point in this document changes any of it.
- **The pitch rule.** `docs/SALES_LISTING_ADOPTED_2026-12-11_10K_FLAT.md` is the only approved way the asset may be pitched; condensations may shorten but never upgrade, soften, or drop disclosures. That file is not edited by this design or by any integration slice. Shark Tank stays $50,000 for 100% as submitted — do not resubmit.
- **The publish gate.** `docs/PUBLISH_GATE.md`: publish only at elite Hollywood-grade, cinematic, flagship, enterprise, verified level; the $50,000/$10,000 IP-and-code sale listing is the carved exception. Integration does not move the gate.
- **The no-mock-data rule.** No mock data, no mock math, no hallucination — in the app, in the Council, in the operator, in the ledgers, and in this design. Anything unverified is labelled unverified; anything unbuilt is labelled unbuilt.
- **Persona locks never displace Danny.** Locks are gated on lock data in the roster; Danny carries none; his truthful self-knowledge is the only identity claim he ever receives. No persistence or integration change touches that gate.
- **The chain of command.** Richard → Agent Rich → all agents; Chosen One Rich commands the cast day to day; every agent works for Richard directly too; Richard is the human approval. The chain is inert metadata in the roster and an enforced mechanism in Room/vault/workflows — integration unifies the approval record (§5 P3), it does not rewire the chain.
- **No live or billed API calls without Richard's keys.** No provider key is invented, requested, or stored by any integration slice. Live Council seats, LiveKit rooms, and frontier cognition stay gated until his keys and his taps exist.
- **No invented IDs.** No voice ID, model ID, provider ID, or wallet is invented anywhere in this design. Where an ID is needed and none exists, the design says so and waits.

---

*Audit basis: files read 2026-12-12 — `roundtable.dart`, `danny_chain.dart`, `character_agent.dart`, `inference_router.dart`, `room_turn_ledger.dart`, `tier10_system_controller.dart`, `persistent_mind.dart`, `deep_dream.dart`, `voice_engine.dart` (grep), `native_bridge.dart` (store functions), `daemon_config.dart`, `main.dart` (boot), `characters.json` (49 entries counted), `store.rs`, `Danny` docs, `CHAIN_OF_COMMAND_ROSTER_2026-10-25.md`, Council `index.html` (grep), `expansion_tier15_18/unified/` (9/9 tests re-run), `richgen_operator/` (40/40 tests re-run, ledger verified empty), `DreamCycleService.kt` (15 min tick). Counts labelled "last recorded" come from prior session records, not from this audit's runs.*
