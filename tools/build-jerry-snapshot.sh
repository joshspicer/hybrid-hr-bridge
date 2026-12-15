#!/bin/bash
# Builds JerryScript v2.1.0's `jerry-snapshot` — the compiler the Fossil Hybrid HR firmware expects for
# app code (Fossil-HR-SDK README: "jerryscript and jerryscript-snapshot … both v2.1.0").
#
# No cmake needed: compiles the sources directly with the system C compiler using the same options
# CMake would use for `--jerry-cmdline-snapshot=on` with the default es5.1 profile and 16-bit
# compressed pointers (the defaults; the watch firmware rejects snapshots built with other options).
#
# Usage: tools/build-jerry-snapshot.sh [install-dir]   (default: ~/.local/bin)
set -euo pipefail

PREFIX="${1:-$HOME/.local/bin}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "› Fetching JerryScript v2.1.0"
git clone --quiet --depth 1 --branch v2.1.0 https://github.com/jerryscript-project/jerryscript.git "$WORK/jerry"
J="$WORK/jerry"

# configure_file(config.h jerryscript-config.h @ONLY) with no modified options.
mkdir -p "$WORK/gen"
sed 's/@JERRY_BUILD_CFG@/JerryScript configuration/' "$J/jerry-core/config.h" > "$WORK/gen/jerryscript-config.h"

INCLUDES=(-I"$WORK/gen" -I"$J/jerry-port/default/include")
while IFS= read -r d; do INCLUDES+=(-I"$d"); done < <(find "$J/jerry-core" -type d)

DEFINES=(-DJERRY_ES2015=0 -DJERRY_SNAPSHOT_SAVE=1 -DJERRY_NDEBUG -DJERRY_COMMIT_HASH='" (v2.1.0)"')

echo "› Compiling"
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$J/jerry-core" "$J/jerry-port/default" -name '*.c')
SOURCES+=("$J/jerry-main/main-unix-snapshot.c" "$J/jerry-main/cli.c")

cc -std=c99 -Os -w -fno-builtin -fno-stack-protector "${DEFINES[@]}" "${INCLUDES[@]}" "${SOURCES[@]}" -lm \
   -o "$WORK/jerry-snapshot"

mkdir -p "$PREFIX"
install -m 755 "$WORK/jerry-snapshot" "$PREFIX/jerry-snapshot"
echo "✓ Installed $PREFIX/jerry-snapshot"
case ":$PATH:" in *":$PREFIX:"*) ;; *) echo "  (add $PREFIX to your PATH, or pass --jerry to hrtool)";; esac
