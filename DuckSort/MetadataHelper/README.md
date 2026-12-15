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

The experiment
uses ad hoc signing and omits Perl documentation, development headers and
extra executables. Distribution would require a license review, signing and
notarization checks, and more format coverage.
