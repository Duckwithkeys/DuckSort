#!/bin/bash
# Rebuild the bootstrap interpreter for the standalone ExifTool stamping probe.
set -euo pipefail
cd "$(dirname "$0")"
if (( $# )); then
    echo "Usage: ./build-miniperl.sh   (run ./build-runtime.sh first)"
    exit 0
fi
cd ../.build
if [[ ! -f perl-5.42.0/Makefile ]]; then
    echo "Missing configured Perl tree. Run ./build-runtime.sh first." >&2
    exit 1
fi
work=$(mktemp -d "$PWD/miniperl.XXXXXXXX")
echo "Building in $work"
cp -R perl-5.42.0 "$work/src"
cd "$work/src"
# Recompile core objects because make does not track compiler flag changes.
touch perl.h
make -j8 OPTIMIZE="-Oz -flto" LDFLAGS="-fstack-protector-strong -flto -Wl,-dead_strip" miniperl > ../compile.log 2>&1 || {
    tail -30 ../compile.log >&2
    exit 1
}
mkdir -p ../runtime/lib/{Exporter,File,warnings}
strip -o ../runtime/perl miniperl
codesign --force --sign - ../runtime/perl
codesign --verify --strict ../runtime/perl
for module in strict warnings warnings/register vars Exporter Exporter/Heavy File/Basename overload overloading; do
    cp "lib/$module.pm" "../runtime/lib/$module.pm"
done
cd ..
ditto -c -k runtime runtime.zip
du -sk runtime/perl runtime/lib runtime runtime.zip
