#!/bin/bash
# Build the Apple Silicon runtime for testing the metadata helper in isolation.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# != 0 ]]; then
    echo "Usage: ./build-runtime.sh   (downloads and verifies Node and Perl into ../.build)"
    exit 0
fi
mkdir -p ../.build
cd ../.build
fetch() {
    local url=$1 archive=$2 digest=$3
    if [[ ! -f "$archive" ]]; then
        curl -fSL "$url" -o "$archive.part"
        mv "$archive.part" "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 -c -
}
fetch https://nodejs.org/dist/v26.15.0/node-v26.15.0-darwin-arm64.tar.gz node.tar.gz 6de622de10ad1bd66a25d6d5d9cef09aafc9b9985a79e83dfa0d52f0c93be406
fetch https://www.cpan.org/src/5.0/perl-5.42.0.tar.gz perl.tar.gz e093ef184d7f9a1b9797e2465296f55510adb6dab8842b0c3ed53329663096dc
tar xzf node.tar.gz node-v26.15.0-darwin-arm64/{bin/node,LICENSE}
tar xzf perl.tar.gz
cd perl-5.42.0
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
trap 'tail -40 ../perl-build.log' ERR
sh Configure -des -Dprefix="$PWD/runtime" -Duserelocatableinc -Uusedl -Dman1dir=none -Dman3dir=none > ../perl-build.log 2>&1
make -j 8 >> ../perl-build.log 2>&1
make install >> ../perl-build.log 2>&1
