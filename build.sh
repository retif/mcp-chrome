#!/usr/bin/env bash
# nom-governed build of the Chrome MCP extension flake.
# Run in its own terminal:  ./build.sh   (or:  nix run .#build)
#
# Env overrides:
#   TARGET   nix attr to build      (default: .#default = wasm-simd, viable;
#            .#chrome-mcp-extension is KNOWN-BROKEN, see oleks/flake-hub#1)
#   OUT_LINK result symlink path    (default: result-ext)
#   SUBS     substituter override   (default: https://cache.nixos.org,
#            empty by default = use system substituters incl. NCPS. Only
#            set SUBS=https://cache.nixos.org if NCPS is down again.)
#   CHROME_EXTENSION_KEY  base64 SPKI pubkey -> pinned, path-independent ID
set -euo pipefail
cd "$(dirname "$0")"

TARGET="${TARGET:-.#default}"
OUT_LINK="${OUT_LINK:-result-ext}"
SUBS="${SUBS-}"

if [ -n "${CHROME_EXTENSION_KEY:-}" ]; then
  echo "note: pinned-ID build via CHROME_EXTENSION_KEY" >&2
  args=(build --impure --out-link "$OUT_LINK" --expr
    "(builtins.getFlake (toString ./.)).legacyPackages.\${builtins.currentSystem}.withKey \"$CHROME_EXTENSION_KEY\"")
else
  args=(build "$TARGET" --out-link "$OUT_LINK")
fi
[ -n "$SUBS" ] && args+=(--option substituters "$SUBS"
                         --option extra-substituters ""
                         --option trusted-substituters "")

command -v nom >/dev/null 2>&1 && runner=(nom) || runner=(nix run nixpkgs#nix-output-monitor --)
echo "+ ${runner[*]} ${args[*]}" >&2
exec "${runner[@]}" "${args[@]}"
