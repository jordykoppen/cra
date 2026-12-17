#!/bin/bash
# Builds libghostty, the terminal engine of terminal tabs, from the pinned Ghostty release into vendor/ghostty
# (GHOSTTY_DIR overrides): lib/libghostty.a, include/ghostty.h, and share/ (themes, shell integration, terminfo),
# which scripts/dev.sh and scripts/build.sh copy into the app's Resources. Safe to re-run; skips what is there.
#
# libghostty's embedding API (ghostty.h, what Ghostty's own Mac app uses) has no stable release of its own, so the
# version is pinned and moved on purpose. Building needs Zig (GHOSTTY_VERSION's minimum, 0.17 for 1.4.0): `zig` on
# PATH, or Nix (`nix shell nixpkgs#zig`). The source goes to vendor/ghostty-src, with Cra's fixes to it applied
# (engine/ghostty-patches/*.patch, in name order).
set -euo pipefail
cd "$(dirname "$0")/.."

GHOSTTY_VERSION="${GHOSTTY_VERSION:-1.4.0}"
DIR="${GHOSTTY_DIR:-vendor/ghostty}"
SRC="vendor/ghostty-src"
PATCHES=(engine/ghostty-patches/*.patch)
STAMP="v${GHOSTTY_VERSION}-$(uname -m)-$(cat "${PATCHES[@]}" 2>/dev/null | shasum | cut -c1-12)"

if [ -f "$DIR/lib/libghostty.a" ] && [ "$(cat "$DIR/.cra-source" 2>/dev/null)" = "$STAMP" ]; then
  exit 0
fi

if [ "$(git -C "$SRC" describe --tags --exact-match 2>/dev/null)" != "v${GHOSTTY_VERSION}" ]; then
  rm -rf "$SRC"
  git clone --quiet --depth 1 --branch "v${GHOSTTY_VERSION}" https://github.com/ghostty-org/ghostty.git "$SRC"
fi
# The pinned source plus the patches, whatever an earlier run left in it.
git -C "$SRC" checkout --quiet -- .
for p in "${PATCHES[@]}"; do
  [ -f "$p" ] && git -C "$SRC" apply "$PWD/$p"
done

ZIG=(zig)
if ! command -v zig >/dev/null; then
  command -v nix >/dev/null || { echo "fetch-ghostty.sh: building libghostty needs Zig (brew install zig, or Nix)" >&2; exit 1; }
  ZIG=(nix shell nixpkgs#zig --command zig)
fi

echo "Building libghostty ${GHOSTTY_VERSION} (a few minutes the first time)..."
(cd "$SRC" && "${ZIG[@]}" build -Doptimize=ReleaseFast -Demit-xcframework=true -Dxcframework-target=native \
  -Demit-macos-app=false)

XC="$SRC/macos/GhosttyKit.xcframework/macos-$(uname -m)"
rm -rf "$DIR"
mkdir -p "$DIR/lib" "$DIR/include" "$DIR/share"
cp "$XC/libghostty-internal.a" "$DIR/lib/libghostty.a"
cp "$XC/Headers/ghostty.h" "$DIR/include/ghostty.h"
cp -R "$SRC/zig-out/share/ghostty" "$SRC/zig-out/share/terminfo" "$DIR/share/"
cp "$SRC/LICENSE" "$DIR/LICENSE"
echo "$STAMP" > "$DIR/.cra-source"
echo "libghostty ready: $DIR"
