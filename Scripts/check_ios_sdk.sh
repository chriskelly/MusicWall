#!/usr/bin/env bash
set -euo pipefail

# App Store Connect requires the iOS 27 SDK for uploads from April 2027.
# The CI runner image must provide it; fail closed so a runner-image change
# cannot silently build or upload against an older SDK.
min_ios_major=27

xcodebuild -version
sdk_version="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iOS SDK: $sdk_version"
sdk_major="${sdk_version%%.*}"
case "$sdk_major" in
  ''|*[!0-9]*)
    echo "error: could not parse the iPhoneOS SDK version (${sdk_version}); refusing to continue." >&2
    exit 1
    ;;
esac
if [ "$sdk_major" -lt "$min_ios_major" ]; then
  echo "error: expected the iOS ${min_ios_major} SDK or newer, got ${sdk_version}." >&2
  exit 1
fi
