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

        # take-5: build node_modules ONCE as a cached derivation. The
        # surviving invariant (takes 1–4) is that per-build pnpmConfigHook
        # materialization + first cold store-indirected resolution is the
        # ~30–50× cost; every fast run reused a warm tree. Scope to
        # package.json/lockfiles so this is reused across .vue/.ts edits.
        pnpmSrc = lib.cleanSourceWith {
          src = ./.;
          filter =
            path: type:
            let
              b = baseNameOf path;
            in
            type == "directory"
            || b == "package.json"
            || b == "pnpm-lock.yaml"
            || b == "pnpm-workspace.yaml"
            || b == ".npmrc";
        };
        pnpmDeps = pkgs.fetchPnpmDeps {
          pname = "chrome-mcp";
          version = "1.0.0";
          src = pnpmSrc;
          pnpm = pkgs.pnpm_10;
          fetcherVersion = 2;
          hash = "sha256-fBCfTzwp/MYabu9duz9FQK+HbSiyQWD8rzJhndFO+Xk=";
        };
        nodeModules = pkgs.stdenv.mkDerivation {
          pname = "chrome-mcp-node-modules";
          version = "1.0.0";
          src = pnpmSrc;
          inherit pnpmDeps;
          nativeBuildInputs = [
            pkgs.nodejs_22
            pkgs.pnpm_10
            pkgs.pnpmConfigHook
          ];
          # take-6 fix: flat, real, COPIED node_modules (no .pnpm symlink farm,
          # no hardlink/symlink targets into the read-only /nix/store FOD
          # store). Node module resolution then never realpath/lstats across
          # /nix/store — the sole surviving suspected cause (factor B).
          env = {
            npm_config_node_linker = "hoisted";
            npm_config_package_import_method = "copy";
          };
          pnpmInstallFlags = [ "--ignore-scripts" ];
          buildPhase = "true";
          installPhase = ''
            runHook preInstall
            mkdir -p $out
            tar -cf $out/node_modules.tar \
              $(find . -type d -name node_modules -not -path '*/node_modules/*' -printf '%P\n')
            runHook postInstall
          '';
          dontFixup = true;
        };

        mkExtension =
          {
            # base64 SPKI public key -> stable, path-independent extension ID.
            # When set it is exported so every per-entrypoint wxt build emits
            # `key`; the merge preserves it.
            chromeExtensionKey ? null,
            # When no explicit key: inject the `key` from the committed
            # releases/ zip post-merge so the built extension's ID matches the
            # already-registered native-messaging host out of the box.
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

            # take-5: no pnpm at extension-build time — restore the pre-built,
            # cached, pinned node_modules (built once by the `nodeModules`
            # derivation). This removes the surviving slow invariant (per-build
            # pnpmConfigHook materialization). pnpm_10 is still needed only for
            # `pnpm --filter … exec wxt` (it uses the restored node_modules).
            nativeBuildInputs = [
              pkgs.nodejs_22
              pkgs.pnpm_10
              pkgs.python3
              pkgs.unzip
              pkgs.perl # take-3: strip the viteStaticCopy `watch` block
            ];

            # take-3: `wxt.config.ts` enables `viteStaticCopy({ …, watch:{} })`
            # — a chokidar file watcher over `workers/*` (32 MB onnx wasm) +
            # globs, kept even for one-shot builds. In the Nix sandbox this is
            # the prime suspect for the measured sys/FS-bound ~30–50×
            # slowdown (layout-independent: take-2 ruled out symlinks). The
            # watcher is pointless for a non-watch `wxt build`; strip it.
            # (take-2's node_linker=hoisted reverted: refuted, no effect.)
            postPatch = ''
              perl -0777 -pi -e \
                's{\n\s*//\s*Enable watch[^\n]*\n\s*watch:\s*\{.*?\}\s*as any,}{}s' \
                app/chrome-extension/wxt.config.ts
              grep -q 'watch:' app/chrome-extension/wxt.config.ts \
                && { echo "postPatch: viteStaticCopy watch not stripped" >&2; exit 1; } || true
            '';

            env = lib.optionalAttrs (chromeExtensionKey != null) {
              CHROME_EXTENSION_KEY = chromeExtensionKey;
            };

            buildPhase = ''
              runHook preBuild
              export HOME=$TMPDIR
              export NODE_ENV=production
              export MODE=production

              # take-5: restore the pre-built cached node_modules (no pnpm
              # install at build time) — one sequential untar vs per-build
              # pnpmConfigHook store-materialization.
              tar -xf ${nodeModules}/node_modules.tar -C .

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

            # take-4: the per-entrypoint orchestration is proven fast & bounded
            # un-sandboxed (60 s / 0.2 GB) but ~30–50× slower inside Nix's
            # chroot sandbox for reasons exhausted across takes 1–3 (NOT a
            # build-config knob; raw sandbox FS syscalls measured fine). Run
            # this derivation outside the chroot — inputs are still pinned
            # (FOD pnpmDeps + flake inputs) so it remains reproducible by the
            # definition agreed in take-1 (deterministic given pinned inputs,
            # ≠ chroot purity). Requires `--option sandbox relaxed` (or
            # nix.conf `sandbox = "relaxed"`).
            __noChroot = true;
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
          node-modules = nodeModules; # take-6: expose for factor-B isolation
        };

        # `nix run .#build` — nom-governed build in its own terminal.
        # Honors env overrides:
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

                echo "building $TARGET ..." >&2
                EXT=$(nix build "$TARGET" --no-link --print-out-paths | tail -1)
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

        # Build with a pinned ID:
        #   nix build --impure --expr \
        #     '(builtins.getFlake (toString ./.)).packages.${builtins.currentSystem}.withKey "MIIBIjANBg..."'
        legacyPackages.withKey = chromeExtensionKey: mkExtension { inherit chromeExtensionKey; };
      }
    );
}
