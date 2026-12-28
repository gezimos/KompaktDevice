#!/bin/bash
# Turns a finished ext4 system or vendor image into EROFS: about half the size, read-only.
# Needs the 5.10 kernel (4.19 has no EROFS) and root, for the loop mounts. Every file is compared
# with the ext4 image afterwards: contents, owner, mode, time and extended attributes (SELinux labels).
#
#   tools/make-erofs.sh <lineage tree> <in ext4.img> <out erofs.img>
set -euo pipefail
U='usage: make-erofs.sh <lineage tree> <in ext4.img> <out erofs.img>'
L=${1:?$U}; IN=${2:?$U}; OUT=${3:?$U}
[ -e "$OUT" ] && { echo "$OUT exists" >&2; exit 1; }
W=$(mktemp -d); mkdir "$W/a" "$W/b"
trap 'umount "$W/a" 2>/dev/null || true; umount "$W/b" 2>/dev/null || true; rmdir "$W/a" "$W/b" "$W" || true' EXIT
mount -t ext4 -o loop,ro,noload "$IN" "$W/a"
# Android's compressor and its list of files to leave as they are: apex files are mounted themselves
"$L/out/host/linux-x86/bin/mkfs.erofs" --quiet -zlz4hc,9 -C16384 --preserve-mtime \
    --compress-hints="$L/build/make/target/product/generic/erofs_compress_hints.txt" "$OUT" "$W/a"
mount -t erofs -o loop,ro "$OUT" "$W/b"
python3 -I - "$W/a" "$W/b" <<'EOF' || { echo "EROFS_FAILED" >&2; exit 1; }
import concurrent.futures, filecmp, os, stat, sys
A, B = sys.argv[1:]

def tree(root):
    out = ['.']
    for d, dirs, files in os.walk(root):
        out += [os.path.relpath(os.path.join(d, n), root) for n in dirs + files]
    return sorted(out)

def meta(p):
    s = os.lstat(p)
    x = {n: os.getxattr(p, n, follow_symlinks=False) for n in os.listxattr(p, follow_symlinks=False)}
    size = s.st_size if stat.S_ISREG(s.st_mode) else 0
    return s.st_mode, s.st_uid, s.st_gid, size, int(s.st_mtime), s.st_rdev, x, \
        os.readlink(p) if stat.S_ISLNK(s.st_mode) else ''

def check(n):
    a, b = os.path.join(A, n), os.path.join(B, n)
    if meta(a) != meta(b):
        return f'{n}: {meta(a)} != {meta(b)}'
    if stat.S_ISREG(os.lstat(a).st_mode) and not filecmp.cmp(a, b, shallow=False):
        return f'{n}: contents'

names = tree(A)
if names != tree(B):
    sys.exit(f'file lists differ: {sorted(set(names) ^ set(tree(B)))[:10]}')
with concurrent.futures.ThreadPoolExecutor(8) as ex:
    bad = [r for r in ex.map(check, names) if r]
labels = sum('security.selinux' in os.listxattr(os.path.join(B, n), follow_symlinks=False) for n in names)
print(*bad[:10], sep='\n', end='\n' if bad else '')
print(f'EROFS_SAME={len(names) - len(bad)} of {len(names)}, {labels} labelled')
sys.exit(bool(bad))
EOF
echo "EROFS_OK $(stat -c %s "$IN") -> $(stat -c %s "$OUT")"
