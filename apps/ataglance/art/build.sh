#!/bin/sh
# Builds the face's art and every design (art/layouts.py VARIANTS) as its own watch app, so a face never
# carries another design's layouts. `make art` runs it, from apps/ataglance:
#   1. frame images: layouts.py --frames → shapes.swift draws them at 4× → hrtool icon converts each
#   2. the default design's layouts into build/files/layout (for make test / run)
#   3. per design: a copy of the project with its layouts, identifier and name → build/<identifier>.wapp
# (Status icons are separate: art/README.md.)
set -e
HRTOOL=${HRTOOL:-hrtool}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

python3 -I art/layouts.py --frames
swift art/shapes.swift "$tmp" >/dev/null
rm -f build/files/icons/pill* build/files/icons/card* build/files/icons/blank*
python3 -I - "$HRTOOL" "$tmp" <<'PY'
import json, subprocess, sys
hrtool, tmp = sys.argv[1:]
for f in json.load(open("art/frames.json")):
    subprocess.run([hrtool, "icon", "%s/%s.png" % (tmp, f["name"]), "build/files/icons/" + f["name"],
                    "--size", "%dx%d" % (f["w"], f["h"])], check=True, capture_output=True)
PY

python3 -I art/layouts.py joined build/files/layout

python3 -I -c 'import sys; sys.path.insert(0, "art"); import layouts
for k, (i, t) in layouts.VARIANTS.items(): print(k, i, t)' | while read -r variant id title; do
    dir=build/variants/$id
    rm -rf "$dir" && mkdir -p "$dir/build"
    cp app.js "$dir/" && cp -R build/files "$dir/build/files" && rm -rf "$dir/build/files/code"
    python3 -I art/layouts.py "$variant" "$dir/build/files/layout"
    printf '{"identifier": "%s", "version": "1.1.0.0"}' "$id" > "$dir/build/app.json"
    printf '%s' "$title" > "$dir/build/files/display_name/display_name"
    "$HRTOOL" build "$dir" | tail -1
    cp "$dir/build/$id.wapp" "build/$id.wapp"
done
