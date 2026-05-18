# Take 3: The FS storm is chokidar polling (viteStaticCopy `watch` + no inotify in sandbox)
*Date: 2026-05-18*
*Status: Rejected → take-4 (watcher refuted; survivor = intrinsic sandbox-fs cost)*

## Problem Definition
The mcp-chrome browser extension (`~/projects/mcp-chrome`, pnpm + WXT MV3) cannot be
produced from source in any sandboxed/CI/remote context: `wxt build` runs for hours
and consumes 17–58 GB before being killed or OOMing. Multiple fixes targeting
`@xenova/transformers` (lazy-split, Vite alias, full externalization) left the
build's time/memory profile unchanged. We need to know what problem we are
*actually* solving before spending more effort.

**Success Criteria:**
- A **reproducible** Nix build (deterministic given pinned inputs) that yields a
  loadable extension reflecting the user's `.vue`/`.ts` changes.
- A **configurable source ↔ prebuilt boundary** per heavy component.
- Total build cost bounded and known.

## Carried-forward Fundamental Truths (measured, do NOT re-test)
1. Monolithic OOM root cause = WXT one-process memory accumulation; **fixed**
   by per-entrypoint isolation (take-1, Accepted).
2. Residual in-sandbox slowdown is **real, ~30–50×, pure-Nix-sandbox-only**,
   `background` 19 s cold un-sandboxed → ≥10 min in-sandbox.
3. It is **sys/FS-bound, not CPU compute** (take-2: stime 8210 ms > utime
   5860 ms /20 s).
4. It is **layout-independent**: pnpm symlink-farm vs fully hoisted
   `node_modules` are *equally* slow in-sandbox (take-2 refuted symlinks).
5. Eliminated earlier: memory, network, telemetry, esbuild-native, V8-JIT
   (sandbox CPU loop faster), cold-Vite-cache, rollup-native, deadlock,
   ptrace-introspection (blocked by sandbox).

## Assumptions
| # | Assumption | Status |
|---|-----------|--------|
| 1 | The FS storm is generic `node_modules`-scale cold metadata under the sandbox fs | Unchallenged (weak/generic) |
| 2 | **`vite-plugin-static-copy` is configured with `watch: {}` ENABLED even in build mode; its chokidar watcher falls back to busy *polling* because the Nix sandbox restricts inotify → a stat-storm over `workers/*` (32 MB onnx wasm) + globs. Un-sandboxed inotify works → instant.** | Unchallenged — **the pivot** |
| 3 | The `watch` in `viteStaticCopy` is pointless for a one-shot `wxt build` and can be removed with zero behavioural change | Unchallenged |
| 4 | The Nix build sandbox restricts/!works inotify (so chokidar polls) | Unchallenged |

### Challenge Details
**#2: chokidar-polling stat-storm from viteStaticCopy `watch`**
- **Evidence:** `wxt.config.ts` `viteStaticCopy({ targets:[…workers/*…(32MB onnx)…], hook:'writeBundle', watch:{} as any })` — `watch` is explicitly enabled. Fits *every* surviving fact: sys/FS-bound (#3), layout-independent (#4), sandbox-only (inotify restricted in the Nix sandbox → chokidar `usePolling` stat loop), un-sandboxed fast (inotify works), per-entrypoint (plugin runs each build).
- **Challenge:** does removing `watch` from `viteStaticCopy` (or disabling chokidar polling) collapse the in-sandbox time?
- **Result:** [pending the postPatch + re-time test]

## Solution
**Approach:** Cheap, decisive `postPatch` in flake `mkExtension`:
`substituteInPlace app/chrome-extension/wxt.config.ts` to drop the `watch`
option from the `viteStaticCopy(...)` call (build-mode only; no behaviour
change for a one-shot build). Rebuild `.#default`, time one in-sandbox
entrypoint vs the ≥10 min baseline.
- **Collapses to ~tens of s** → #2 confirmed; bake the postPatch in, done.
- **Still slow** → #2 wrong; fall to #1 (node_modules-scale / sandbox-fs
  metadata) → test raw FS metadata throughput in-sandbox vs out; consider
  build-dir on tmpfs, dependency pruning, or `__noChroot`.

**Why this might work:** chokidar-without-inotify→polling is a notorious
sandbox/container pathology with exactly this signature (sys-bound,
layout-independent, environment-gated). It is the one config in
`wxt.config.ts` that does filesystem watching, over the largest assets.

**Known risks:**
- WXT/Vite may re-enable a watcher regardless of the plugin option.
- `CHOKIDAR_USEPOLLING` / inotify may not be the mechanism (then #1).
- Removing `watch` must not change which files land in the bundle (it
  shouldn't — `hook:'writeBundle'` does the copy; `watch` only re-copies on
  change, irrelevant to a one-shot build).

## Tasks
- [ ] postPatch: strip `watch:` from the `viteStaticCopy` call in wxt.config.ts.
- [ ] Rebuild `.#default`; time `background` in-sandbox (baseline ≥600 s;
      target ≤60 s).
- [ ] If fixed: keep postPatch, run full `.#default`, verify merged artifact.
- [ ] If not: raw FS-metadata microbench in nix sandbox vs host; pivot to #1.

## Results
- postPatch (perl strip of the `viteStaticCopy` `watch` block) **applied and
  verified**: 0 `watch:` occurrences in the patched config; the build-guard
  (`exit 1` if not stripped) did not fire; FOD `pnpmDeps` hash unchanged.
- **NOT fixed.** With `watch` definitively removed, `background` *still* hung
  ~13 min in-sandbox (log frozen 14:19→14:32; node el 776 s, esbuild child
  774 s) vs 19 s cold un-sandboxed.

## Feedback
**What worked:** Clean elimination — the chokidar/watch hypothesis is dead;
the patch provably took effect and changed nothing.

**What didn't:** Assumption #2. The slowdown is independent of the
`viteStaticCopy` watcher too.

**vs other takes:** Three takes, three clean eliminations. The slowdown is now
proven invariant under: pnpm layout (take-2), and the static-copy watcher
(take-3). Combined with take-2's sys/FS-bound measurement, the survivor is:
*intrinsic Nix-build-sandbox filesystem/syscall cost for this heavy
FS-syscall-bound build* — environmental, not a build-config knob.

## Decision
- [ ] Accept
- [ ] Revise
- [x] Reject → take-4

**Rationale:** Hypothesis refuted by direct measurement; the patch is proven
inert. Per the accumulated invariants, build-config-level fixes are the wrong
class entirely — take-4 must treat the sandbox FS layer itself (characterize
it, then either escape it via `__noChroot`/relaxed sandbox, or accept the
proven un-sandboxed orchestrated build as the deliverable).
