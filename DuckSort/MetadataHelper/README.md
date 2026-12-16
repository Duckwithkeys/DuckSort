# Metadata helper packaging experiment

This isolated Apple Silicon test measures the cost of bundling PhotoStructure's
TypeScript API with standalone Node or Bun and a relocatable Perl. DuckSort's build
and export paths do not invoke it.

From this directory with Node 26, npm and the macOS developer tools installed:

```sh
npm ci --ignore-scripts
./build-runtime.sh
./test-bundle.sh node
npm install --prefix ../.build/bun-1.4.5 --ignore-scripts --save-exact @oven/bun-darwin-aarch64@1.4.5
PATH="$PWD/../.build/bun-1.4.5/node_modules/@oven/bun-darwin-aarch64/bin:$PATH" ./test-bundle.sh bun
```

The runtime build downloads checksum-pinned archives and logs Perl compilation
to ../.build/perl-build.log. Each test leaves its own Metadata Probe directory
in ../.build for inspection. The Swift client starts the helper with a
nonexistent PATH, sends two newline-delimited JSON requests through pipes
and checks the replies. The helper writes only to a temporary JPEG copy and
checks the embedded XMP rating and image dimensions after each write. The
test checks the source checksum and measures the staged files and ZIP.

Both builds passed the pipe test on Apple Silicon. The script reports KiB.
Installed totals include the same ExifTool and Perl files and exclude DuckSort.

| Runtime | Helper executable (MiB) | Installed (MiB) | ZIP (MiB) |
| --- | ---: | ---: | ---: |
| Node 26.15.0 | 139.7 | 207.8 | 61.7 |
| Bun 1.4.5 | 100.6 | 168.7 | 59.1 |

## Comparing prebuilt Perl

To skip compiling Perl for the Bun test, use the Apple Silicon release from
[skaji/relocatable-perl](https://github.com/skaji/relocatable-perl/releases/tag/5.44.0.1).
Install the npm dependencies and Bun as above, then run this in Bash with
`set -e` so a failed checksum stops extraction.

```bash
set -e
mkdir -p ../.build/skaji-5.44.0.1
curl -fsSL https://github.com/skaji/relocatable-perl/releases/download/5.44.0.1/perl-darwin-arm64.tar.xz -o ../.build/skaji-5.44.0.1.tar.xz
echo '23b564d7eab91f2c7d1db3113cd18e38adece363ef27b426c7685c9bb4dce991  ../.build/skaji-5.44.0.1.tar.xz' | shasum -a 256 -c -
tar xf ../.build/skaji-5.44.0.1.tar.xz -C ../.build/skaji-5.44.0.1 --strip-components 1
PATH="$PWD/../.build/bun-1.4.5/node_modules/@oven/bun-darwin-aarch64/bin:$PATH" ./test-bundle.sh bun ../.build/skaji-5.44.0.1
```

Both Bun runs passed the same JPEG test with the same exclusions. ZIP sizes
vary slightly between builds. These measurements compare different Perl
versions as well as different build configurations.

| Perl distribution | Staged Perl (MiB) | Installed (MiB) | ZIP (MiB) |
| --- | ---: | ---: | ---: |
| Local 5.42.0 | 47.6 | 168.7 | 58.8 |
| skaji 5.44.0.1 | 40.7 | 161.8 | 55.8 |

The prebuilt distribution includes 50 native modules that passed local
signature verification. The experiment uses ad hoc signing and omits
Perl documentation, development headers and
extra executables. Distribution would require a license review, signing and
notarization checks, and more format coverage.

## Direct stamping with miniperl

Run `npm ci --ignore-scripts`, `./build-runtime.sh` and `./build-miniperl.sh`
from this directory. Use the printed build directory for the runtime argument.
The test requires Python 3 and an independent ExifTool on PATH.

```sh
python3 test-miniperl.py /path/to/build/runtime photo.JPG photo.HEIC photo.DNG
```

On Apple Silicon the Perl 5.42.0 bootstrap interpreter compiled with size
optimization and link-time optimization plus nine Perl modules occupied
2,856 KiB (936 KiB zipped). Adding exiftool-vendored.pl 13.65.0's
`bin/exiftool` and entire `bin/lib` yielded 23,920 KiB (6,788 KiB zipped
with ditto). These measurements exclude distribution notices and DuckSort.

The probe limits module lookup to the staged library and ExifTool's own
modules. It requests four XMP fields from a synthetic sidecar through one
persistent process. On one X-T5 JPEG and one iPhone HEIC and DNG each,
outputs matched the full Perl reference byte for byte. ImageDataHash and
raw MakerNotes also matched the inputs. ExifTool reports a minor warning
about skipped large arrays on the DNG when extracting MakerNotes.

This is a workload-specific experiment. The bootstrap interpreter lacks
dynamic loading. Optional features can silently fall back when modules are
missing. More formats, existing complex packets, clearing values and
production signing still need testing.
