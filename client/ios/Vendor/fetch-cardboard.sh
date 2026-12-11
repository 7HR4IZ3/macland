#!/bin/sh
# Fetches the Google Cardboard SDK (Apache-2.0) into Vendor/cardboard, pinned to a release tag.
# The app compiles its C++/Objective-C sources directly (target "Cardboard" in project.yml);
# Cardboard/cardboard_device.pb.h replaces the SDK's Protobuf-C++ dependency.
set -eu
TAG=v1.36.0
DIR="$(cd "$(dirname "$0")" && pwd)/cardboard"
if [ -f "$DIR/.macland-tag" ] && [ "$(cat "$DIR/.macland-tag")" = "$TAG" ]; then exit 0; fi
rm -rf "$DIR"
git clone --quiet --depth 1 --branch "$TAG" https://github.com/googlevr/cardboard.git "$DIR"
echo "$TAG" > "$DIR/.macland-tag"
echo "Cardboard SDK $TAG fetched into $DIR"
