#!/bin/bash
# Makes the product image for our packages: only a build.prop. KompaktOS never mounts product
# (skip_mount.cfg), and Mudita's holds 270 MB of MuditaOS apps, 100 MB of every package.
# MuditaOS updates write their own product again.
#
#   tools/make-empty-product.sh <out.img>
set -euo pipefail
OUT=${1:?usage: make-empty-product.sh <out.img>}
[ -e "$OUT" ] && { echo "$OUT exists" >&2; exit 1; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
mkdir -p "$W/p/etc"
cat > "$W/p/etc/build.prop" <<'P'
# KompaktOS keeps its product files in /system/product
ro.product.product.brand=Mudita
ro.product.product.device=Kompakt
ro.product.product.manufacturer=Mudita
ro.product.product.model=Kompakt
ro.product.product.name=Kompakt
P
mke2fs -q -t ext4 -b 4096 -O ^has_journal,^metadata_csum,^64bit,^resize_inode -m 0 -E root_owner=0:0 \
    -d "$W/p" "$OUT" 256
e2fsck -fn "$OUT" > /dev/null 2>&1 || { echo "bad image" >&2; exit 1; }
echo "PRODUCT_OK $(stat -c %s "$OUT") bytes"
