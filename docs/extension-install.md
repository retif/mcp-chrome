# Self-built extension: install & maintenance (oleks fork)

How the self-built extension is packaged, signed, force-installed, and the
**operational caveats** that bite if forgotten. Background/why: the Gitea wiki
page *Flake Build Problem* + `problems/extension-build/GROUNDING.md`.

## Identity (consistent self-signed)

Everything derives from `mcp-chrome-dev.pem` (gitignored — **private signing
key**, do not commit/lose):

- `flake.nix` `devChromeExtensionKey` = that key's SPKI pubkey → injected as
  `manifest.key` → runtime extension ID **`nokaicgfnekfgoaapmgpnnblfahienoh`**.
- `.crx` is signed by the same `.pem`.
- emmett policy `appid` and the native-messaging host `allowed_origins` both
  use that same ID.

CRX-key == manifest-key == policy appid == native origin → no
`CRX_REQUIRED_PROOF_MISSING` / id-mismatch. **Do not** change one without the
others.

## Rebuild → ship workflow

The pure `nix build .#default` is intrinsically slow under nix-daemon (see
GROUNDING.md). Use the fast un-sandboxed path:

1. Edit source. **If anything compiled (`.vue`/`.ts`) changed, bump
   `app/chrome-extension/wxt.config.ts` / package `version`** — see caveat 2.
   (Pure `_locales` JSON / `default_locale` changes need **no rebuild** — just
   re-zip; that path is unaffected by all of this.)
2. Rebuild the merged dir un-sandboxed with the dev key
   (`CHROME_EXTENSION_KEY=$(openssl rsa -in mcp-chrome-dev.pem -pubout -outform DER | base64 -w0)`),
   per-entrypoint loop + merge → `/tmp/mcp-chrome-built/chrome-mv3`.
3. `nix run .#pack-crx` (or the chromium `--pack-extension` step) → signed
   `mcp-chrome.crx`.
4. `nix run .#gen-policy` → regenerates `policy/update.xml` +
   `policy/managed.json` (appid from `manifest.key`, `<updatecheck version>`
   from the manifest, `codebase=file://` the `.crx`).
5. No emmett redeploy needed unless the **ID** changed (policy is declarative
   in `oleks/emmett:nixos/desktop.nix`, pointing at the stable
   `policy/update.xml` path). Restart Chrome to pick up the new `.crx`.

`policy/`, `mcp-chrome.crx`, `mcp-chrome-dev.pem` are **gitignored**
(generated / private). The repo carries the flake + `devChromeExtensionKey`
(public) only.

## Caveats (the ones that bite)

1. **Native-host `allowed_origins` is a local mutable file.**
   `~/.config/google-chrome/NativeMessagingHosts/com.chromemcp.nativehost.json`
   was hand-patched to `chrome-extension://nokaicgfnekfgoaapmgpnnblfahienoh/`
   (`.bak` saved). It is **not declarative** and the upstream
   `mcp-chrome-bridge register` **overwrites it back to the old upstream ID
   (`hbdgbg…`)**. If you re-register the bridge, re-apply the `nokai…` origin
   (or make this declarative via home-manager — TODO).

2. **The policy is version-gated.** Chrome only re-installs/updates when
   `update.xml`'s `<updatecheck version>` is **greater** than the installed
   version. `gen-policy` copies it from the manifest, so if you rebuild
   without bumping the manifest `version`, Chrome **silently keeps the old
   extension**. Always bump `version` before `pack-crx`/`gen-policy` for
   compiled changes.

3. **`file://` codebase in an enterprise forcelist is fragile.** It is
   accepted at the policy layer (`chrome://policy` shows **OK**) but some
   Chrome builds refuse to *fetch/install* extensions over `file://` — that
   failure shows only in `chrome://extensions` (extension absent / "failed to
   fetch update manifest"), not on the policy page. **`chrome://policy` = OK
   does NOT mean installed.** Always verify in `chrome://extensions`.
   Fallback if it won't install: serve `update.xml` + `.crx` over local
   `http://` (a tiny declarative static server on emmett) and repoint
   `gen-policy` + the emmett policy at `http://127.0.0.1:<port>/update.xml`.
   (Not yet wired — flip to it only if `file://` is rejected.)

## Verify a deploy

`chrome://policy` → Reload → `ExtensionInstallForcelist` Status **OK** (policy
accepted) **then** `chrome://extensions` → extension present, ID
`nokaicgfnekfgoaapmgpnnblfahienoh`, "Installed by enterprise policy" → only
*then* is it actually installed. Confirm popup UI is English and native
messaging connects.
