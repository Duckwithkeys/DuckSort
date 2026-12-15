#!/bin/bash
# Stage an isolated bundle layout, then test the binary away from node_modules.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# != 0 ]]; then
    echo "Usage: ./test-bundle.sh   (run npm ci and ./build-runtime.sh first)"
    exit 0
fi
node_modules/.bin/tsc --noEmit --strict --target es2022 --module nodenext --types node probe.ts
stage=$(mktemp -d "../.build/Metadata Probe.XXXXXX")
helpers="$stage/Contents/Helpers"
resources="$stage/Contents/Resources"
mkdir -p "$helpers" "$resources/exiftool"
node_modules/.bin/esbuild probe.ts --platform=node --bundle --outfile="$stage/probe.cjs"
(
    cd "$stage"
    echo '{"main":"probe.cjs","output":"Contents/Helpers/DuckSortMetadataProbe","disableExperimentalSEAWarning":true}' > sea.json
    ../node-v26.15.0-darwin-arm64/bin/node --build-sea=sea.json
    codesign --force --sign - Contents/Helpers/DuckSortMetadataProbe
)
cp -R node_modules/exiftool-vendored.pl/bin/{lib,exiftool} "$resources/exiftool/"
mkdir -p "$resources/runtime/bin"
cp ../.build/perl-5.42.0/runtime/bin/perl "$resources/runtime/bin/"
rsync -a --exclude=CORE/ --exclude=pods/ --exclude="*.pod" ../.build/perl-5.42.0/runtime/lib "$resources/runtime/"
swiftc -module-cache-path ../.build/probe-cache PipeTest.swift -o "$stage/PipeTest"
sips -s format jpeg ../DuckSort/Resources/AppIcons/AppIcon-Light.png --out "$stage/source.jpg"
(
    cd "$stage"
    shasum -a 256 source.jpg > source.sha256
    ./PipeTest
    shasum -a 256 -c source.sha256
    du -sh Contents/Helpers Contents/Resources/*
    ditto -c -k Contents helper.zip
    du -h helper.zip
)
