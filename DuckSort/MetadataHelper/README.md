# Metadata stamping

Run `./prepare-stamping.sh` to prepare the native runtime used by Copy
Originals. Xcode packages it under Contents/Helpers and Contents/Resources.
The Swift package runs from the staged layout. The app uses up to three
persistent ExifTool processes per stamped batch. Each request copies only
the supported fields from a private export packet. Absent properties leave
embedded values alone. Explicitly empty properties request removal.

To exercise the release bundle after packaging, use a flat directory of
local test images with distinct stems and matching file extensions.
The optional test needs an independent ExifTool on PATH. Run from DuckSort,
the directory containing Package.swift.

```sh
DUCKSORT_STAMP_CONTENTS="$PWD/DuckSort.app/Contents" \
DUCKSORT_STAMP_CORPUS=/path/to/images swift test --filter StampedCopyTests
```

## Node and Bun packaging experiment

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
The test requires Python 3.9 or later and an independent ExifTool on PATH.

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
missing. More formats, existing complex packets and
production signing still need testing.

### Stamping and clearing on 21 local copies

On 2026-12-15 the sample included ten JPEGs, three HEICs, two HEIFs,
four Fujifilm RAFs and two iPhone DNGs. Two JPEGs had CR2 extensions.
Both runtimes rejected them without producing output. Only the disposable
copies were renamed for the JPEG retry. Genuine CR2 files remain untested.

The probe stamps rating, pick, subject and description from the fixture,
then explicitly deletes those four XMP properties in another copy.
All 42 outputs from the persistent miniperl process matched full Perl
byte for byte using ExifTool 13.65. ExifTool 13.68 verified the fields
and unchanged image hashes. The 14 readable MakerNotes blocks matched
their originals byte for byte. Seven inputs returned no MakerNotes.

The probe compares command reports and individual statuses, since ExifTool
retains the last nonzero status at process exit. It checks known read
warnings against the input. Two Nikon, three GoPro, one stale IPTC digest
and two DNG large-array diagnostics persisted through both operations.

One GoPro JPEG triggered an additional write warning. Both runtimes removed
the trailing slash from the MicrosoftPhoto namespace URI. The probe checks
that rewrite explicitly. Matching runtimes do not guarantee preservation of
every unrelated XMP property.

### Local export throughput

Use Python 3.11 or newer with the same prerequisites as the miniperl probe.
Supply local images with enough temporary space for two copies of the batch.
The benchmark writes two full batches per worker count per round.

```sh
python3 benchmark-miniperl.py /path/to/build/runtime /path/to/images/*
python3 benchmark-miniperl.py /path/to/build/runtime /path/to/images/* --workers 1 2 3 4 --rounds 5
```

The benchmark stages disposable copies and generates a reference export
for each with full Perl. The two JPEGs with CR2 extensions use corrected
extensions locally. The first batch includes process startup. The second
uses the same workers after the first batch has been verified. Each worker
takes the next available image. A seeded shuffle varies file and worker
count order between rounds. Timing ends at the final ExifTool response.
Every write must match the reference diagnostics, exit status and SHA-256.
Hashing, staging and cleanup are outside the timings. These are local
cached reads and buffered writes without an explicit disk flush.

Apple M5, 32 GiB, 21 images (443.99 MiB), 2026-12-15. Medians pool
three rounds of the full sweep with five more for counts 1–4. All 1,722
timed outputs matched full Perl, including the known namespace rewrite.

| Processes | Rounds | First batch (ms) | Reused batch (ms) | Reused images/s |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 617 | 436 | 48.2 |
| 2 | 8 | 531 | 393 | 53.4 |
| 3 | 8 | 504 | 374 | 56.1 |
| 4 | 8 | 650 | 386 | 54.4 |
| 6 | 3 | 626 | 436 | 48.1 |
| 8 | 3 | 637 | 501 | 42.0 |
| 10 | 3 | 664 | 489 | 42.9 |

Three processes had the lowest pooled median for both batches. Two led
the reused batch in the five-round follow-up. Treat three as a starting
point for similar local exports. Longer runs and other storage may differ.
