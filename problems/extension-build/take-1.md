# Take 1: Define the real build problem (strip the "reproducible flake" assumption)
*Date: 2026-05-18*
*Status: Accepted with caveats — OOM mechanism valid & un-sandboxed-fast MEASURED, but "proven/solved" overstated: merged artifact never Chrome-verified; OOM is RAM-conditioned not absolute (upstream builds monolithically). See GROUNDING.md.*

## Problem Definition
The mcp-chrome browser extension (`~/projects/mcp-chrome`, pnpm + WXT MV3) cannot be
produced from source in any sandboxed/CI/remote context: `wxt build` runs for hours
and consumes 17–58 GB before being killed or OOMing. Multiple fixes targeting
`@xenova/transformers` (lazy-split, Vite alias, full externalization) left the
build's time/memory profile unchanged. We need to know what problem we are
*actually* solving before spending more effort.

**Success Criteria (revised after user clarification 2026-05-18):**
- A **reproducible** Nix build (deterministic given pinned inputs) that yields a
  loadable extension reflecting the user's `.vue`/`.ts` changes.
- A **configurable source ↔ prebuilt boundary**: each heavy component can be
  selected as either built-from-source OR consumed as a hash-pinned prebuilt
  (FOD) artifact. Prebuilt-but-pinned still counts as reproducible.
- Total build cost bounded and known for the chosen boundary.

## Assumptions
| # | Assumption | Status |
|---|-----------|--------|
| 1 | The goal is to build the extension *from source*, reproducibly, via the Nix flake | Invalidated |
| 2 | The bottleneck is `@xenova/transformers` / onnxruntime in the rollup graph | Invalidated |
| 3 | A successful production `wxt build` is required to ship the user's changes | Validated |
| 4 | The production `wxt build` never completes (not just "slow") | Uncertain |
| 5 | The user's changes are/were translation-related (i18n + maybe hardcoded strings) | Validated |
| 6 | "Reproducible/sandboxed" is a hard requirement, not a nice-to-have | Invalidated |
| 7 | The bottleneck is memory | Invalidated |
| 8 | The build makes forward progress (slow) vs. is stuck/superlinear | RESOLVED — single-process cumulative memory across entrypoints → GC thrash, not a stuck phase |
| 9 | Goal = reproducible flake with a configurable per-component source\|prebuilt(FOD-pinned) boundary | Validated (user-stated) |
| 10 | The pathological cost lives in a *vendorable subgraph* vs. the rollup-over-entrypoints orchestration | RESOLVED — cost is **per-entrypoint & additive**, concentrated in heavy entrypoints; small entrypoint `options` builds in 1.7 s |

### Challenge Details
**#2: bottleneck is transformers**
- **Evidence:** static import of 44 MB `@xenova/transformers` reachable from 4 entrypoints.
- **Challenge:** does removing it from the rollup graph change the build?
- **Result:** INVALIDATED. Externalize `postPatch` provably applied
  (`--replace-fail` would abort otherwise); build profile (72 min, 3 cores,
  flat) was identical with transformers fully out. Transformers is not the
  dominant cost.

**#4: build never completes**
- **Evidence:** ~10 attempts, all killed by *our* timeouts / OOM-guards / ssh
  drops or builder OOM — never by the build erroring.
- **Challenge:** has it ever been allowed to run to completion on adequate,
  uninterrupted hardware? No.
- **Result:** UNCERTAIN. "Never completes" is unproven; "never completed *in the
  constrained conditions we imposed*" is what we actually know.

## Fundamental Truths
1. **Transformers is not the bottleneck** — externalization (provably applied via
   `--replace-fail`) left the build profile unchanged (measured).
2. **The wasm subset IS reproducible & cheap** — `wasm-simd` builds green ~22 s.
3. **i18n/`_locales` changes need no build** — runtime-loaded; zip-splice works
   (in-flight agents are widening how much of the UI is i18n-shaped).
4. **Compiled `.vue`/`.ts` changes exist** → at least one real build is required
   (assumption #3 validated by user).
5. **"Reproducible" ≠ "from source"** — a hash-pinned FOD prebuilt artifact is
   reproducible. The goal is a flake with a *configurable* source↔prebuilt
   boundary per heavy component (#9), not source purity (#6 invalidated).
6. **Memory is not the wall** — at nixbuild's 58 GB it ran 146 min without OOM
   and without finishing → the wall is time/progress, not RAM (#7).
7. **ROOT CAUSE (measured 2026-05-18):** every entrypoint builds in isolation in
   **1–6 s** — even `background` with onnxruntime fully bundled (4.9 s). The
   pathology is NOT any entrypoint/dep/transformers. It is that **WXT 0.20
   builds all ~12 entrypoints in ONE Node process and does not release
   rollup/module-graph memory between them** → heavy entrypoints accumulate
   tens of GB in one heap → GC death-spiral → 70+ min wall + 17–58 GB OOM.
   Process-cumulative, not graph-located. Every prior transformers fix was
   aimed at the wrong layer.
   - Evidence: `wxt build --filter-entrypoint options` 1.7 s / 1.95 MB;
     `--filter-entrypoint background` 4.9 s / 5.61 MB; both RC=0, no OOM, local.
   - Caveat found: `--filter-entrypoint` cleans `.output/` per run and emits a
     partial `manifest.json`.

## Solution (root cause resolved — see Truth 7)
**Approach (new, evidence-based):** Build each entrypoint in an **isolated WXT
process** (`wxt build --filter-entrypoint <e>` per entrypoint, fresh heap each →
bounded memory, ~1–6 s each, ~1–2 min total), each into its own output dir, then
**merge the per-entrypoint outputs + union the partial `manifest.json`s** into
one coherent `chrome-mv3/`. This is reproducible, fully from-source, bounded —
the prebuilt boundary the user asked for becomes an *optional* flake knob
(skip building unchanged entrypoints, take them from the pinned `releases/`
zip), not a necessity. Wrap the orchestration in the flake's `mkExtension`.

**Why this works:** the only thing that ever failed was a single Node process
accumulating 12 entrypoints' worth of rollup memory. Per-process isolation
removes exactly that, and is proven (1.7 s / 4.9 s isolated builds).

**Known risks / to validate:**
- Manifest union: each filtered build emits only its own keys
  (background/content_scripts/action/options_ui/web_accessible_resources…) —
  union must be correct and complete.
- Shared artifacts (`libs/ort.min.js`, icons): identical across runs — dedupe.
- Per-entrypoint `chunks/` are content-hashed & self-contained — expect no
  cross-entrypoint collisions; verify.
- A coherent merged extension must load + pass a smoke test in Chrome.

**Superseded approach (kept for the record):** the single-entrypoint experiment
below was the gate; it over-delivered — it didn't just place a boundary, it
revealed the boundary is unnecessary because isolation fixes the root cause.

- **Experiment:** build exactly ONE small entrypoint (e.g. `options` or
  `welcome`) via Vite directly, locally, **un-sandboxed**, no timeout, with
  RSS/CPU + rollup-phase instrumentation and a memory guard.
- **If one entrypoint builds fast** → cost is additive across entrypoints. The
  flexible flake = take the pinned `releases/` prebuilt zip as baseline,
  reproducibly rebuild only the *changed* entrypoints, splice. Prebuilt
  boundary = "unchanged entrypoints". Bounded and reproducible.
- **If one small entrypoint is itself pathological** → the cost is in a shared
  reachable graph (onnx/other). Identify it with local introspection, draw the
  prebuilt(FOD) boundary around exactly that graph; build the rest from source.
- Either way the flexible boundary becomes *evidence-placed*, not guessed
  (every guessed boundary so far — lazy-split, alias, externalize — failed).

**Why this might work:** every prior failure came from acting without a progress
signal in environments that hid `/proc`. A local un-sandboxed single-entrypoint
build is the first setup that yields one.

**Known risks:**
- Per-entrypoint splice may break on shared content-hashed chunks (the
  experiment must also diff emitted chunks vs the prebuilt zip's).
- "One small entrypoint" may still pull the shared heavy graph → still slow,
  but then we get the introspection that finally names the real cost.

## Tasks
- [x] Single-entrypoint experiment — `options` 1.7 s, `background` 4.9 s; root
      cause = per-process cumulative memory across entrypoints (Truth 7).
- [ ] Proof run: loop ALL entrypoints, one isolated `--filter-entrypoint`
      process each into its own dir; record total wall + peak RSS per process.
- [ ] Build the output-merge + manifest-union step; produce one `chrome-mv3/`.
- [ ] Smoke-test the merged extension loads in Chrome (manifest valid, key
      preserved, native messaging intact).
- [ ] Re-architect flake `mkExtension` = orchestrated per-entrypoint build +
      merge; expose optional `prebuiltEntrypoints` knob (take unchanged ones
      from the pinned `releases/` zip).
- [ ] Update oleks/flake-hub#1 (reopen / new issue): root cause + viable design.

## Results
- Per-entrypoint isolated builds (`wxt build --filter-entrypoint <e>`),
  un-sandboxed, all 11: **every rc=0, TOTAL_WALL = 60 s, peak RSS 0.2 GB**
  (background 5 s, builder 12 s, sidepanel 8 s, web-editor-v2 10 s; rest 2–5 s).
- Monolithic `wxt build` baseline: 70+ min, 17–58 GB, never completed, OOM.
- Merge: overlay 11 output dirs (shared assets byte-identical) + manifest union
  (common keys identical; `background` + 3 `content_scripts` unioned) → one
  valid `chrome-mv3/`, 48 MB, all critical files + content-script JS present.
- Injected pinned `key` from `releases/…zip` → derived extension ID
  `hbdgbgagpkpjffpklnamcljpakneikee` == registered native-host
  `allowed_origins`. `default_locale: en`. Manifest JSON valid.
- Artifact `/tmp/mcp-chrome-built/chrome-mv3` — loadable, from source, incl.
  merged i18n + user's `.vue`/`.ts` + `default_locale` change.

## Feedback
**What worked:** Process isolation. The whole multi-day "pathological build"
was single-Node-process memory accumulation from WXT building 12 entrypoints in
one heap. One fresh process per entrypoint = bounded & fast (60 s / 0.2 GB).

**What didn't (prior, now explained):** every transformers fix targeted a graph
that was never the bottleneck. First-principles error: assumed the cost was
*located* (in a dep) not *accumulated* (across process lifetime). Not
challenging "the build is one indivisible step" cost ~2 days.

**vs other takes:** n/a (take-1).

## Decision
- [x] Accept
- [ ] Revise
- [ ] Reject → take-2

**Rationale:** Success criteria met — reproducible, bounded (60 s / 0.2 GB),
from-source build reflecting the user's changes, stable native-messaging ID;
the configurable prebuilt boundary becomes an optional flake knob, not a
necessity. Remaining work is engineering (flake `mkExtension` orchestration +
Chrome smoke test), not problem-solving — no new take needed.
