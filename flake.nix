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
        mkExtension =
          {
            # base64 SPKI public key -> stable, path-independent extension ID.
            # null  => Chrome derives the ID from the load path (today's ad-hoc
            #          behaviour; the native-messaging allowed_origins must then
            #          match whatever ID that load path yields).
            chromeExtensionKey ? null,
          }:
          pkgs.stdenv.mkDerivation (finalAttrs: {
            pname = "chrome-mcp-extension";
            version = "1.0.0";
            inherit src;

            pnpmDeps = pkgs.fetchPnpmDeps {
              inherit (finalAttrs) pname version src;
              pnpm = pkgs.pnpm_10; # lockfile is v9.0 (pnpm 10); not default pnpm_11
              fetcherVersion = 2;
              hash = "sha256-fBCfTzwp/MYabu9duz9FQK+HbSiyQWD8rzJhndFO+Xk=";
            };

            nativeBuildInputs = [
              pkgs.nodejs_22
              pkgs.pnpm_10 # pnpmConfigHook runs `pnpm` from PATH — pin v10 here
              pkgs.pnpmConfigHook
            ];

            # better-sqlite3 / sharp belong to the native-server workspace, not
            # the extension; skip their native postinstall. wxt prepare is run
            # explicitly below.
            pnpmInstallFlags = [ "--ignore-scripts" ];

            env = lib.optionalAttrs (chromeExtensionKey != null) {
              CHROME_EXTENSION_KEY = chromeExtensionKey;
            };

            buildPhase = ''
              runHook preBuild
              export HOME=$TMPDIR
              export NODE_ENV=production
              export MODE=production

              # inject the from-source wasm artifacts the extension ships
              cp ${wasmSimd}/simd_math.js ${wasmSimd}/simd_math_bg.wasm \
                 app/chrome-extension/workers/

              pnpm --filter chrome-mcp-shared build
              pnpm --filter chrome-mcp-server exec wxt prepare
              pnpm --filter chrome-mcp-server build
              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall
              mkdir -p $out
              cp -r app/chrome-extension/.output/chrome-mv3/. $out/
              runHook postInstall
            '';

            doCheck = false;
            dontFixup = true;
          });
      in
      {
        packages = {
          default = mkExtension { };
          chrome-mcp-extension = mkExtension { };
          wasm-simd = wasmSimd;
          wasm-bindgen-cli = wasmBindgenCli;
        };

        # `nix run .#build` — nom-governed build in its own terminal.
        # Honors env overrides:
        #   TARGET   (default .#chrome-mcp-extension)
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
                TARGET="''${TARGET:-.#chrome-mcp-extension}"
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

        # Build with a pinned ID:
        #   nix build --impure --expr \
        #     '(builtins.getFlake (toString ./.)).packages.${builtins.currentSystem}.withKey "MIIBIjANBg..."'
        legacyPackages.withKey = chromeExtensionKey: mkExtension { inherit chromeExtensionKey; };
      }
    );
}
