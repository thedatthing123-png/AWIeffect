#!/usr/bin/env bash
set -euo pipefail

version='2.49.1'
sha256='85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b'
destination="$(mktemp -d "$RUNNER_TEMP/xcodegen.XXXXXX")"
archive="$destination/xcodegen.zip"

curl --fail --silent --show-error --location --retry 3 --max-time 120 \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip" -o "$archive"
printf '%s  %s\n' "$sha256" "$archive" | shasum -a 256 -c -
unzip -q "$archive" -d "$destination"
"$destination/xcodegen/bin/xcodegen" --version
printf '%s\n' "$destination/xcodegen/bin" >> "$GITHUB_PATH"
