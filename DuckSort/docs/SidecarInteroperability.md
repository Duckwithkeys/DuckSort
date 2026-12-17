# XMP interoperability check

## Local copy test

Run from the Swift package directory. Supply a directory of UTF-8 sidecars
without pre-existing ratings, flags, keywords or captions. Keep original
filenames unique when collecting packets from multiple directories.

```sh
DUCKSORT_XMP_CORPUS=/path/to/copies DUCKSORT_KEEP_XMP=1 swift test --filter SidecarCorpusTests
```

The test edits numbered copies in a new temporary directory. Omit
`DUCKSORT_KEEP_XMP` to clean them up automatically. For an independent
check, run the following on the printed directory and verify that every
packet has rating 4, pick 1, both keywords and the caption.

```sh
exiftool -T -Rating -Pick -Subject -Description -Warning -Error /path/to/edited | sort | uniq -c
```

On 2026-12-15 all 550 source packets passed. Repeating the edits left
each packet byte-identical. Clearing the edits restored the original bytes
after accounting for the added namespace declarations. ExifTool 13.68
read all four fields correctly in all 550 edited copies.

## Photomator 3.4.15 on macOS

Use a new local folder for each run and disposable images without embedded
ratings. Open the folder in the Files browser with Flag and Star Rating
visible. Keep the library-wide scan out of this test.

| Input | Observed result |
| --- | --- |
| DuckSort packet beside JPEG as `Duck.xmp` or `Goose.jpg.xmp`, beside HEIC as `Mallard.HEIC.xmp` | No badges. Scan Album for Ratings and Flags reported three checked, zero rated, zero flagged and zero rejected. |
| ExifTool control, embedded JPEG | Five stars and a flag |
| ExifTool controls, JPEG with basename sidecar and HEIC with full filename sidecar | No badges |
| Same DuckSort packet embedded in JPEG, beside JPEG as `Shared.xmp`, and beside HEIC as `Full.HEIC.xmp` | Four stars and a flag on the embedded JPEG only |

For the last check, ExifTool copied the whole XMP packet into a disposable
JPEG. Extracting it with `exiftool -b -XMP` and comparing with `cmp`
confirmed byte equality. DuckSort itself continued to write external files.

### DNG album scans

I used one DNG 1.6 file without a rating or pick and edited a copy of its
existing sidecar using the corpus test above. Each folder held a separate
local copy of the photo. The table shows the counts returned by Photomator's
Scan Album for Ratings and Flags command for each one-photo folder.

| Packet location | Rated | Flagged |
| --- | --- | --- |
| External `BaseName.xmp` beside `BaseName.DNG` | 0 | 0 |
| External `FullName.DNG.xmp` beside `FullName.DNG` | 0 | 0 |
| Embedded in `Embedded.DNG` with ExifTool | 1 | 1 |

The extracted embedded packet matched the DuckSort packet byte for byte.
These checks cover one DNG sample. Proprietary RAW formats, Photomator
keyword and caption display, and other versions remain unverified.

## Image I/O stamping for Photomator Files import

Name every test folder and album `DuckSort-Bot-YYYY-MM-DD-Test-UniqueID`.
Record each album's ID when creating it. After checking the results, remove
only those test albums or Files sidebar folders and verify their absence.
Removing a Photos album leaves the media items in the library.

From the Swift package directory run the following with distinct filenames.

```sh
swift MetadataHelper/StampProbe.swift /path/to/photo.jpg /path/to/photo.heic /path/to/photo.dng
```

The probe copies inputs locally, merges a fixed XMP packet with Image I/O
and prints the nested directory containing only successful exports. A failed
destination returns a nonzero status after all inputs have been tried.
Compare the local inputs and outputs with ExifTool before importing only the
nested directory in Photomator's Files browser. Check the sidebar counts
before any manual scan.

```sh
exiftool -r -T -Directory -FileName -ImageDataHash -XMP:Rating -XMP:Pick -XMP:Subject -XMP:Description -Warning -Error /path/to/probe-root
exiftool -a -G1 -s -FujiFilm:all /path/to/input.jpg /path/to/export.jpg
```

On 2026-12-15 Photomator 3.4.15 immediately counted both exports as flagged
and four-star in an initially empty Files browser. ExifTool confirmed rating
4, pick 1, keywords DuckSort and Test, caption “Stamp test” and unchanged
ImageDataHash for each. Photomator keyword and caption display was untested.

| Source | Image I/O result |
| --- | --- |
| Fujifilm X-T5 JPEG | Lost the 1,768-byte MakerNotes block and all 68 decoded Fujifilm entries. |
| iPhone HEIC | Added XMP fields including capture dates and creator tool. |
| iPhone DNG | Could read the source but could not create a destination for com.adobe.raw-image. No export. |

These three samples demonstrate why matching image hashes and visible
badges alone cannot establish safe preservation of unrelated metadata.
