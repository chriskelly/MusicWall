#!/usr/bin/env bash
set -euo pipefail

# App Store Connect requires the iOS 27 SDK for uploads from April 2027.
# The CI runner image must provide it; fail closed so a runner-image change
# cannot silently build or upload against an older SDK.
MIN_IOS_MAJOR=27

xcodebuild -version
SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
echo "iOS SDK: $SDK_VERSION"
SDK_MAJOR="${SDK_VERSION%%.*}"
case "$SDK_MAJOR" in
  ''|*[!0-9]*)
    echo "error: could not parse the iPhoneOS SDK version (${SDK_VERSION}); refusing to continue." >&2
    exit 1
    ;;
esac
if [[ "$SDK_MAJOR" -lt "$MIN_IOS_MAJOR" ]]; then
  echo "error: expected the iOS ${MIN_IOS_MAJOR} SDK or newer, got ${SDK_VERSION}." >&2
  exit 1
fi
