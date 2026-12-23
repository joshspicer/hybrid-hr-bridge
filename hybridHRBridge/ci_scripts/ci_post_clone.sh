#!/bin/sh
# Xcode Cloud runs this after cloning: embeds the commit hash in the app (App/GitCommit.swift),
# so Settings and the logs say exactly which commit a TestFlight build is.
set -e
cd "$(dirname "$0")/.."
GIT_COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "unknown")
OUTPUT_FILE="hybridHRBridge/App/GitCommit.swift"
sed -i '' "s/static let hash: String = \".*\"/static let hash: String = \"$GIT_COMMIT\"/" "$OUTPUT_FILE"
grep -q "\"$GIT_COMMIT\"" "$OUTPUT_FILE"
echo "Embedded commit $GIT_COMMIT"
