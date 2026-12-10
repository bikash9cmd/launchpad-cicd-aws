#!/usr/bin/env bash
# Build a Lambda deployment zip for Python 3.12 on arm64 (Graviton).
#
# Why --platform: your laptop may be macOS or x86, but Lambda runs Linux arm64.
# pip downloads Linux wheels so compiled packages (pydantic-core) work on Lambda.
#
# Usage: scripts/build.sh [app_dir] [output_zip]
set -euo pipefail

APP_DIR="${1:-app}"
OUT="${2:-dist/package.zip}"
BUILD_DIR="build/package"

rm -rf "$BUILD_DIR" && mkdir -p "$BUILD_DIR" "$(dirname "$OUT")"

python3 -m pip install --quiet \
  --platform manylinux2014_aarch64 --implementation cp --python-version 3.12 \
  --only-binary=:all: --target "$BUILD_DIR" \
  -r "$APP_DIR/requirements.txt"

# Copy source packages (everything except requirements.txt).
rsync -a --exclude requirements.txt --exclude '__pycache__' "$APP_DIR"/ "$BUILD_DIR"/

# Bake the build id (git SHA in CI) into the package. The app reports it on /version.
# Baking it in, instead of a Lambda env var, keeps Terraform and the pipeline from fighting.
echo "${APP_VERSION:-$(git rev-parse --short HEAD 2>/dev/null || echo dev)}" > "$BUILD_DIR/BUILD_VERSION"

OUT_ABS="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
rm -f "$OUT_ABS"
(cd "$BUILD_DIR" && zip -q -r -X "$OUT_ABS" .)
echo "Built $OUT ($(du -h "$OUT" | cut -f1))"
