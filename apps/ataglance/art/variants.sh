#!/bin/sh
# Builds every design in art/layouts.py VARIANTS as its own watch app (own identifier, own layouts, the
# same app.js), so each face stays as small as one design: build/<identifier>.wapp.
#   sh art/variants.sh            (from apps/ataglance; `make variants` / `make bundle` run it)
set -e
HRTOOL=${HRTOOL:-hrtool}
python3 -I -c 'import sys; sys.path.insert(0, "art"); import layouts
for k, (i, t) in layouts.VARIANTS.items(): print(k, i, t)' | while read -r variant id title; do
    dir=build/variants/$id
    rm -rf "$dir" && mkdir -p "$dir"
    cp app.js "$dir/" && cp -R build/files "$dir/files.tmp"
    mkdir -p "$dir/build" && mv "$dir/files.tmp" "$dir/build/files" && rm -rf "$dir/build/files/code"
    python3 -I art/layouts.py "$variant" "$dir/build/files/layout" >/dev/null
    printf '{"identifier": "%s", "version": "1.1.0.0"}' "$id" > "$dir/build/app.json"
    printf '%s' "$title" > "$dir/build/files/display_name/display_name"
    "$HRTOOL" build "$dir" | tail -1
    cp "$dir/build/$id.wapp" "build/$id.wapp"
done
python3 -I art/layouts.py >/dev/null # leave the default design in build/files/layout for make test/run
