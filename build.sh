#!/bin/zsh
# build.sh - builds the app (arm64e) for the test devices; prints only errors and the result line
cd "$(dirname "$0")"
tools/make_source.py source --inline jinsb/default_source.json >/dev/null || exit 1
tools/make_stay.py || exit 1
xcodebuild -project jinsb.xcodeproj -scheme jinsb -configuration Debug -sdk iphoneos -derivedDataPath build \
  DEVELOPMENT_TEAM=${TEAM:-76QDYF5NP6} PRODUCT_BUNDLE_IDENTIFIER=${BID:-com.34306.jinsb} ARCHS=arm64e ONLY_ACTIVE_ARCH=NO \
  -allowProvisioningUpdates build 2>&1 | grep -E " error:|BUILD (SUCCEEDED|FAILED)"
