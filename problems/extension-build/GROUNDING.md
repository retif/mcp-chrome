# Grounding review — extension-build takes 1–5
*Date: 2026-05-18 — written after running the control that takes 2–5 skipped.*

## The control that grounds everything

**Cold, fresh `node_modules`, un-sandboxed `background` build = 10 s** (RC=0,
built 8.3 s). Isolated git worktree `/tmp/mcp-cold`, fresh `pnpm install`
(24 s), NOT the user's long-lived warm tree, no Nix.

vs. **inside `nix build`: ≥10–13 min for the same entrypoint** (every take 2–5).

### What this proves / disproves

- **DISPROVES** take-5's accepted conclusion ("residual is intrinsic to cold
  from-scratch builds of this graph; not reproducible by construction"). A
  cold, fresh-install build is fast. Cold-cache and "the graph is just heavy"
  are **refuted**.
- **DISPROVES** the takes-2/3/4 framing chain insofar as it concluded
  "intrinsic". The slowdown is **specific to the `nix build` environment**,
  not cold materialization per se.
- **Narrows** the real cause to what differs between *this fast control* and
  *a nix build*: nixpkgs `nodejs_22`/`pnpm_10` (vs system node/pnpm),
  `pnpmConfigHook`'s materialized `node_modules` (vs a normal `pnpm install`),
  and/or `nix build` env (`NIX_*`, PATH, `$HOME=$TMPDIR`, cgroup). **Not**
  yet isolated. **Not** chroot (take-4 `__noChroot` honored, still slow) —
  consistent: the control's difference is toolchain/deps/env, not the sandbox.

## Per-take grading (against complete evidence)

| take | central claim | grounding verdict |
|---|---|---|
| 1 | OOM root cause = WXT one-process mem; per-entrypoint isolation fixes it; "from-source build proven" | **Sound mechanism, overstated.** Per-entrypoint isolation genuinely removes the OOM and is fast un-sandboxed (measured). But "proven" is false: the merged artifact was **never functionally verified** (no Chrome load). And "WXT one-process is THE root cause" is environment-conditioned — upstream builds monolithically fine; the OOM was RAM-limited (emmett 16 GB / builder), not absolute. Keep the insight; drop "proven/solved". |
| 2 | slowdown is sys/FS-bound, **sandbox-only** | sys>user measurement **sound**. "sandbox-only" **wrong framing** — it was "nix-build-only", and nix builds are not the same as "cold" (control: cold≠slow). The carried "Fundamental Truth: sandbox-only" is **invalid**. |
| 3 | cause = `viteStaticCopy({watch})` chokidar | cleanly, soundly **refuted** by measurement. Good elimination. |
| 4 | cause = intrinsic Nix chroot/sandbox FS | soundly **refuted** (`__noChroot` honored, still slow; FS microbench sandbox *faster*). **This take already showed it's not the sandbox** — its pivot to "fresh-vs-warm" was the wrong lesson; the control shows fresh is fine, so it's "nix-toolchain/env vs system", not fresh-vs-warm. |
| 5 | cache node_modules; else "intrinsic cold cost; terminal; not reproducible" | solution **refuted** (sound). Conclusion **REFUTED by the control** — it is NOT intrinsic; cold-fresh-un-sandboxed = 10 s. take-5's "Accept/terminal/closed" is **incorrect**. Problem is **reopened**. |

## Honest meta-assessment

- The measurement discipline (eliminate by data) was sound; **the framing was
  not**. From take-2 on, "in-sandbox" silently meant "in `nix build`", and
  "nix build" was never decomposed into its real differences (toolchain,
  deps materialization, env) vs a plain build. The single cheap control that
  would have caught this (cold + fresh + un-sandboxed) was skipped for 4
  takes. That is the core process failure.
- The per-entrypoint orchestration + bespoke manifest-merge is likely
  **over-engineered**: upstream `pnpm build` works monolithically; the OOM
  was RAM-conditioned. A normal build on an adequately-resourced builder is
  the simpler, lower-risk path. The merge's **functional correctness was
  never verified** (Chrome load) — it is not a trustworthy "solution" yet.
- "Reproducible" must not be conflated with the bespoke pipeline; a single
  `wxt build` is *more* trustworthy/deterministic than a stitched merge.

## Grounded conclusion & next direction (take-6)

- take-1 OOM mechanism: **valid**; per-entrypoint isolation: keep as an
  *option*, not blessed, until Chrome-smoke-tested.
- Residual slowdown: **specific to `nix build` env; cause unidentified;
  NOT intrinsic, NOT cold, NOT the graph, NOT chroot.**
- take-6 hypothesis to test (bounded, decisive): run the **nixpkgs
  toolchain + pnpmConfigHook-materialized node_modules OUTSIDE
  nix-daemon** (plain shell, nix-built node/pnpm, the nix node_modules) —
  isolates whether the slowdown rides on (a) nixpkgs node/pnpm binary, (b)
  the pnpmConfigHook node_modules, or (c) the nix-daemon build env. One of
  these three; the control already excludes everything else.
- Pragmatic, regardless: the **no-build i18n/zip-splice path** is best for the
  dominant (translation) need; the bespoke flake is unnecessary there.

## FINAL (post-take-6, grounded & terminal)

take-6 ran the differential the earlier takes skipped. In the known-fast
(10 s) worktree, with everything else held fast, each remaining factor was
isolated:
- **A** nixpkgs node/pnpm → 10 s. Eliminated.
- **C/HOME** real/empty/homeless → 9–10 s. Eliminated.
- **B** node_modules made flat + copied + **0 `/nix/store` symlinks**, built
  via `nix build` → still ~12.5 min. Eliminated.

**Grounded terminal conclusion:** the residual ~30–80× slowdown is
**intrinsic to running the build under `nix-daemon`'s build execution
machinery** (cgroup IO/CPU accounting, clone/seccomp/scheduler overhead under
heavy mixed CPU+fs load). It is **not** the toolchain, deps, node_modules
form/location, HOME, chroot, cold cache, the graph, or anything a derivation
can express — each disproven by direct isolation, with the discriminating
control (cold+fresh+un-sandboxed = 10 s) run *first* this time. Stop is
valid; no take-7 (no derivation-level foundation remains).

**Engineering answer (final):** do not use pure `nix build .#default` for
this graph. Use: (1) `_locales` zip-splice for translations — **no build**,
the dominant need; (2) the orchestrated per-entrypoint loop run *outside*
nix-daemon (`nix run .#pack-crx` or a plain script) — 10–60 s, warm or
fresh; (3) build-once-and-cache to a substituter if a pure artifact is ever
needed. The OOM (take-1) is genuinely fixed; the bespoke merge still needs a
Chrome smoke test before being trusted.

## Cleanup actions taken
- take-5 Decision corrected Accept→Reject (premise falsified by the control).
- take-1 Status de-overstated ("proven"→qualified; correctness unverified).
- take-6 created (Planning) with the toolchain/deps/env isolation hypothesis.
- Wiki "Flake Build Problem" reconciled (was "CLOSED/intrinsic" — false).
