#!/bin/bash
# Stage an isolated bundle layout, then test the binary away from node_modules.
set -euo pipefail
cd "$(dirname "$0")"
usage="Usage: ./test-bundle.sh [node|bun] [Perl directory containing bin/perl and lib]"
runtime=${1-node}
perl_root=${2-../.build/perl-5.42.0/runtime}
case "$runtime" in
    -h|--help) echo "$usage"; exit 0 ;;
    node|bun) ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
if (( $# > 2 )); then echo "$usage" >&2; exit 2; fi
if [[ ! -x "$perl_root/bin/perl" || ! -d "$perl_root/lib" ]]; then
    echo "Missing bin/perl or lib under $perl_root. Run ./build-runtime.sh or pass a Perl directory." >&2
    exit 2
fi
node_modules/.bin/tsc --noEmit --strict --target es2022 --module nodenext --types node probe.ts
stage=$(mktemp -d "../.build/Metadata Probe $runtime.XXXXXX")
helpers="$stage/Contents/Helpers"
resources="$stage/Contents/Resources"
mkdir -p "$helpers" "$resources/exiftool"
if [[ $runtime == bun ]]; then
    bun --version
    bun build --compile --no-compile-autoload-dotenv --no-compile-autoload-bunfig \
        probe.ts --outfile "$helpers/DuckSortMetadataProbe"
else
    node_modules/.bin/esbuild probe.ts --platform=node --bundle --outfile="$stage/probe.cjs"
    (
        cd "$stage"
        echo '{"main":"probe.cjs","output":"Contents/Helpers/DuckSortMetadataProbe","disableExperimentalSEAWarning":true}' > sea.json
        ../node-v26.15.0-darwin-arm64/bin/node --build-sea=sea.json
    )
    codesign --force --sign - "$helpers/DuckSortMetadataProbe"
fi
codesign --verify --strict "$helpers/DuckSortMetadataProbe"
cp -R node_modules/exiftool-vendored.pl/bin/{lib,exiftool} "$resources/exiftool/"
mkdir -p "$resources/runtime/bin"
cp "$perl_root/bin/perl" "$resources/runtime/bin/"
rsync -a --exclude=CORE/ --exclude=pods/ --exclude="*.pod" "$perl_root/lib" "$resources/runtime/"
swiftc -module-cache-path ../.build/probe-cache PipeTest.swift -o "$stage/PipeTest"
sips -s format jpeg ../DuckSort/Resources/AppIcons/AppIcon-Light.png --out "$stage/source.jpg"
(
    cd "$stage"
    shasum -a 256 source.jpg > source.sha256
    ./PipeTest
    shasum -a 256 -c source.sha256
    du -sk Contents/Helpers Contents/Resources/* Contents
    ditto -c -k Contents helper.zip
    du -k helper.zip
)
