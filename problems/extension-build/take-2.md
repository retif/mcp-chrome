# Take 2: The sandbox-only slowdown is I/O (module resolution), not CPU
*Date: 2026-05-18*
*Status: Rejected → take-3 (FS-bound confirmed; symlink-layout lever refuted)*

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
- Total build cost bounded and known for the chosen boundary.

## Carried forward from take-1 (Accepted)
- ROOT CAUSE of the monolithic OOM = WXT building all entrypoints in ONE Node
  process; **fixed** by per-entrypoint isolation (1–6 s, 0.2 GB each;
  un-sandboxed loop+merge = 60 s). Flake `mkExtension` implements it.
- Residual, unsolved: the same per-entrypoint build is **19 s cold
  un-sandboxed** but **8–15 min, State=R** for ONE entrypoint *inside the pure
  Nix build sandbox*.
- Already disproven by direct measurement (do NOT re-test): memory blowup,
  network stall, WXT telemetry, esbuild-native-unrunnable, V8-JIT-blocked
  (sandbox CPU loop *faster*), cold-Vite-cache, rollup-native→WASM, deadlock.

## Assumptions
| # | Assumption | Status |
|---|-----------|--------|
| 1 | take-1's conclusion "State=R ⇒ CPU-bound computation" is correct | **Invalidated** — measured sys(8210ms) > user(5860ms)/20s |
| 2 | The Nix sandbox itself slows execution | Invalidated (carried: JIT/CPU loop full speed in sandbox) |
| 3 | The slowdown is filesystem/module-resolution: pnpm's symlink-farm `node_modules` materialized in the sandbox → stat/openat/readlink storm; a pure-CPU loop never exercises this | Supported (sys-bound confirmed); cause-test = hoisted node_modules |
| 4 | `pnpmInstallFlags=--ignore-scripts` + `pnpmConfigHook` layout differs from the user's long-lived dev `node_modules` and was never isolated as a variable | Unchallenged |
| 5 | The fix is a real-path / hoisted `node_modules` (no symlink farm) — `nodeLinker=hoisted` or copy-deps | Unchallenged |

### Challenge Details
**#1: State=R ⇒ CPU compute (take-1's belief)**
- **Evidence (take-1):** `ps` State=R, wchan=0, all threads runnable, empty
  `/proc/syscall` snapshot → concluded "burning CPU".
- **Challenge:** A process doing *millions of fast syscalls* (stat/openat/
  readlink for module resolution) is also overwhelmingly State=R with high
  **stime**, and a point-in-time `/proc/syscall` often catches it between
  syscalls. The JIT test was pure userspace arithmetic — **zero filesystem** —
  so it could never detect an FS-resolution slowdown. take-1 never split
  user vs sys time, never counted syscalls.
- **Result:** **INVALIDATED.** Measured on the hung in-sandbox `background`
  node (pid 497619, el ~1180 s): over 20 s wall, `utime`=+5860 ms,
  `stime`=+8210 ms → **sys > user, kernel/syscall-bound, not CPU compute**.
  take-1's "burning CPU" reading was wrong (point-in-time `/proc/syscall`
  snapshot + State=R misled it). `strace`/`/proc/PID/syscall`/`/fd` are all
  blocked by the sandbox ptrace barrier (`PTRACE_SEIZE: Operation not
  permitted`) — only `/proc/PID/stat` is readable, which is why the exact
  syscall histogram is unobtainable; the user/sys split is the proof. #3
  (FS/module-resolution) is now the working cause; confirmation = the fix-test.

## Fundamental Truths
[Carried] Memory/network/JIT/esbuild/rollup-native/cache/deadlock are NOT the
cause (take-1, measured). The slowdown is real, ~30–50×, pure-Nix-sandbox-only,
and the process is not *sleeping* (not blocked) — it is on-CPU. **What kind of
on-CPU work (userspace compute vs syscall/FS) is the open question take-2 must
answer with a user/sys split + syscall profile.**

## Solution
**Approach:** Resolve assumption #1 with the one measurement take-1 skipped:
during the in-sandbox hang, sample `/proc/PID/stat` utime vs stime over an
interval, and `strace -fc -p PID` for ~15 s (syscall count + time histogram).
- **stime-dominant + millions of `newfstatat`/`openat`/`readlink`** → it's
  pnpm symlink-farm module resolution on the sandbox store (#3 confirmed) →
  fix = hoisted/real-path `node_modules` in the derivation (`nodeLinker` or
  copy deps off the symlinked store before build).
- **utime-dominant, few syscalls** → genuinely CPU; #3 wrong, reopen.
Then implement the indicated fix and re-measure one in-sandbox entrypoint.

**Why this might work:** every eliminated hypothesis was about *blocking* or
*compute*; the untested seam is *filesystem metadata cost of pnpm's symlink
node_modules under the Nix store*, which is exactly the kind of thing a pure
arithmetic benchmark hides and a real module-resolution-heavy bundler exposes.

**Known risks:**
- `nodeLinker=hoisted` can change resolution semantics / break the build.
- The FOD `pnpmDeps` hash may change if the linker strategy changes.
- Could be neither (then a deeper sandbox-fs interaction; reopen take-3).

## Tasks
- [ ] In-sandbox: at the hang, capture `/proc/PID/stat` utime/stime delta over
      ~20 s + `strace -fc -p PID` (15 s) on the real build node (comm==node,
      self-match-proof).
- [ ] Classify: sys/FS-bound vs user/compute-bound; update assumption #1/#3.
- [ ] If FS-bound: rebuild deps hoisted/real-path; re-time one entrypoint
      in-sandbox; quantify speedup.
- [ ] If confirmed: bake the fix into flake `mkExtension`; full `.#default`.

## Results
- **Classification (the take-1 measurement gap, now closed):** in-sandbox hung
  `background`, 20 s sample → utime +5860 ms vs **stime +8210 ms** ⇒
  **sys/FS-bound, NOT CPU compute.** take-1 assumption #1 invalidated. (strace
  /`/proc/PID/syscall`/`/fd` all blocked by sandbox ptrace barrier — only
  `/proc/PID/stat` readable; user/sys split is the proof.)
- **Fix-test (hoisted node_modules):** `env.npm_config_node_linker="hoisted"`
  **took effect** (build log shows a flat ~1000-pkg `node_modules`, no `.pnpm`
  symlink farm) and **did NOT change the FOD `pnpmDeps` hash** (no mismatch).
- **Outcome: NOT fixed.** With a fully hoisted/real-path `node_modules`,
  `background` *still* hangs ≥10 min in-sandbox (log frozen 14:02→14:12,
  esbuild child el 609 s) vs 19 s cold un-sandboxed. Symlink layout was **not**
  the cause.

## Feedback
**What worked:** The user/sys split decisively killed take-1's "CPU compute"
misread — the slowdown is genuinely syscall/FS-bound (robust, carry forward).

**What didn't:** The *specific lever* (symlink-farm → hoist). Hoisted is just
as slow ⇒ it's not pnpm's symlink resolution. The FS cost is something else
at `node_modules` *scale* (≈1000 packages — the entire monorepo dev tree:
jest, sharp, better-sqlite3, onnxruntime, playwright-ish, etc.) being walked
by Vite/rollup resolution under the Nix sandbox filesystem, layout-independent.

**vs other takes:** take-1 fixed the real memory root cause (orchestration);
take-2 correctly re-classified the residual as FS-bound but picked the wrong
FS lever. take-3 must attack node_modules *scale* / the sandbox fs itself,
not the link strategy.

## Decision
- [ ] Accept
- [ ] Revise
- [x] Reject → take-3

**Rationale:** Direction (FS/syscall-bound) is validated by measurement and
carries forward as a Fundamental Truth. The take-2 *solution* (hoist the
symlink farm) is empirically refuted — hoisted node_modules is equally slow
in-sandbox. Wrong lever, not wrong diagnosis layer → new take, not a revise.
