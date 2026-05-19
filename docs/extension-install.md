# Self-built extension: build, ship, run (oleks fork)

The authoritative operational doc: how the self-built extension + native
bridge are built, signed, force-installed, wired to Claude Code, and the
**paths that work vs. the ones that don't**. Background/why:
`problems/extension-build/GROUNDING.md` + the Gitea wiki _Flake Build
Problem_.

---

## 1. Identity (consistent self-signed — do not break)

Everything derives from `mcp-chrome-dev.pem` (gitignored — **private signing
key**, never commit/lose):

- `flake.nix` `devChromeExtensionKey` = that key's SPKI pubkey → injected as
  `manifest.key` → runtime extension ID **`nokaicgfnekfgoaapmgpnnblfahienoh`**.
- `mcp-chrome.crx` is signed by the same `.pem`.
- emmett policy `appid` and the native-messaging host `allowed_origins` both
  use that same ID.

CRX-key == manifest-key == policy appid == native origin → no
`CRX_REQUIRED_PROOF_MISSING` / id-mismatch. **Change one ⇒ change all.**
`policy/`, `mcp-chrome.crx`, `mcp-chrome-dev.pem` are gitignored
(generated / private); the repo carries only the flake + the _public_
`devChromeExtensionKey`.

---

## 2. Build paths — what works / what does not

The extension build graph is **pathologically slow under `nix-daemon`**
(GROUNDING.md, terminal: ~30–80×, hours — intrinsic to the daemon's build
execution machinery, not fixable in a derivation). The working path is the
**same per-entrypoint build run _outside_ the daemon**.

| Path                                              | Command                                                                                                | Verdict                                                                                                                  |
| ------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------ |
| Fast extension build                              | `nix run .#build-ext-fast`                                                                             | ✅ **USE THIS** — flake's `mkExtension` buildPhase run outside the daemon, ~10–60 s → `/tmp/mcp-chrome-built/chrome-mv3` |
| Pack signed CRX                                   | `EXT=/tmp/mcp-chrome-built/chrome-mv3 nix run .#pack-crx`                                              | ✅ **USE THIS** — `EXT=` skips the internal `nix build`                                                                  |
| Regenerate policy (http — required)               | `EXT=/tmp/mcp-chrome-built/chrome-mv3 CODEBASE=http://127.0.0.1:12015 nix run .#gen-policy`            | ✅ the working path; `file://` (no `CODEBASE`) does NOT update — see §5.3                                                |
| Bridge (native-server) build                      | `pnpm --filter mcp-chrome-bridge build` (repo root)                                                    | ✅ works — ~5 s, plain pnpm                                                                                              |
| Translations only (`_locales`)                    | re-zip `_locales` / `default_locale` into the existing build                                           | ✅ **no rebuild needed** — the dominant translation need; unaffected by all the above                                    |
| Pure nix extension build                          | `nix build .#default` / `.#chrome-mcp-extension` / `nix run .#build` / `.#pack-crx` **without `EXT=`** | ❌ **DO NOT USE** — nix-daemon-intrinsic, hours (GROUNDING.md)                                                           |
| `.#chrome-mcp-extension-fast` (prebuilt baseline) | `nix build .#chrome-mcp-extension-fast`                                                                | ⚠️ still under nix-daemon → still slow; superseded by `.#build-ext-fast`                                                 |

`.#build-ext-fast` env: `OUT` (default `/tmp/mcp-chrome-built/chrome-mv3`),
`CHROME_EXTENSION_KEY` (default `devChromeExtensionKey` → the `nokai…` ID).
Run **from the repo root** (needs the working tree's `node_modules`).

---

## 3. Full ship sequence (compiled `.vue`/`.ts` changes)

```bash
cd ~/projects/mcp-chrome

# (a) MANDATORY: bump version or Chrome silently keeps the old extension
#     (caveat 2). Manifest version derives from package.json.
#     edit app/chrome-extension/package.json  "version": "1.0.N+1"

# (b) extension: fast build (outside nix-daemon)
nix run .#build-ext-fast                       # -> /tmp/mcp-chrome-built/chrome-mv3

# (c) bridge: only if app/native-server/** changed
pnpm --filter mcp-chrome-bridge build          # -> app/native-server/dist

# (d) sign + policy
EXT=/tmp/mcp-chrome-built/chrome-mv3 nix run .#pack-crx     # -> mcp-chrome.crx
EXT=/tmp/mcp-chrome-built/chrome-mv3 CODEBASE=http://127.0.0.1:12015 \
  nix run .#gen-policy   # -> policy/{update.xml,mcp-chrome.crx,managed.json} (http codebase)

# (e) restart the bridge so it serves the new shared TOOL_SCHEMAS:
#     kill the running native host; Chrome respawns it from the
#     declarative manifest path on the next extension (re)connect.
pkill -f 'native-server/dist/index.js'

# (f) if the bridge was restarted, re-pin the Claude Code proxy (§5):
sudo systemctl restart metamcp-session-proxy-browser

# (g) CHROME-SIDE, MANUAL (only a human can): chrome://extensions ->
#     Developer mode -> Update   (or restart Chrome) to pull v1.0.N+1.
```

- **No emmett redeploy** unless the **ID** changed or the native-host
  manifest path changed — policy (`oleks/emmett:nixos/desktop.nix`) and
  native-host (`oleks/emmett:nixos/mcp-chrome-nativehost.nix`) are
  declarative and point at _stable paths_.
- Tools/schemas come from the **bridge** (the `chrome-mcp-shared`
  `TOOL_SCHEMAS` it bundles). New tools therefore **list** as soon as the
  bridge restarts — but **execute** only after step (g) (the handler lives
  in the _extension_; a new tool also needs its manifest permission, which
  ships in the new version).

---

## 4. Runtime topology (the working chain)

```
Claude Code  ──HTTP──>  127.0.0.1:12014  ──>  127.0.0.1:12009          ──>  127.0.0.1:12306        ──>  Chrome
("browser"               metamcp-session-       metamcp /metamcp/             mcp-chrome-bridge          extension
 user MCP server)        proxy-browser          browser/mcp                   (fork: app/native-server)  (force-installed)
                         (single-session pin)   (namespace aggregate)         per-session MCP Server fix
```

- **Bridge** = the fork's `app/native-server` (`mcp-chrome-bridge`), run as
  the Chrome native-messaging host. Carries the **per-session MCP `Server`
  fix** (`createMcpServer`, commit f2a95ef) — concurrent clients / unclean
  disconnects no longer wedge it. ✅
- **Native-host manifest** is **declarative**
  (`oleks/emmett:nixos/mcp-chrome-nativehost.nix`, home-manager store
  symlink) — `path` → the fork build's `dist/run_host.sh`,
  `allowed_origins` pinned to the `nokai…` ID. Survives
  `mcp-chrome-bridge register` (which would otherwise clobber it back to the
  upstream `hbdgbg…` ID). ✅ (was caveat 1 — now fixed)
- **metamcp `browser` namespace** aggregates the bridge; recovers on its own
  after a bridge restart. ✅
- **Pin-proxy `:12014`** = `services.metamcp-session-proxy.instances.browser`
  (emmett `configuration.nix`), mirrors cluster/corp. Claude Code registers
  it as the **user-scope `browser` MCP server** (`~/.claude.json`; not a
  plugin — no mcp-chrome plugin exists). ✅
- Profiles: the bridge/extension are bound to **one Chrome profile**. Two
  agents can drive different tabs/windows concurrently (pass explicit
  `tabId`, `background:true`); not isolated parallelism. A second profile =
  a second Chrome + second bridge (different `CHROME_MCP_PORT`) + second
  pin-proxy instance + second MCP server.

---

## 4b. Self-management & control tools (oleks-fork additions)

Eleven tools were added on top of upstream. The **extension-control** ones
collapse the previously-manual Chrome steps into MCP calls:

| Manual step (before)                    | MCP tool (now)                                                                                                                                                                                                       |
| --------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| "which version is _really_ live?"       | `chrome_extension_status` — reads `chrome.runtime.getManifest()` (the loaded code), not the chrome://extensions label; also reports granted perms, install type, native-bridge connectivity, and `vectorIndex` stats |
| `chrome://extensions` → Update          | `chrome_extension_update` (`apply:true` → `requestUpdateCheck` then `runtime.reload()`; honours Chrome's ~hourly throttle)                                                                                           |
| popup disconnect/connect                | `chrome_extension_config {action:set,key:nativeAutoConnectEnabled}`                                                                                                                                                  |
| recover wedged SW / re-handshake bridge | `chrome_extension_reload`                                                                                                                                                                                            |

`chrome_extension_config` is **whitelisted** to real settings only
(`nativeServerPort`, `nativeAutoConnectEnabled`, `selectedModel`,
`userPreferences`; `serverStatus` read-only). It **cannot** reach
`vectorIndex`, `rr_*`, `userscripts*` — those have dedicated tools:

- **`chrome_vector_index`** `{stats|clear|rebuild}` — goes through the live
  `ContentIndexer`/`VectorDatabase` singleton (`clearAllIndexes` /
  `reinitialize`), never raw vectors. Same stats helper feeds
  `chrome_extension_status`.
- **`search_tabs_content`** — semantic _query_ over the same index
  (`ContentIndexer.searchContent`). The handler always existed; its
  `TOOL_SCHEMAS` entry was block-commented (parked upstream) and is now
  **re-enabled** so it's discoverable via metamcp / the pin-proxy / Claude
  Code. Caveat: returns results only once the embedding model is
  initialized **and** pages have been auto-indexed — check
  `chrome_vector_index {action:stats}` if it comes back empty (that's the
  expected cold state, not a bug).
- **`chrome_rr`** `{list|get|delete|runs}` — record/replay management via
  `record-replay/flow-store` + `trigger-store` (delete cascades
  flow→published→schedule→trigger). **Never reads or writes
  `RR_RECORDING_STATE`** (the resume-coherence guard) — by construction, no
  generic set.
- **`chrome_userscripts`** `{list|get|set|delete|enable|disable}` —
  ⚠️ **`set` is persistent code injection** into matching pages. This is a
  **deliberate, owner-approved capability**, not an oversight: an MCP client
  (or a prompt-injected one) calling `set` plants page-context code that
  survives restarts. It routes through the existing
  `userscript.ts` persist+`reinjectForTab` path (so scripts genuinely
  activate and the `USERSCRIPTS_DISABLED` kill-switch is honoured). Treat
  the `browser` MCP endpoint's trust boundary accordingly.

Page/tab/bookmark automation: `chrome_move_tab`, `chrome_tab_groups`,
`chrome_bookmark_update`, `chrome_bookmark_move`.

- **`chrome_csp`** `{action:disable|enable|status, tabId?, reload?, method?}`
  — per-tab CSP toggle, replacing the third-party _global_ "Disable
  Content-Security-Policy" extension (scoped to one tab; no new manifest
  permission — `declarativeNetRequest` + `debugger` + `<all_urls>` already
  present). **When needed:** only for page-context (MAIN-world) injection on
  a strict-CSP site — `chrome_userscripts` MAIN, or page-context script
  injection. **Not** needed for `chrome_javascript` (its CDP/ISOLATED paths
  are already CSP-exempt — proven), nor for reads/clicks/nav.
  - **A (re)load is intrinsic** (proven empirically): CSP is bound at
    document commit; neither mechanism un-enforces the already-rendered
    page. `disable`/`enable` reload by default (both methods);
    `reload:false` only if you'll navigate the tab yourself next.
  - `method:"dnr"` (**default**): `declarativeNetRequest` session rule,
    strips CSP _response headers_ (`content-security-policy` /
    `-report-only` / `x-webkit-csp`), per-tab, no debugger infobar,
    session-persistent; does **not** affect `<meta http-equiv>` CSP.
  - `method:"cdp"`: CDP `Page.setBypassCSP` — also kills `<meta>` CSP (use
    only for `<meta>`-delivered CSP); attaches `chrome.debugger` ("being
    debugged" infobar), ephemeral (lost on SW restart), shares the
    ref-counted CDP session with `chrome_javascript`.
  - `method:"auto"`: cdp, falling back to dnr if the debugger can't attach.
    Verified 1.0.x: dnr disable→reload→inline `<script>` runs on github;
    cdp works when bypass precedes the commit.

Deploy-loop consequence: after the **one** version bump
(`nix run .#bump-version`, which beats the §5.1 gate) + build/pack/policy,
the _apply_ step no longer needs a human in Chrome — `chrome_extension_update
{apply:true}` does it. The version-gate itself still applies; `bump-version`
is what satisfies it.

---

## 5. Caveats (the ones that bite)

1. **Version-gate (the subtle one).** Chrome only re-installs when
   `update.xml` `<updatecheck version>` is **strictly greater than the
   currently-installed** version — **not** "greater than the last repo
   value". `app/chrome-extension/package.json` can (and did) **lag the
   installed manifest**: repo said `1.0.0` while Chrome already ran a
   prior-session `1.0.1`. Bumping `1.0.0→1.0.1` then equals the installed
   `1.0.1` ⇒ Chrome **silently keeps the old extension**; new tools _list_
   (served by the bridge) but `tools/call` returns _"Tool … not found"_
   (old extension code), and `chrome://extensions` shows the **old** version
   number — looking unchanged.
   - **Before bumping, read the actually-installed version**:
     `chrome://extensions` with **Developer mode ON** (the version is under
     the name on the card). The **Details modal does NOT show the version** —
     don't rely on it.
   - Set `package.json` `version` **strictly above that installed number**,
     not merely `+1` from the repo value. Then `build-ext-fast` →
     `pack-crx` → `gen-policy` and re-Update in Chrome.
   - Definitive check is **functional** (§6.3), never the displayed number:
     `chrome_tab_groups`→`"success":true` = new code live; `not found` =
     still old regardless of what the card says.

2. **Pin-proxy goes stale on bridge restart.** Killing/restarting the
   bridge (`:12306`) leaves `metamcp-session-proxy-browser` holding a dead
   pinned session → `:12014` returns **0 tools** while `:12306` and `:12009`
   are already healthy. Fix: `sudo systemctl restart
metamcp-session-proxy-browser`, then re-probe. metamcp itself recovers
   unaided; only the pin-proxy needs the kick.

3. **Install/update needs `ExtensionSettings` + `override_update_url` over
   `http://` — NOT `ExtensionInstallForcelist`, NOT `file://`.** Three
   failure modes were hit and proven empirically (2026-05-19):
   1. `ExtensionInstallForcelist` + `file://` codebase — `chrome://policy`
      shows **OK**, but Chrome **refuses to fetch/install the CRX over
      `file://`**; stays at the old version forever. `chrome://policy` OK
      **≠ installed**.
   2. `ExtensionInstallForcelist` + `http://` — a **fresh** profile
      installs immediately, but a profile that **already has the extension**
      never re-checks the `update_url` (manual _Update_, full restart,
      `chrome://policy` Reload all do nothing — Chrome treats a present
      forced extension as settled). Stuck at the old version.
   3. **`ExtensionSettings` + `override_update_url:true` + `http://` —
      WORKS, in place.** Different policy key ⇒ on `chrome://policy` Reload
      Chrome re-evaluates the extension and re-fetches from our
      `update_url`; `override_update_url` forces our URL over any
      manifest/Web-Store path. Verified: default profile went
      `0.0.0 → 1.0.4` on a policy reload, no reinstall, no separate
      instance, no forcelist toggle.
   - Declarative policy (`oleks/emmett:nixos/desktop.nix`):
     ```json
     {
       "ExtensionSettings": {
         "nokaicgfnekfgoaapmgpnnblfahienoh": {
           "installation_mode": "force_installed",
           "update_url": "http://127.0.0.1:12015/update.xml",
           "override_update_url": true
         }
       }
     }
     ```
   - `gen-policy` (`CODEBASE=http://127.0.0.1:12015`) copies the CRX next to
     `update.xml` in `policy/` and emits an `http://` codebase + an
     `ExtensionSettings` `managed.json`. emmett serves it via the hardened
     **127.0.0.1-only** `mcp-chrome-policy-http.service`
     (`python3 -m http.server 12015` rooted at `~/projects/mcp-chrome/
policy`). localhost-only ⇒ never touches the public Caddy/oci-auth
     gate; CRX/update.xml are self-signed _public_ artifacts anyway.
   - Apply an update: ship (`bump-version` → `build-ext-fast` →
     `pack-crx` → `CODEBASE=… gen-policy`) then **`chrome://policy` →
     Reload policies** in the target profile (a full restart also works).
     The bumped `<updatecheck version>` must exceed the installed one
     (`bump-version` guarantees this).

4. **Tool prefix.** Through metamcp/the pin-proxy, tool names are prefixed
   `chrome__` (e.g. `chrome__chrome_tab_groups`). Direct on the bridge
   (`:12306`) they are bare (`chrome_tab_groups`). Match accordingly when
   scripting verification.

5. **New session to pick up new tools in Claude Code.** MCP servers load at
   session start; a running Claude Code session won't see newly added
   `browser` tools until restarted.

---

## 6. Verify a deploy

1. `chrome://policy` → Reload → `ExtensionInstallForcelist` Status **OK**
   (policy accepted) — necessary, **not** sufficient.
2. `chrome://extensions` → extension present, ID
   `nokaicgfnekfgoaapmgpnnblfahienoh`, version = the bumped one, "Installed
   by enterprise policy", popup UI English, native messaging connected —
   _then_ it is actually installed.
3. Functional, end-to-end (bare name on the bridge):

   ```bash
   SID=$(curl -s -D- -o /dev/null -XPOST 127.0.0.1:12306/mcp \
     -H 'content-type: application/json' \
     -H 'accept: application/json, text/event-stream' \
     -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"v","version":"1"}}}' \
     | tr -d '\r' | awk -F': ' 'tolower($1)=="mcp-session-id"{print $2}')
   curl -s -XPOST 127.0.0.1:12306/mcp -H 'content-type: application/json' \
     -H 'accept: application/json, text/event-stream' -H "mcp-session-id: $SID" \
     -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
   curl -s -XPOST 127.0.0.1:12306/mcp -H 'content-type: application/json' \
     -H 'accept: application/json, text/event-stream' -H "mcp-session-id: $SID" \
     -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"chrome_tab_groups","arguments":{"action":"list"}}}' \
     | sed 's/^data: //' | grep -o '"success":true\|not found'
   ```

   `"success":true` = handlers live (extension updated). `not found` = the
   extension is still the old version → redo step 3(g)/§3.

4. Claude Code: `claude mcp list` → `browser … ✓ Connected`; in a **new**
   session the `chrome__*` tools (incl. `chrome__chrome_tab_groups`,
   `chrome__chrome_move_tab`, `chrome__chrome_bookmark_update`,
   `chrome__chrome_bookmark_move`) are callable.
