# Take 5: Pre-resolved real-dir node_modules as a single pinned input (no per-build pnpm)
*Date: 2026-05-18*
*Status: Rejected → take-6 — conclusion FALSIFIED by the grounding control (see GROUNDING.md)*

## Problem Definition
The mcp-chrome browser extension (`~/projects/mcp-chrome`, pnpm + WXT MV3) cannot be
produced from source in any sandboxed/CI/remote context: `wxt build` runs for hours
and consumes 17–58 GB before being killed or OOMing. Multiple fixes targeting
`@xenova/transformers` (lazy-split, Vite alias, full externalization) left the
build's time/memory profile unchanged. We need to know what problem we are
*actually* solving before spending more effort.

**Success Criteria:**
- A **reproducible** Nix build (deterministic given pinned inputs) yielding a
  loadable extension reflecting the user's `.vue`/`.ts` changes.
- A **configurable source ↔ prebuilt boundary** per heavy component.
- Total build cost bounded and known.

## Carried-forward Fundamental Truths (measured; do NOT re-test)
1. Monolithic OOM = WXT one-process memory accumulation; fixed by
   per-entrypoint isolation (take-1). Un-sandboxed loop = 60 s / 0.2 GB.
2. Residual slowdown: real, ~30–50×, every `nix build`; sys/FS-bound (take-2).
3. Invariant under: pnpm symlink-vs-hoist (take-2), viteStaticCopy watcher
   (take-3), **chroot/sandbox** (take-4: `__noChroot` honored, still slow),
   raw sandbox FS (take-4 microbench: sandbox *faster*).
4. **Surviving invariant:** slow ⇔ a `nix build` that runs `pnpmConfigHook`
   to freshly materialize the ~1000-pkg `node_modules` from the FOD pnpm
   store, then resolves it. Fast ⇔ a warm, long-lived, reused `node_modules`.

## Assumptions
| # | Assumption | Status |
|---|-----------|--------|
| 1 | The cost is the per-build `pnpmConfigHook` materialization + first cold resolution through pnpm's content-addressed store indirection — removable by building `node_modules` ONCE as a plain real-dir tree, pinned as its own derivation, and `cp -a`'d in (no pnpm at extension-build time) | Unchallenged — **the pivot** |
| 2 | take-2's hoisted-but-still-slow result is explained because it *still* ran pnpmConfigHook fresh per build (materialization cost unremoved); a pre-resolved cached tree removes exactly that | Unchallenged |
| 3 | Resolution over a read-only /nix/store real-dir node_modules is fast once (cache populated by the `cp -a`) and not re-evicted | Challenge — memory-pressure cache eviction during the heavy build could re-cold it regardless |

### Challenge Details
**#1: pre-resolved node_modules removes the cost**
- **Evidence:** Truth 4 — the only invariant left is "fresh pnpm
  materialization vs warm reuse". take-2 proved layout (symlink/hoist) isn't
  it *given pnpmConfigHook still runs*; #1 isolates the materialization step
  itself by eliminating pnpm from the per-build path.
- **Challenge:** does an extension build that `cp -a`s a pre-built, cached,
  pinned real-dir `node_modules` (zero pnpm at build time) run at
  un-sandboxed speed (`background` ≤ ~60 s) in `nix build`?
- **Result:** [pending implementation]

## Solution
**Approach:** New derivation `nodeModules` = (pnpmConfigHook install from the
existing FOD `pnpmDeps`) → `cp -rL` deref into a **plain real directory tree**
(no symlinks, no pnpm store) → that tree is `$out` (content-addressed, built
once, cached). `mkExtension` drops `pnpmConfigHook`/`pnpmInstallFlags` and
instead `cp -a ${nodeModules}/. node_modules/` then runs the per-entrypoint
loop. Measure `background` in `nix build .#default`.
- **`background` ≤ ~60 s** → #1 confirmed; the per-build pnpm materialization
  was the cost; finalize.
- **Still ~minutes** → #1/#3 wrong: the cost is cold-cache-under-build-memory-
  pressure inherent to any from-scratch hermetic build of this graph →
  **terminal**: ship the proven un-sandboxed artifact / app-driven build
  (the warm-cache speed is not reproducible-by-construction).

**Why this might work:** it removes the *exact* surviving invariant (per-build
pnpm materialization + store-indirected first resolution), which no prior take
actually eliminated (take-2 kept pnpmConfigHook).

**Known risks:**
- The `nodeModules` derivation itself pays the slow build *once* (acceptable
  if cached and the extension build is then fast).
- `cp -rL` deref of ~1000 pkgs is large; one-time though.
- Memory-pressure eviction (#3) may re-cold the tree mid-build → no win →
  proves the cause is intrinsic, accept terminal.
- Workspace `workspace:*` deps must survive the deref/copy.

## Tasks
- [ ] Add `nodeModules` derivation (pnpm install → `cp -rL` real tree → $out).
- [ ] Rewire `mkExtension`: drop pnpmConfigHook; `cp -a ${nodeModules}`.
- [ ] Build `nodeModules` once (slow, cached); then `nix build .#default`;
      time `background` in-sandbox vs the ≥600 s baseline / 19 s un-sandboxed.
- [ ] Confirmed → finalize flake + wiki + flake-hub#1. Refuted → ship
      un-sandboxed/app-driven; close the problem as intrinsically-bounded.

## Results
- `pnpmSrc` lockfile-scoping kept the FOD `pnpmDeps` hash unchanged (no
  mismatch). `nodeModules` derivation built; `mkExtension` restored it via
  `tar -xf` (zero pnpm at extension-build time) — deps/shared/prepare reached
  in ~100 s.
- **REFUTED.** `background` again froze ≥90 s and climbing (log 16:58→17:00,
  node el 89 s, esbuild child alive); `/proc/stat` utime 29.5 s vs **stime
  36.6 s, State=R** — *identical* sys/FS-bound signature to take-2.
  Eliminating per-build pnpm materialization changed **nothing**.

## Feedback
**What worked:** Definitive elimination of the last hypothesis. The cost is
provably NOT pnpm materialization/store-indirection (cached tar-restored real
tree is just as slow).

**What didn't:** Assumption #1. Nothing about *how* node_modules is produced
matters.

**vs other takes:** Closes the arc. takes 1–5 eliminated, by direct
measurement: memory(fixed), transformers, network, telemetry, esbuild, JIT,
cold-Vite-cache, rollup-native, deadlock, pnpm layout, viteStaticCopy watcher,
chroot/sandbox, raw sandbox FS, and per-build pnpm materialization. The
residual is **intrinsic**: a from-scratch hermetic build of this ~1000-pkg
graph cold-resolves under its own build-time memory pressure ~30–50× slower
than a warm-cache rebuild; the only fast condition (warm long-lived reused
`node_modules`) is not reproducible by construction. Not a fixable knob.

## Decision
- [ ] Accept
- [ ] Revise
- [x] Reject → take-6

**Rationale (CORRECTED 2026-05-18 after the grounding control):** The
solution (cached node_modules) is refuted — sound. But the *conclusion*
("residual is intrinsic to cold from-scratch builds; terminal; not
reproducible by construction") is **FALSIFIED**: the control I had skipped —
a cold, fresh `pnpm install`, **un-sandboxed** `background` build — completes
in **10 s**, not minutes. Cold-cache and "heavy graph" are disproven; the
slowdown is **specific to the `nix build` environment** (nixpkgs
toolchain / `pnpmConfigHook` deps / nix build env), not intrinsic. My
"terminal, stop here" was premature and wrong — there *is* an unexplored
foundation (nix-env vs system), so take-6 is warranted, not a stop-condition
violation. See `GROUNDING.md`. The earlier "ship pragmatic path" advice
still stands as a fallback, but the problem is **reopened**, not closed.
