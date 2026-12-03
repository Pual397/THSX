#!/bin/sh
# 把 shared/ 的实现同步到各个壳工程的 Shared/（CI 与本地共用）
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHARED="$ROOT/shared"

for shell in diag clean; do
    DEST="$ROOT/$shell/Shared"
    rm -rf "$DEST"
    mkdir -p "$DEST"
    cp "$SHARED"/*.h "$DEST"/
    cp "$SHARED"/*.m "$DEST"/
    echo "sync -> $shell/Shared ($(ls -1 "$DEST" | wc -l | tr -d ' ') files)"
done
