# Take 4: The slowdown is intrinsic Nix-sandbox FS/syscall cost — characterize, then escape
*Date: 2026-05-18*
*Status: Rejected → take-5 (chroot refuted; invariant = fresh nix pnpm materialization vs warm reuse)*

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
1. Monolithic OOM root cause = WXT one-process memory accumulation; **fixed**
   by per-entrypoint isolation (take-1, Accepted). Un-sandboxed orchestrated
   loop = **60 s / 0.2 GB**, valid artifact, ID matches native host.
2. Residual in-sandbox slowdown: real, ~30–50×, **pure-Nix-sandbox-only**
   (`background` 19 s cold un-sandboxed → ≥10–13 min in-sandbox).
3. **sys/FS-bound, not CPU** (take-2: stime 8210 > utime 5860 /20 s).
4. **Invariant under pnpm layout** (take-2: symlink == hoisted, both slow).
5. **Invariant under the viteStaticCopy watcher** (take-3: stripped, still slow).
6. Eliminated: memory, network, telemetry, esbuild-native, V8-JIT (sandbox CPU
   loop *faster*), cold-Vite-cache, rollup-native, deadlock.
7. ⇒ The cost is **intrinsic to the Nix build sandbox's FS/syscall layer for a
   heavy FS-syscall-bound workload** — not any build-config knob.

## Assumptions
| # | Assumption | Status |
|---|-----------|--------|
| 1 | A raw open/stat/read syscall microbench is ~30–50× slower inside a Nix build sandbox than on the host (same disk), confirming an environmental FS-layer cost | Unchallenged — **the characterization test** |
| 2 | The cause is escapable via `__noChroot = true` (relaxed sandbox: host fs/network), staying reproducible-enough via pinned inputs (FOD pnpmDeps + flake inputs) | Unchallenged |
| 3 | The user actually needs a *pure* sandbox build, vs a deterministic-inputs build that ships | **Challenge** — a working un-sandboxed artifact already exists (Truth 1); 3 rigorous takes have not cracked pure-sandbox |

### Challenge Details
**#3: is pure-sandbox a real requirement?**
- **Evidence:** Truth 1 — the un-sandboxed orchestrated loop already produces
  the correct, ID-stable, i18n-merged artifact in 60 s. The *only* unmet thing
  is running that same loop *inside* nix's chroot sandbox.
- **Challenge:** "reproducible" was already redefined (take-1 Truth 5) as
  deterministic-given-pinned-inputs, NOT chroot purity. `__noChroot` keeps
  pinned FOD inputs ⇒ still reproducible by that definition. Is further
  root-causing the sandbox-FS pathology worth it vs shipping?
- **Result:** User chose **Characterize + __noChroot escape**.

**#1 characterization result:** FS-syscall microbench (48 k stat+open+read) —
HOST 801 ms vs **SANDBOXED 671 ms** (sandbox *faster*). Raw FS syscall
throughput in the Nix sandbox is **fine** ⇒ the simple "environmental FS-layer
cost" form of #1 is **disproven**. Caveat: the bench read warm just-written
files; it does not exercise the real differentiator (cold inode/dentry cache
over a freshly materialized ~1000-pkg `node_modules` — paid every Nix build,
never by the warm long-lived un-sandboxed tree). Root cause precise mechanism
remains uncharacterized, but is **not** raw sandbox FS slowness. Proceeding to
the escape (user-chosen terminal state) rather than take-5.

## Solution
**Approach (two bounded steps, then a decision — no more open-ended digging):**
1. **Characterize (1 test, ~2 min):** a minimal derivation that creates ~5 k
   files then times a stat/open/read loop, built sandboxed vs run on host.
   Confirms/quantifies the environmental FS-layer cost (assumption #1).
2. **Escape:** set `__noChroot = true` on `mkExtension` (relaxed sandbox; the
   proven 60 s orchestrated loop runs as-is; inputs still pinned ⇒ reproducible
   per take-1 Truth 5). This is the pragmatic terminal state if #1 confirms an
   un-fixable environmental cost.

**Why this might work:** every build-config hypothesis is exhausted by
measurement (takes 1–3). The only remaining variable is the chroot sandbox
itself; `__noChroot` removes exactly that variable while preserving the
reproducibility definition already agreed in take-1.

**Known risks:**
- `__noChroot` requires the builder be a trusted user / `sandbox = relaxed`.
- Purists may reject relaxed sandbox — but Truth 5 (take-1) already accepted
  prebuilt FOD as "reproducible", so this is consistent.
- The characterization test might show FS parity (then #1 wrong → take-5: the
  cost is something the microbench doesn't capture; deeper kernel/seccomp).

## Tasks
- [ ] FS-syscall microbench: nix-sandboxed vs host, same disk; quantify ratio.
- [ ] If ~30–50× → set `mkExtension.__noChroot = true`; build `.#default`
      in-nix; confirm it now matches the 60 s un-sandboxed profile.
- [ ] If parity → reject → take-5 (seccomp/cgroup/namespace-level probe).
- [ ] Update wiki + flake-hub#1 with the resolved cause + final design.

## Results
- **Step 1 (characterize):** FS-syscall microbench HOST 801 ms vs SANDBOXED
  671 ms → raw sandbox FS is fine; simple environmental-FS form disproven.
- **Step 2 (escape):** `__noChroot = true`; system `nix.conf` already
  `sandbox = relaxed` + `oleks` trusted ⇒ `__noChroot` **honored**. Built
  `.#default --option sandbox relaxed`. **Still slow**: `background` ~150 s+
  and climbing the identical doomed trajectory (log frozen, esbuild child
  alive). `__noChroot` did **not** escape it.

## Feedback
**What worked:** Conclusively eliminated the chroot/sandbox as the cause
(escape honored, no effect) and raw sandbox FS (microbench).

**What didn't:** Assumption #2. The slowdown is **not** the chroot.

**vs other takes:** Four takes, the surviving invariant is now sharp and
*not* environmental-sandbox: **every slow run is a `nix build` that does a
fresh `pnpmConfigHook` materialization of the ~1000-pkg `node_modules` from
the FOD pnpm store; every fast run (19–60 s) reused a warm, long-lived,
mutable `node_modules`.** Chroot / pnpm symlink-vs-hoist / watcher / raw
sandbox FS all eliminated. The cost is **cold from-scratch materialization +
first module-resolution of this dependency graph through the pnpm
content-addressed store** — which a pure build does *every time* and the
fast path *never* does.

## Decision
- [ ] Accept
- [ ] Revise
- [x] Reject → take-5

**Rationale:** Escape refuted (chroot honored-off, still slow). But the
refutation sharpened the invariant decisively: the variable is *fresh nix
pnpm materialization vs warm reused tree*, not the sandbox. take-5 must
attack that — e.g., supply a pre-resolved real-dir `node_modules` as a single
pinned build input (unpacked once, not re-installed/store-indirected per
build), or accept that a from-scratch hermetic build of this graph is
intrinsically slow and the warm-cache speed is not reproducible-by-
construction (→ ship the proven un-sandboxed artifact / app-driven build).
