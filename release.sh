#!/bin/sh
# Build the release zips for Vellum / GitHub releases.
#   ./release.sh 1.0.0
#     -> release/ao3-1.0.0-arm64.zip  (Paper Pro / Move / Pure)
#        release/ao3-1.0.0-armv7.zip  (reMarkable 1 / 2)
#     and prints their sha512 sums.
set -e
cd "$(dirname "$0")"
VER=${1:?usage: $0 <version>}

STAGE=$(mktemp -d)
mkdir -p release

for ARCH in arm64 armv7; do
	./build.sh "$ARCH"
	OUT="release/ao3-$VER-$ARCH.zip"
	rm -f "$OUT"
	rm -rf "$STAGE/ao3-$VER"
	mkdir -p "$STAGE/ao3-$VER"
	cp -a "dist-$ARCH/ao3-rm/." "$STAGE/ao3-$VER/"
	python3 - "$STAGE" "$VER" "$OUT" <<'EOF'
import os, sys, zipfile
stage, ver, out = sys.argv[1], sys.argv[2], sys.argv[3]
root = os.path.join(stage, "ao3-" + ver)
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for dp, dn, fn in os.walk(root):
        dn.sort()
        for f in sorted(fn):
            full = os.path.join(dp, f)
            arc = "ao3-" + ver + "/" + os.path.relpath(full, root)
            zi = zipfile.ZipInfo(arc)
            zi.external_attr = (os.stat(full).st_mode & 0o777) << 16  # keep the exec bit
            with open(full, "rb") as src:
                z.writestr(zi, src.read())
print("wrote", out)
EOF
done

rm -rf "$STAGE"
sha512sum "release/ao3-$VER-arm64.zip" "release/ao3-$VER-armv7.zip"
