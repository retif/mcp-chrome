{
  description = "Reproducible from-source build of the Chrome MCP extension (chrome-mcp-server) incl. the Rust/WASM SIMD module";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    { nixpkgs, flake-utils, ... }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs { inherit system; };
        inherit (pkgs) lib;

        # ---- sources -------------------------------------------------------
        # Exclude generated/vendored dirs so the derivation stays pure and does
        # not rebuild on dev-tree churn.
        src = lib.cleanSourceWith {
          src = ./.;
          filter =
            path: _type:
            let
              rel = "/" + lib.removePrefix (toString ./. + "/") (toString path);
            in
            !(lib.hasInfix "/node_modules/" rel)
            && !(lib.hasInfix "/.output/" rel)
            && !(lib.hasInfix "/.wxt/" rel)
            && !(lib.hasInfix "/.turbo/" rel)
            && (baseNameOf path != "result")
            && (baseNameOf path != "dist");
        };

        # ---- wasm-bindgen CLI pinned to the locked crate version -----------
        # packages/wasm-simd/Cargo.lock pins wasm-bindgen 0.2.121 (web-sys
        # 0.3.98 hard-requires it). nixpkgs ships 0.2.117, so build the exact
        # matching CLI here — a CLI/crate mismatch corrupts the wasm output.
        wasmBindgenVersion = "0.2.121";
        wasmBindgenCli = pkgs.rustPlatform.buildRustPackage {
          pname = "wasm-bindgen-cli";
          version = wasmBindgenVersion;
          src = pkgs.fetchCrate {
            pname = "wasm-bindgen-cli";
            version = wasmBindgenVersion;
            hash = "sha256-ZOMgFNOcGkO66Jz/Z83eoIu+DIzo3Z/vq6Z5g6BDY/w=";
          };
          cargoHash = "sha256-DPdCDPTAPBrbqLUqnCwQu1dePs9lGg85JCJOCIr9qjU=";
          nativeBuildInputs = [ pkgs.pkg-config ];
          buildInputs = [ pkgs.openssl ] ++ lib.optionals pkgs.stdenv.isDarwin [ pkgs.curl ];
          doCheck = false;
        };

        # ---- packages/wasm-simd : Rust -> wasm, from source ----------------
        wasmSimd = pkgs.stdenv.mkDerivation {
          pname = "chrome-mcp-wasm-simd";
          version = "0.1.0";
          src = src + "/packages/wasm-simd";

          cargoDeps = pkgs.rustPlatform.importCargoLock {
            lockFile = ./packages/wasm-simd/Cargo.lock;
          };

          nativeBuildInputs = [
            pkgs.cargo
            pkgs.rustc
            pkgs.lld # wasm-ld: linker for wasm32-unknown-unknown
            pkgs.rustPlatform.cargoSetupHook
            wasmBindgenCli
            pkgs.binaryen # wasm-opt (mirrors `wasm-pack --release`)
          ];

          buildPhase = ''
            runHook preBuild
            cargo build --release --target wasm32-unknown-unknown --offline
            mkdir -p pkg
            wasm-bindgen \
              target/wasm32-unknown-unknown/release/simd_math.wasm \
              --target web --out-dir pkg --out-name simd_math
            wasm-opt -O3 pkg/simd_math_bg.wasm -o pkg/simd_math_bg.wasm
            runHook postBuild
          '';

          installPhase = ''
            runHook preInstall
            mkdir -p $out
            cp pkg/simd_math.js pkg/simd_math_bg.wasm $out/
            runHook postInstall
          '';
        };

        # ---- the extension (WXT) ------------------------------------------
        # ROOT CAUSE (problems/extension-build/take-1.md): a monolithic
        # `wxt build` builds all ~12 MV3 entrypoints in ONE Node process and
        # never frees rollup/module-graph memory between them → 17–58 GB / 70+
        # min / OOM. Each entrypoint built in its OWN process is 1–6 s / ~0.2 GB
        # (measured). So: build every entrypoint in an isolated `wxt build
        # --filter-entrypoint` process, then merge the per-entrypoint outputs
        # + union the partial manifests. Bounded, reproducible, from source.

        # All MV3 entrypoints. Keep in sync with app/chrome-extension/
        # entrypoints/ — installPhase asserts the merged manifest is coherent,
        # so an omission fails the build rather than silently shipping partial.
        allEntrypoints = [
          "background" "builder" "content" "element-picker" "offscreen"
          "options" "popup" "quick-panel" "sidepanel" "web-editor-v2" "welcome"
        ];

        # Merge N per-entrypoint chrome-mv3 dirs (+ optional prebuilt baseline)
        # into one. Env: STAGE OUTDIR BASELINE_ZIP INJECT_KEY RELEASE_ZIP.
        mergeScript = pkgs.writeText "merge-mv3.py" ''
          import json, os, sys, glob, shutil, zipfile
          stage=os.environ["STAGE"]; out=os.environ["OUTDIR"]
          base_zip=os.environ.get("BASELINE_ZIP",""); inj=os.environ.get("INJECT_KEY","")
          rel_zip=os.environ.get("RELEASE_ZIP","")
          os.makedirs(out, exist_ok=True)
          mans=[]
          if base_zip:
              with zipfile.ZipFile(base_zip) as z: z.extractall(out)
              mans.append(json.load(open(os.path.join(out,"manifest.json"))))
          for d in sorted(glob.glob(os.path.join(stage,"*"))):
              if not os.path.isdir(d): continue
              for root,_,files in os.walk(d):
                  rp=os.path.relpath(root,d)
                  td=os.path.join(out,rp) if rp!="." else out
                  os.makedirs(td, exist_ok=True)
                  for f in files: shutil.copy2(os.path.join(root,f), os.path.join(td,f))
              mp=os.path.join(d,"manifest.json")
              if os.path.exists(mp): mans.append(json.load(open(mp)))
          if not mans: sys.exit("merge: no manifests")
          m=dict(mans[0])               # common keys are byte-identical everywhere
          for x in mans:                # union the per-entrypoint-specific keys
              if "background" in x: m["background"]=x["background"]
          cs=[]; seen=set()
          for x in mans:
              for e in x.get("content_scripts",[]):
                  k=json.dumps(e,sort_keys=True)
                  if k not in seen: seen.add(k); cs.append(e)
          if cs: m["content_scripts"]=cs
          else: m.pop("content_scripts",None)
          if inj:
              m={"manifest_version":m["manifest_version"],"key":inj,
                 **{k:v for k,v in m.items() if k!="manifest_version"}}
          elif rel_zip:
              with zipfile.ZipFile(rel_zip) as z:
                  zk=json.loads(z.read("manifest.json")).get("key")
              if zk:
                  m={"manifest_version":m["manifest_version"],"key":zk,
                     **{k:v for k,v in m.items() if k!="manifest_version"}}
          json.dump(m, open(os.path.join(out,"manifest.json"),"w",encoding="utf-8"),
                    ensure_ascii=False, indent=2)
          # coherence assertions — fail the build, never ship partial
          assert m.get("manifest_version")==3, "manifest_version != 3"
          sw=m.get("background",{}).get("service_worker")
          assert sw and os.path.exists(os.path.join(out,sw)), f"service worker missing: {sw}"
          for e in m.get("content_scripts",[]):
              for j in e.get("js",[]):
                  assert os.path.exists(os.path.join(out,j)), f"content script missing: {j}"
          for page in ("options.html","popup.html","sidepanel.html"):
              assert os.path.exists(os.path.join(out,page)), f"missing {page}"
          print("merge OK: keys=%d key=%s cs=%d"
                % (len(m), "yes" if m.get("key") else "no",
                   len(m.get("content_scripts",[]))))
        '';

        # Consistent self-built identity: this is mcp-chrome-dev.pem's
        # public key (SPKI DER, base64). manifest.key = this -> runtime ID
        # == the CRX signing key's ID == the policy appid. ID:
        # nokaicgfnekfgoaapmgpnnblfahienoh. The .pem (private) stays
        # gitignored; this public key is safe to commit.
        devChromeExtensionKey =
          "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAxkwHKE+1sYIoSzFN7Y7nw29+wGRIiGzXRzkYz6MgK8KapG/X2PQcUXnaUGg6j0HNvwspZvLxONPr/OcY2ooB58EbWdYyz4NS3NXgSSdqeHOW8NI5GgC+Ela2xypiY8bW3XPyK26CSG3TEj3zzzzvk690MNqsN+Z5sRBVgKoUpGP7lro970JqCkFjMIxAtJQKG1ZaoUPs4auASr5gFSLjuzZcC/PTB5vnSkrvU6v70k1N78we9rUmBU1gH2vANrNqSjEHOBlXWTMgd6dQ8ljljknwRq5077nL7MTO5jWGpmi38CisBQltTdRdotog9j7Q6AwLaBUEqQ4gKCsiAncofwIDAQAB";

        mkExtension =
          {
            # base64 SPKI public key -> stable, path-independent ID, exported
            # so every per-entrypoint wxt build emits manifest.key; the merge
            # preserves it. Defaults to the dev-signing-key pubkey so the
            # built ID == the CRX signing-key ID == the policy appid
            # (consistent self-built identity). null = path-derived.
            chromeExtensionKey ? devChromeExtensionKey,
            # Legacy: inject the releases/-zip key post-merge instead. Off by
            # default now (chromeExtensionKey is non-null) — kept for the
            # historical upstream-ID variant.
            pinKeyFromReleasesZip ? (chromeExtensionKey == null),
            # Entrypoints to NOT build from source: take the whole pinned
            # releases/ zip as baseline and overlay only the source-built
            # (non-listed) entrypoints over it. [] = full from-source (proven
            # clean). Non-empty trades source-fidelity of the listed
            # entrypoints for speed (the "flexible prebuilt boundary").
            prebuiltEntrypoints ? [ ],
          }:
          let
            relZip = "releases/chrome-extension/latest/chrome-mcp-server-lastest.zip";
            buildList = lib.subtractLists prebuiltEntrypoints allEntrypoints;
            usePrebuiltBaseline = prebuiltEntrypoints != [ ];
          in
          pkgs.stdenv.mkDerivation (finalAttrs: {
            pname = "chrome-mcp-extension";
            version = "1.0.0";
            inherit src;

            pnpmDeps = pkgs.fetchPnpmDeps {
              inherit (finalAttrs) pname version src;
              pnpm = pkgs.pnpm_10; # lockfile is v9.0 (pnpm 10)
              fetcherVersion = 2;
              hash = "sha256-fBCfTzwp/MYabu9duz9FQK+HbSiyQWD8rzJhndFO+Xk=";
            };

            nativeBuildInputs = [
              pkgs.nodejs_22
              pkgs.pnpm_10 # pnpmConfigHook runs `pnpm` from PATH — pin v10
              pkgs.pnpmConfigHook
              pkgs.python3
              pkgs.unzip
            ];

            # better-sqlite3 / sharp are native-server deps, not the
            # extension; skip native postinstall. wxt prepare runs below.
            pnpmInstallFlags = [ "--ignore-scripts" ];

            env = lib.optionalAttrs (chromeExtensionKey != null) {
              CHROME_EXTENSION_KEY = chromeExtensionKey;
            };

            buildPhase = ''
              runHook preBuild
              export HOME=$TMPDIR
              export NODE_ENV=production
              export MODE=production

              # from-source wasm the extension ships
              cp ${wasmSimd}/simd_math.js ${wasmSimd}/simd_math_bg.wasm \
                 app/chrome-extension/workers/

              pnpm --filter chrome-mcp-shared build
              pnpm --filter chrome-mcp-server exec wxt prepare

              # One isolated process per entrypoint — the fix for the
              # single-process memory blow-up. Each ~1–6 s / ~0.2 GB.
              stage="$TMPDIR/stage"; mkdir -p "$stage"
              for e in ${lib.concatStringsSep " " buildList}; do
                echo ">> building entrypoint: $e"
                ( cd app/chrome-extension && rm -rf .output \
                  && pnpm exec wxt build --filter-entrypoint "$e" -m production )
                mv app/chrome-extension/.output/chrome-mv3 "$stage/$e"
              done

              # merge per-entrypoint outputs (+ optional prebuilt baseline) and
              # union the partial manifests into one coherent chrome-mv3/
              export STAGE="$stage" OUTDIR="$TMPDIR/merged"
              ${lib.optionalString usePrebuiltBaseline ''export BASELINE_ZIP="${relZip}"''}
              ${lib.optionalString
                (chromeExtensionKey == null && pinKeyFromReleasesZip)
                ''export RELEASE_ZIP="${relZip}"''}
              python3 ${mergeScript}
              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall
              mkdir -p $out
              cp -r "$TMPDIR/merged/." $out/
              test -s "$out/manifest.json"
              runHook postInstall
            '';

            doCheck = false;
            dontFixup = true;
          });
      in
      {
        packages = {
          # Full reproducible from-source extension (orchestrated per-entrypoint
          # build + merge; ~60 s / ~0.2 GB peak). Pins the releases/-zip key by
          # default so the built ID matches the registered native-messaging host.
          default = mkExtension { };
          chrome-mcp-extension = mkExtension { };

          # Flexible prebuilt boundary: take the pinned releases/ zip as
          # baseline and only rebuild the heavy entrypoints from source.
          chrome-mcp-extension-fast = mkExtension {
            prebuiltEntrypoints = [ "web-editor-v2" "sidepanel" "builder" ];
          };

          wasm-simd = wasmSimd; # Rust->wasm, ~22 s, verified green
          wasm-bindgen-cli = wasmBindgenCli; # 0.2.121, matches the locked crate
        };

        # `nix run .#bump-version [-- X.Y.Z]` — single source of the
        # extension version, bumped as the FIRST step of every ship (caveat
        # 1). Chrome's force-install only updates when update.xml's version
        # is strictly greater than the *installed* one, and the repo
        # package.json has drifted below the installed manifest before — so
        # this bumps strictly above the max of every place a version is
        # currently asserted: app/chrome-extension/package.json (the
        # authoritative manifest source), policy/update.xml's
        # <updatecheck version> (what Chrome was last pointed at), and the
        # last built manifest. No arg = patch+1 over that max; an explicit
        # X.Y.Z must be strictly greater than that max.
        apps.bump-version = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "mcp-chrome-bump-version";
              runtimeInputs = [
                pkgs.python3
                pkgs.coreutils
              ];
              text = ''
                set -euo pipefail
                test -f app/chrome-extension/package.json || {
                  echo "run from the mcp-chrome repo root" >&2; exit 1; }
                python3 - "''${1:-}" <<'PY'
                import json, os, re, sys, xml.etree.ElementTree as ET
                want = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else None
                pkg = "app/chrome-extension/package.json"
                d = json.load(open(pkg)); cur = d["version"]

                def sv(s):
                    try: return tuple(int(x) for x in str(s).split("."))
                    except Exception: return (0, 0, 0)

                cands = [cur]
                if os.path.exists("policy/update.xml"):
                    m = re.search(r'version="([0-9.]+)"', open("policy/update.xml").read())
                    if m: cands.append(m.group(1))
                bm = "/tmp/mcp-chrome-built/chrome-mv3/manifest.json"
                if os.path.exists(bm):
                    cands.append(json.load(open(bm)).get("version", "0.0.0"))
                base = max(cands, key=sv)

                if want:
                    if sv(want) <= sv(base):
                        sys.exit(f"refusing: {want} is not > current max {base} "
                                 f"(installed/last-shipped). Pick a higher version.")
                    new = want
                else:
                    p = list(sv(base)); p += [0] * (3 - len(p)); p[2] += 1
                    new = ".".join(map(str, p))

                d["version"] = new
                json.dump(d, open(pkg, "w"), indent=2); open(pkg, "a").write("\n")
                print(f"version: {cur}  ->  {new}   (max-asserted was {base}; "
                      f"sources: pkg/policy/built)")
                print("next: nix run .#build-ext-fast && "
                      "EXT=/tmp/mcp-chrome-built/chrome-mv3 nix run .#pack-crx && "
                      "EXT=/tmp/mcp-chrome-built/chrome-mv3 nix run .#gen-policy")
                PY
              '';
            }
          );
        };

        # `nix run .#build-ext-fast` — THE working fast build. This is the
        # exact `mkExtension` buildPhase (per-entrypoint wxt loop + the same
        # mergeScript) run *outside* nix-daemon, which GROUNDING.md proved is
        # the only non-pathological way to build this graph (~10–60 s vs the
        # nix-daemon-intrinsic 30–80× / hours of `.#build` / `.#pack-crx`).
        # Run from the repo root (needs the working tree's node_modules).
        # Env:
        #   OUT                 output dir (default /tmp/mcp-chrome-built/chrome-mv3)
        #   CHROME_EXTENSION_KEY base64 SPKI pubkey -> manifest.key
        #                       (default devChromeExtensionKey -> the
        #                        nokai… ID == policy appid == native origin)
        # Follow with:  EXT=$OUT nix run .#pack-crx  &&  nix run .#gen-policy
        apps.build-ext-fast = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "mcp-chrome-build-ext-fast";
              runtimeInputs = [
                pkgs.nodejs_22
                pkgs.pnpm_10
                pkgs.python3
                pkgs.coreutils
              ];
              text = ''
                set -euo pipefail
                OUT="''${OUT:-/tmp/mcp-chrome-built/chrome-mv3}"
                export NODE_ENV=production MODE=production
                export CHROME_EXTENSION_KEY="''${CHROME_EXTENSION_KEY:-${devChromeExtensionKey}}"

                test -f app/chrome-extension/wxt.config.ts || {
                  echo "run from the mcp-chrome repo root" >&2; exit 1; }

                cp ${wasmSimd}/simd_math.js ${wasmSimd}/simd_math_bg.wasm \
                   app/chrome-extension/workers/

                pnpm --filter chrome-mcp-shared build
                pnpm --filter chrome-mcp-server exec wxt prepare

                stage=$(mktemp -d)
                for e in ${lib.concatStringsSep " " allEntrypoints}; do
                  echo ">> building entrypoint: $e" >&2
                  ( cd app/chrome-extension && rm -rf .output \
                    && pnpm exec wxt build --filter-entrypoint "$e" -m production )
                  mv app/chrome-extension/.output/chrome-mv3 "$stage/$e"
                done

                rm -rf "$OUT"
                export STAGE="$stage" OUTDIR="$OUT"
                python3 ${mergeScript}
                echo "built (fast, outside nix-daemon): $OUT" >&2
              '';
            }
          );
        };

        # `nix run .#build` — nom-governed build in its own terminal.
        # NOTE: this is the SLOW nix-daemon path (GROUNDING.md: ~30–80×,
        # hours). Prefer `.#build-ext-fast`. Honors env overrides:
        #   TARGET   (default .#default = full from-source extension;
        #             .#chrome-mcp-extension-fast = prebuilt-baseline variant)
        #   OUT_LINK (default ./result-ext)
        #   SUBS     (default empty = system substituters incl. NCPS; set to
        #             https://cache.nixos.org only if NCPS is down again)
        apps.build = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "mcp-chrome-build";
              runtimeInputs = [
                pkgs.nix
                pkgs.nix-output-monitor
              ];
              text = ''
                TARGET="''${TARGET:-.#default}"
                OUT_LINK="''${OUT_LINK:-result-ext}"
                SUBS="''${SUBS-}"
                args=(build "$TARGET" --out-link "$OUT_LINK")
                if [ -n "$SUBS" ]; then
                  args+=(--option substituters "$SUBS"
                         --option extra-substituters ""
                         --option trusted-substituters "")
                fi
                echo "nom ''${args[*]}" >&2
                exec nom "''${args[@]}"
              '';
            }
          );
        };

        # `nix run .#pack-crx` — build the from-source extension and pack a
        # signed CRX3 for local Chrome. Env overrides:
        #   TARGET    (default .#default — the full from-source extension)
        #   CRX_KEY   (default ./mcp-chrome-dev.pem — persistent dev signing
        #              key; generated on first run, reused after so the CRX3
        #              key is stable across rebuilds)
        #   OUT_CRX   (default ./mcp-chrome.crx)
        #
        # NOTE — Chrome dev usage: "Load unpacked" wants a DIRECTORY, and
        # modern Chrome refuses to install external .crx outside the Web
        # Store / enterprise policy. The reliable dev artifact is the unpacked
        # dir (this app prints its store path; also `nix build .#default`).
        # The .crx is the packaging form, produced here as requested. Runtime
        # extension ID is taken from `manifest.key` (the pinned releases-zip
        # pubkey → hbdgbg… → matches the registered native-messaging host) for
        # the UNPACKED load; the CRX3 signing key is a throwaway dev key only.
        apps.pack-crx = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "mcp-chrome-pack-crx";
              runtimeInputs = [
                pkgs.nix
                pkgs.chromium
                pkgs.openssl
                pkgs.python3
                pkgs.coreutils
              ];
              text = ''
                set -euo pipefail
                TARGET="''${TARGET:-.#default}"
                CRX_KEY="''${CRX_KEY:-$PWD/mcp-chrome-dev.pem}"
                OUT_CRX="''${OUT_CRX:-$PWD/mcp-chrome.crx}"

                # EXT override: skip the (pathologically slow, per
                # GROUNDING.md) `nix build` and pack a prebuilt dir, e.g.
                # the one from `nix run .#build-ext-fast`
                # (/tmp/mcp-chrome-built/chrome-mv3).
                EXT="''${EXT:-}"
                if [ -z "$EXT" ]; then
                  echo "building $TARGET via nix build (slow — see GROUNDING.md; set EXT= to skip) ..." >&2
                  EXT=$(nix build "$TARGET" --no-link --print-out-paths | tail -1)
                fi
                echo "unpacked extension (Load unpacked THIS in chrome://extensions): $EXT" >&2

                # persistent dev signing key (CRX3 validity only; not the ID)
                if [ ! -f "$CRX_KEY" ]; then
                  echo "generating persistent dev signing key: $CRX_KEY" >&2
                  openssl genrsa 2048 > "$CRX_KEY" 2>/dev/null
                fi

                work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
                cp -rL "$EXT" "$work/ext"; chmod -R u+w "$work/ext"
                chromium --no-sandbox --disable-gpu \
                  --user-data-dir="$work/profile" \
                  --pack-extension="$work/ext" \
                  --pack-extension-key="$CRX_KEY" >/dev/null 2>&1 || true
                test -s "$work/ext.crx" || { echo "CRX3 pack failed" >&2; exit 1; }
                install -Dm644 "$work/ext.crx" "$OUT_CRX"

                ID=$(python3 - "$EXT/manifest.json" <<'PY'
                import json,sys,base64,hashlib
                k=json.load(open(sys.argv[1])).get("key")
                if not k: print("(no manifest.key — path-derived ID)"); raise SystemExit
                d=base64.b64decode(k); h=hashlib.sha256(d).hexdigest()[:32]
                print("".join(chr(ord('a')+int(c,16)) for c in h))
                PY
                )
                echo "" >&2
                echo "CRX written:        $OUT_CRX" >&2
                echo "runtime ext ID:     $ID  (from manifest.key)" >&2
                echo "dev-load (works):   chrome://extensions → Developer mode → Load unpacked → $EXT" >&2
                echo "crx-install (may be blocked by Chrome policy): drag $OUT_CRX onto chrome://extensions" >&2
              '';
            }
          );
        };

        # `nix run .#gen-policy` — regenerate the Chrome enterprise-policy
        # update manifest + managed-policy JSON for the packed .crx. Run after
        # every `pack-crx` (the `version` must track the manifest, or Chrome
        # won't pick up changes). Env:
        #   EXT  built extension dir (default /tmp/mcp-chrome-built/chrome-mv3)
        #   CRX  packed crx path     (default $PWD/mcp-chrome.crx)
        #   OUT  output dir          (default $PWD/policy)
        # Writes OUT/update.xml (codebase=file://CRX, appid+version from the
        # built manifest) and OUT/managed.json (ExtensionInstallForcelist).
        apps.gen-policy = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "mcp-chrome-gen-policy";
              runtimeInputs = [
                pkgs.python3
                pkgs.coreutils
              ];
              text = ''
                EXT="''${EXT:-/tmp/mcp-chrome-built/chrome-mv3}"
                CRX="''${CRX:-$PWD/mcp-chrome.crx}"
                OUT="''${OUT:-$PWD/policy}"
                # CODEBASE: when set (e.g. http://127.0.0.1:12015) emit an
                # http:// update path instead of file://. Chrome's
                # force-install accepts a file:// forcelist at the POLICY
                # layer but refuses to *fetch/install* the CRX over file://
                # (docs/extension-install.md caveat 3, confirmed
                # empirically). The http:// served-from-localhost path is
                # the working remedy: the CRX is copied into $OUT next to
                # update.xml so one static server roots at $OUT.
                CODEBASE="''${CODEBASE:-}"
                test -f "$EXT/manifest.json" || { echo "no manifest at $EXT" >&2; exit 1; }
                test -f "$CRX" || { echo "no crx at $CRX (run pack-crx first)" >&2; exit 1; }
                mkdir -p "$OUT"
                read -r ID VER < <(python3 - "$EXT/manifest.json" <<'PY'
                import json,sys,base64,hashlib
                m=json.load(open(sys.argv[1]))
                k=m.get("key")
                if not k: sys.exit("manifest has no key -> ID is path-derived, not policy-installable")
                d=base64.b64decode(k); h=hashlib.sha256(d).hexdigest()[:32]
                print("".join(chr(ord('a')+int(c,16)) for c in h), m.get("version","0.0.0"))
                PY
                )
                if [ -n "$CODEBASE" ]; then
                  # web-serve update.xml + the crx from $OUT
                  install -Dm644 "$CRX" "$OUT/mcp-chrome.crx"
                  CRX_URL="$CODEBASE/mcp-chrome.crx"
                  UPD_URL="$CODEBASE/update.xml"
                else
                  CRX_URL="file://$CRX"
                  UPD_URL="file://$OUT/update.xml"
                fi
                cat > "$OUT/update.xml" <<XML
                <?xml version="1.0" encoding="UTF-8"?>
                <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
                  <app appid="$ID">
                    <updatecheck codebase="$CRX_URL" version="$VER"/>
                  </app>
                </gupdate>
                XML
                python3 - "$OUT/managed.json" "$ID" "$UPD_URL" <<'PY'
                import json,sys
                out,eid,upd=sys.argv[1:4]
                # ExtensionSettings + override_update_url is the only policy
                # that updates an already-installed self-hosted extension in
                # place (ExtensionInstallForcelist does not — see
                # docs/extension-install.md §5.3). This managed.json mirrors
                # the authoritative oleks/emmett:nixos/desktop.nix block.
                json.dump({"ExtensionSettings":{eid:{
                            "installation_mode":"force_installed",
                            "update_url":upd,
                            "override_update_url":True}}},
                          open(out,"w"),indent=2)
                PY
                echo "ID=$ID VER=$VER"
                echo "wrote $OUT/update.xml  $OUT/managed.json  (codebase=$CRX_URL)"
                echo "emmett forcelist must point at: $ID;$UPD_URL"
              '';
            }
          );
        };

        # Build with a pinned ID:
        #   nix build --impure --expr \
        #     '(builtins.getFlake (toString ./.)).packages.${builtins.currentSystem}.withKey "MIIBIjANBg..."'
        legacyPackages.withKey = chromeExtensionKey: mkExtension { inherit chromeExtensionKey; };
      }
    );
}
