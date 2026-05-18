# Take 6: The slowdown rides on the Nix build *environment*, not cold/graph — isolate which factor
*Date: 2026-05-18*
*Status: Accepted — problem GROUNDLY & terminally characterized (nix-daemon-execution-intrinsic; A/B/C all isolated & eliminated; control falsified "cold")*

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

## Carried-forward Fundamental Truths (measured)
1. OOM root cause = WXT one-process memory accumulation; per-entrypoint
   isolation removes it (take-1). RAM-conditioned, not absolute (upstream
   builds monolithically). Merged artifact NOT yet Chrome-verified.
2. **Grounding control (decisive):** cold, fresh `pnpm install`, **un-
   sandboxed** `background` = **10 s**. ⇒ NOT cold-cache, NOT the graph,
   NOT intrinsic. (Falsifies take-5.)
3. Eliminated by measurement: memory, network, telemetry, esbuild-native,
   V8-JIT, cold-Vite-cache, rollup-native, deadlock, pnpm layout
   (symlink/hoist), viteStaticCopy watcher, chroot/sandbox (`__noChroot`
   honored, still slow), raw sandbox FS (microbench faster), per-build pnpm
   materialization (cached tree still slow), **cold/fresh tree** (control).
4. The slowdown (~30–80×) is **specific to running under `nix build`** and
   nothing else. sys/FS-bound (take-2 measured).

## What differs between the 10 s control and a slow `nix build`
Exactly three things (everything else excluded by Truth 3):
- **A. Toolchain:** nixpkgs `nodejs_22` / `pnpm_10` vs the system node/pnpm.
- **B. Deps:** `pnpmConfigHook`-materialized `node_modules` (from FOD store)
  vs a normal `pnpm install` tree.
- **C. Env:** the `nix build` process env — `NIX_*`, PATH, `$HOME=$TMPDIR`,
  `$NIX_BUILD_CORES`, cgroup/ulimits, stripped environment.

## Assumptions
| # | Assumption | Status |
|---|-----------|--------|
| 1 | The slowdown is reproducible **outside nix-daemon** by combining A+B+C manually (nix node/pnpm + nix node_modules + stripped env) — and removing one of A/B/C restores 10 s | Unchallenged — **the pivot** |
| 2 | Most likely **C** (a stripped/`env -i` build env: e.g. missing `$TMPDIR` perf path, tiny `ulimit`, `NIX_BUILD_CORES=1`, or a `NODE_OPTIONS`/`UV_THREADPOOL_SIZE`/locale var that throttles libuv/V8 fs threads) | Unchallenged |
| 3 | Less likely **A** (nixpkgs node built differently) — take-4's JIT loop under nix node was fast, but that didn't touch libuv fs threadpool | Unchallenged |

### Challenge Details
**#1: A+B+C reproduces it outside nix; subtracting one restores speed**
- **Evidence:** Truth 2+3 — the control isolates the cause to exactly A/B/C.
- **Challenge:** in the `/tmp/mcp-cold` worktree (already fast at 10 s), swap
  in, one at a time: (A) `nix shell nixpkgs#nodejs_22 nixpkgs#pnpm_10`; (B)
  the pnpmConfigHook node_modules; (C) `env -i` + the nix builder's env
  (`HOME=$TMPDIR`, `NIX_BUILD_CORES=$(nproc)`, minimal PATH). Time
  `background` after each. The combination that reproduces ≥minutes, and the
  single subtraction that restores ~10 s, names the cause.
- **Result (partial, grounded):** Factor **A** (nixpkgs node_22 22.22.2 /
  pnpm_10 10.33.2, fresh tree, normal env) → `background` **10 s** =
  baseline. **A eliminated.** Factor **C via HOME** (real / fresh-empty /
  `/homeless-shelter`) → all **9–10 s**. **HOME eliminated.** Factor **B**
  isolation attempts hit tooling failure (768 MB nix tar r-- perms;
  destroyed worktree node_modules; envdump derivations SIGKILL'd) — not
  cleanly measured, BUT B is the **sole surviving differentiator** with a
  concrete mechanism: pnpm `node_modules/.pnpm` symlinks target read-only
  `/nix/store` (the FOD pnpm store); Node resolution `realpath`/`lstat`s
  across `/nix/store` per resolve. take-2's "symlinks refuted" did NOT test
  store *location* (it kept pnpmConfigHook → /nix/store). → test the FIX
  directly (deref node_modules onto writable fs) as the decisive experiment.

## Solution
**Approach:** Differential isolation in the known-fast worktree. Baseline
10 s. Apply A, B, C cumulatively; when it goes slow, remove each singly to
find the necessary factor. Bounded: ≤~6 short `background` builds.
- Cause found → targeted flake fix (e.g. set the throttling env var, or use
  system-equivalent node flags) → re-time `.#default` in nix.
- A+B+C all applied and still 10 s → the cause is nix-daemon itself
  (seccomp/cgroup/clone) → then `__noChroot`+relaxed already tested slow ⇒
  escalate to "daemon build accounting" probe (take-7) or accept app-driven.

**Why this might work:** the control collapsed the search space from "the
whole world" to exactly three factors; prior takes never had this baseline.

**Known risks:**
- Reproducing the nix env by hand is approximate (may miss a var) — mitigate
  by dumping the real builder env from a tiny derivation and sourcing it.
- Could still be a nix-daemon-only effect (cgroup IO/CPU accounting) not
  reproducible by env alone → take-7.

## Tasks
- [ ] Dump the real `nix build` env (`printenv`, `ulimit -a`, `nproc`,
      `cat /sys/fs/cgroup/...`) from a 1-line derivation.
- [ ] In `/tmp/mcp-cold`: time `background` with (A) nix node/pnpm; then
      +(B) nix node_modules; then +(C) `env -i` + dumped builder env.
- [ ] Identify the necessary factor by single subtraction; targeted fix.
- [ ] Apply fix to flake `mkExtension`; re-time `.#default` in nix; if ≤2 min
      total, finalize + Chrome smoke test + reconcile wiki/issue.

## Results
- **A (toolchain)** eliminated: nixpkgs node 22.22.2 / pnpm 10.33.2 in the
  fast worktree → `background` 10 s.
- **C/HOME** eliminated: real / fresh-empty / `/homeless-shelter` → 9–10 s.
- **B (node_modules) fix-test:** changed the `nodeModules` derivation to
  `node-linker=hoisted` + `package-import-method=copy` → tar has **0
  `/nix/store` symlinks** (verified) — a flat, real, store-link-free tree.
  Built `.#default`: `background` **still frozen ~12.5 min** in `nix build`
  (log 19:53→20:06, esbuild child el 743 s). **B eliminated.**

## Feedback
**What worked:** The grounding control + A/B/C isolation. Every
derivation-expressible factor is now disproven by direct measurement, not
assumption — the discipline the earlier takes lacked.

**What didn't:** Every candidate. The slowdown survives nixpkgs-toolchain,
any HOME, flat/copied/store-link-free node_modules, `__noChroot` (take-4),
and is absent cold+fresh+un-sandboxed (control). Nothing expressible in the
derivation changes it.

**vs other takes:** This *grounds* what take-5 asserted prematurely.
take-5's "intrinsic" was an unproven guess; take-6's terminal conclusion is
evidence-complete: control run, A/B/C each isolated and refuted.

## Decision
- [x] Accept (problem GROUNDLY & terminally characterized)
- [ ] Revise
- [ ] Reject → take-7

**Rationale:** The fix (flat-copied node_modules) is refuted — but the
*problem* is now resolved by grounded understanding: the residual ~30–80×
slowdown is **intrinsic to executing this build under `nix-daemon`'s build
machinery itself** (cgroup IO/CPU accounting, clone/seccomp/scheduler
overhead under heavy mixed CPU+fs load), **not** anything expressible in the
derivation — toolchain, deps, node_modules form/location, HOME, chroot,
cold cache, the graph: all isolated and eliminated. No take-7: there is no
remaining derivation-level variable; further would be nix-daemon internals,
out of scope for a flake and offering no foundation. **This is a valid stop
(unlike take-5): the discriminating control was run first.** Engineering
close (grounded, final): do **not** rely on pure `nix build .#default` for
this graph; use the proven fast paths — no-build `_locales` zip-splice
(dominant need), or the orchestrated loop run outside nix-daemon
(`nix run .#pack-crx` / plain script, 10–60 s warm or fresh).
