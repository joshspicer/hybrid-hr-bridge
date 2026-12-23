#!/bin/sh
# Xcode Cloud runs this before each xcodebuild. The app's test plans can't include FossilKit's
# tests (the package is outside this folder), so test builds run them here first.
set -e
[ "$CI_XCODEBUILD_ACTION" = "build-for-testing" ] || exit 0
cd "$(dirname "$0")/../../FossilKit"
swift test
