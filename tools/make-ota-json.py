#!/usr/bin/env python3
# Writes the update list the LineageOS Updater reads for one update package.
#
#   tools/make-ota-json.py <ota.zip> <system.img> <download url> > <type>-<region>.json
#
# The system image gives the build date the phone compares against; the
# package's own date is the packaging time and would offer a phone its own
# build again. Needs debugfs, or root for an EROFS image, which has to be mounted.
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile


def is_erofs(image):
    with open(image, "rb") as f:
        f.seek(1024)
        return f.read(4) == b"\xe2\xe1\xf5\xe0"


def copy_out(image, files):
    if not is_erofs(image):
        for path, out in files:
            subprocess.run(["debugfs", "-R", f"dump {path} {out}", image],
                           check=True, capture_output=True)
        return
    with tempfile.TemporaryDirectory() as m:
        subprocess.run(["mount", "-t", "erofs", "-o", "loop,ro", image, m], check=True)
        try:
            for path, out in files:
                shutil.copyfile(m + path, out)
        finally:
            subprocess.run(["umount", m], check=True)


def system_props(image):
    props = {}
    with tempfile.TemporaryDirectory() as d:
        files = [("/system/build.prop", os.path.join(d, "0.prop")),
                 ("/system/product/etc/build.prop", os.path.join(d, "1.prop"))]
        copy_out(image, files)
        for _, out in files:
            with open(out) as f:
                props.update(line.rstrip("\n").split("=", 1) for line in f
                             if "=" in line and not line.startswith("#"))
    return props


def ota_metadata(package):
    with zipfile.ZipFile(package) as z:
        text = z.read("META-INF/com/android/metadata").decode()
    return dict(line.split("=", 1) for line in text.splitlines() if "=" in line)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def main():
    if len(sys.argv) != 4:
        sys.exit("usage: make-ota-json.py <ota.zip> <system.img> <download url>")
    package, image, url = sys.argv[1:]
    props = system_props(image)
    meta = ota_metadata(package)
    if meta.get("ota-type") != "AB":
        sys.exit(f"{package} is not an A/B package")
    update = {
        "datetime": int(props["ro.build.date.utc"]),
        "type": props["ro.lineage.releasetype"].lower(),
        "version": props["ro.lineage.build.version"],
        "files": [{
            "filename": os.path.basename(url),
            "sha256": sha256(package),
            "size": os.path.getsize(package),
            "url": url,
            "os_patch_level": meta["post-security-patch-level"],
            "os_sdk_level": int(meta["post-sdk-level"]),
            "ota_property_files": meta["ota-property-files"].strip(),
        }],
    }
    json.dump([update], sys.stdout, indent=2)
    print()


if __name__ == "__main__":
    main()
