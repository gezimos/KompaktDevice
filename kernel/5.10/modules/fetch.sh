#!/bin/bash
# Fetch the out-of-tree modules at the commits in manifest and apply patches/<name>/*.patch.
# usage: fetch.sh <top dir>     the sources land in <top>/vendor/mediatek/kernel_modules/
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=${1:?usage: fetch.sh <top dir>}
BASE=$TOP/vendor/mediatek/kernel_modules

while read -r name path repo sha sub; do
    case $name in ''|'#'*) continue;; esac
    out=$BASE/$path
    if [ -n "$sub" ]; then src=$TOP/.src/$name; else src=$out; fi
    mkdir -p "$src"
    [ -d "$src/.git" ] || {
        git -C "$src" init -q
        git -C "$src" remote add origin "$repo"
    }
    if [ -n "$sub" ]; then
        git -C "$src" config core.sparseCheckout true
        printf '/%s\n' "$sub" > "$src/.git/info/sparse-checkout"
    fi
    git -C "$src" fetch -q --depth 1 --filter=blob:none origin "$sha"
    git -C "$src" checkout -q -f FETCH_HEAD
    if [ -n "$sub" ]; then
        rm -rf "$out"; mkdir -p "$(dirname "$out")"; cp -r "$src/$sub" "$out"
    fi
    for p in "$HERE"/patches/"$name"/*.patch; do
        [ -e "$p" ] || continue
        patch -d "$out" -p1 -N < "$p"
    done
done < "$HERE/manifest"
