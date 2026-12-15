# Metadata helper packaging experiment

This isolated Apple Silicon test measures the cost of bundling PhotoStructure's
TypeScript API with standalone Node and a relocatable Perl. DuckSort's build
and export paths do not invoke it.

From this directory with Node 26, npm and the macOS developer tools installed:

```sh
npm ci --ignore-scripts
./build-runtime.sh
./test-bundle.sh
```

The runtime build downloads checksum-pinned archives and logs Perl compilation
to ../.build/perl-build.log. Each test leaves its own Metadata Probe directory
in ../.build for inspection. The Swift client starts the helper with a
nonexistent PATH, sends two newline-delimited JSON requests through pipes
and checks the replies. The helper writes only to a temporary JPEG copy and
checks the embedded XMP rating and image dimensions after each write. The
test checks the source checksum and measures the staged files and ZIP.

On Apple Silicon, the helper used 140 MiB, ExifTool 21 MiB and Perl 48 MiB.
The combined ZIP used 62 MiB. This excludes DuckSort itself. The experiment
uses ad hoc signing and omits Perl documentation, development headers and
extra executables. Distribution would require a license review, signing and
notarization checks, and more format coverage.
