#!/bin/sh
# The calibration face (art/calibrate/app.js): build/ataGlanceCal.wapp. `make calibrate`; run `make art`
# first so the frame images exist. Not shipped in the iPhone app: install it from the Mac with
# `hrtool install build/ataGlanceCal.wapp --phone … --token …`, then select it as the watchface.
set -e
HRTOOL=${HRTOOL:-hrtool}
dir=build/variants/ataGlanceCal
rm -rf "$dir" && mkdir -p "$dir/build/files/icons" "$dir/build/files/layout" "$dir/build/files/display_name"
cp art/calibrate/app.js "$dir/"
cp build/files/icons/pill72x24 build/files/icons/'!icon_lg' build/files/icons/'!icon_sm' "$dir/build/files/icons/"
cp build/files/display_name/theme_class "$dir/build/files/display_name/"
printf 'Calibration' > "$dir/build/files/display_name/display_name"
python3 -I art/layouts.py --calibrate "$dir/build/files/layout"
printf '{"identifier": "ataGlanceCal", "version": "1.0.0.0"}' > "$dir/build/app.json"
"$HRTOOL" build "$dir" | tail -1
cp "$dir/build/ataGlanceCal.wapp" build/
