#!/bin/bash
# Assemble a native, relocatable runtime for the Xcode app and integration tests.
set -euo pipefail
cd "$(dirname "$0")"
if (( $# )); then
    echo "Usage: ./prepare-stamping.sh   (downloads pinned sources and builds for this Mac)"
    exit 0
fi
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
mkdir -p ../.build
cd ../.build
fetch() {
    if [[ ! -f "$2" ]]; then
        curl --fail --location --silent --show-error "$1" -o "$2.part"
        mv "$2.part" "$2"
    fi
}
fetch https://www.cpan.org/src/5.0/perl-5.42.0.tar.gz perl.tar.gz
echo 'e093ef184d7f9a1b9797e2465296f55510adb6dab8842b0c3ed53329663096dc  perl.tar.gz' | shasum -a 256 -c -
fetch https://registry.npmjs.org/exiftool-vendored.pl/-/exiftool-vendored.pl-13.65.0.tgz exiftool-13.65.0.tgz
if [[ $(openssl dgst -sha512 -binary exiftool-13.65.0.tgz | openssl base64 -A) != 'EtW2o8ZoysjzHdk/Ag9d1zmuUuHD7YOjB+s30VUpq8PXdCuMZ7iKUJN5eqhOETfUhu3naIhbsvdeT58CTz0LdQ==' ]]; then
    echo "ExifTool archive failed SHA-512 verification" >&2
    exit 1
fi
destination="$PWD/StampRuntime"
work=$(mktemp -d "$PWD/stamping-build.XXXXXXXX")
root="$work/StampRuntime/Resources/Stamping"
helpers="$work/StampRuntime/Helpers"
echo "Building in $work"
tar xzf exiftool-13.65.0.tgz -C "$work"
tar xzf perl.tar.gz -C "$work"
cd "$work/perl-5.42.0"
trap 'tail -30 "$work/build.log" >&2' ERR
sh Configure -des -Duserelocatableinc -Uusedl -Dprefix="$work/local" > "$work/build.log" 2>&1
make -j8 OPTIMIZE="-Oz -flto" LDFLAGS="-fstack-protector-strong -flto -Wl,-dead_strip" miniperl >> "$work/build.log" 2>&1
trap - ERR
mkdir -p "$helpers" "$root/lib/"{Exporter,File,warnings} "$root/exiftool"
strip -o "$helpers/miniperl" miniperl
codesign --force --sign - "$helpers/miniperl"
cp Artistic Copying README "$root/"
for module in strict warnings warnings/register vars File/Basename overload overloading; do
    cp "lib/$module.pm" "$root/lib/$module.pm"
done
cp dist/Exporter/lib/Exporter.pm "$root/lib/"
cp dist/Exporter/lib/Exporter/Heavy.pm "$root/lib/Exporter/"
cp -R "$work/package/bin/"{lib,exiftool} "$work/package/LICENSE" "$root/exiftool/"
"$helpers/miniperl" -f -e 'BEGIN { @INC = (shift) } $0 = shift; do $0; die $@ if $@' "$root/lib" "$root/exiftool/exiftool" -config '' -ver
if [[ -d "$destination" ]]; then mv "$destination" "$work/previous"; fi
mv "$work/StampRuntime" "$destination"
