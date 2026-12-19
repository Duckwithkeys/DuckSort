# Preparing local People models

For a normal installation, use **Download YuNet 1280 + AuraFace** in People.
To publish the prebuilt assets, follow the [release README](people-models/README.md).
The remaining steps are for developers preparing a new model release or comparing variants.

## Build the release archives

After compiling the models below, run from `DuckSort/` with Python 3.11+ and the zstd CLI (v1 was built with 1.6.0).

```sh
python3 -B scripts/test_package_people_models.py
python3 -B scripts/package_people_models.py .build/PeopleModels .build/people-models-v1
cmp .build/people-models-v1/PeopleModels.json DuckSort/Resources/PeopleModels.json
DUCKSORT_FACE_FIXTURES="$PWD/.build" DUCKSORT_MODEL_RELEASE="file://$PWD/.build/people-models-v1" swift test --filter PeopleModelStoreTests
```

The catalog ships in DuckSort. Each model ID hashes sorted relative paths, a NUL separator per path and the raw SHA-256 digest of each file. The separate archive digest covers the exact zstd bytes including notices. Core ML compiler versions and generated metadata may change those bytes. Keep the original assets for each release. If the catalog differs, prepare a new model tag, review model compatibility and update the pinned catalog, installer URL and release instructions together. A change to the embedding space also requires a new recognition version.

DuckSort installs each model under `~/Library/Application Support/DuckSort/Models/<id>/`. It updates `active.json` atomically after loading both models. The application uses its linked zstd library, so users do not need the zstd CLI.

## Convert source models

Run these commands from DuckSort/ on a development Mac. This optional experiment
uses Python 3.11, uv and Xcode. The app and its normal builds use none of
the Python packages. Conversion replaces the generated packages in .build.
The converter checks each reviewed ONNX file by SHA-256. Omit the 261 MB
AuraFace download for a smaller SFace-only comparison.

```sh
uv venv --python 3.11 .build/face-tools
uv pip install --python .build/face-tools/bin/python coremltools==9.0 onnx==1.23.2 numpy==2.4.6 opencv-python-headless==5.1.0.95
curl -fsSL https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx -o .build/yunet.onnx
curl -fsSL https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx -o .build/sface.onnx
curl -fsSL https://huggingface.co/fal/AuraFace-v1/resolve/main/glintr100.onnx -o .build/auraface.onnx
curl -fsSL https://raw.githubusercontent.com/scikit-image/scikit-image/v0.20.0/skimage/data/astronaut.png -o .build/astronaut.png
.build/face-tools/bin/python scripts/convert_face_models.py
.build/face-tools/bin/python scripts/test_face_models.py
mkdir -p .build/PeopleModels
for model in YuNet YuNetHalf YuNet1280 SFace SFaceHalf AuraFace; do
  if [[ "$model" == AuraFace && ! -f .build/auraface.onnx ]]; then continue; fi
  xcrun coremlcompiler compile ".build/$model.mlpackage" .build/PeopleModels || break
done
DUCKSORT_FACE_FIXTURES="$PWD/.build" swift test --filter FaceModelTests
```

In Settings → Mode Switching → People → Advanced, choose the compiled
`.build/PeopleModels` folder (Cmd-Shift-G accepts a path). Pick the detector
and recognizer independently. Compare two single-person photos. The experiment
returns a cosine score and stores only the model choices and folder path.
The default detector is YuNet 1280 FP32. Existing selections are preserved.
If you prepared the models before this variant was added, rerun conversion
and compile YuNet1280, or select a 640 variant. Compare scores only within
the same pair and preprocessing version.

The detector scans the whole frame, then scans overlapping native-resolution
tiles on images larger than the detector input. Adjacent tiles overlap by at
least a quarter of their width or height. Detections are combined in oriented
image coordinates before alignment. The recognizer samples the source directly.
Source resolution depends on the file supplied, including for previews.
No model files ship in the app yet.

The comparison uses CPU inference and seeded inputs to check graph conversion.
FP16 uses wider tolerances for YuNet and cosine similarity for SFace.
The Python tests also prepare reference embeddings and blank and two-face
images using the [public-domain NASA fixture](https://scikit-image.org/docs/0.20.x/api/skimage.data.html#skimage.data.astronaut).
The Swift tests check real Core ML outputs against those references.
YuNet uses BGR pixels and the recognizers use aligned RGB crops following
[OpenCV's reference](https://github.com/opencv/opencv/blob/4.x/modules/objdetect/src/face_recognize.cpp).
The AuraFace graph includes [ArcFace input normalization](https://github.com/deepinsight/insightface/blob/master/python-package/insightface/model_zoo/arcface_onnx.py).
Measure recognition on held-out games before deciding on precision or thresholds.
Keep generated assets local. Before distribution include the upstream
[YuNet MIT](https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet),
[SFace Apache 2.0](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface)
and [AuraFace Apache 2.0](https://huggingface.co/fal/AuraFace-v1)
license notices and document conversion changes.

## Cross-session comparison

Use this opt-in benchmark to check how often the nearest reference matches a
photo keyword. Prepare a private tab-separated file next to PeopleModels.
Each line has three fields, with no header.

1. Sortable session date, such as 20260101. Supply exactly three dates.
2. Pipe-separated person keywords, or an empty field. Team is ignored.
3. Absolute path to a local image or mounted preview, unique across the file.

Use one image per asset and keep bursts together. Keep the manifest in .build
with owner-only permissions. Use the same preview size policy across sessions.
Prepare all six compiled models above, including AuraFace.

```sh
DUCKSORT_PEOPLE_BENCHMARK="$PWD/.build/sports-test.tsv" swift test -c release --filter PeopleBenchmark
```

The benchmark holds YuNet 1280 FP32 fixed. It uses the earliest date as the gallery
and scores the next two separately. It counts missing and multiple detections
across every photo. Only single detections with one person keyword enter the
gallery or scoring. Unenrolled names are counted separately. The top cosine
match always wins, with no acceptance threshold. Results are agreement with
photo-level tags. A single detected face may belong to someone other than the
tagged person. Verify face assignments before tuning a production threshold.
The benchmark retains embeddings in memory only and never writes tags.

The separate teamPhotos test requires at least one Team photo. It compares
each detected face against non-Team single-name references from the first
session with AuraFace. The report includes detection counts and a median
similarity. Frame numbers count only Team photos, starting at one in manifest
order. A nearest reference can be unrelated, especially for spectators.
No Team keyword is used as an identity. To run just the cross-session test
without group photos, use the filter PeopleBenchmark.crossSession.
Use PeopleBenchmark.crossSessionAuraFace for AuraFace alone.

### Compare Vision and YuNet alignment on one photo

Use a photo outside the exported examples so it cannot match itself. Supply a
YuNet 1280 and AuraFace export and the compiled models in .build/PeopleModels.

```sh
DUCKSORT_VISION_IMAGE="$image" DUCKSORT_FACE_EXAMPLES="$export_file" \
  DUCKSORT_FACE_FIXTURES="$PWD/.build" swift test --filter visionAlignment
```

The probe runs Apple Vision at preview and source resolution. For recognition
it uses the full-resolution eye centers, end of the nose crest and mouth corners
to align the face. It also runs the usual tiled YuNet pipeline. Both paths use
the same AuraFace model and references. Each ranked result gives the zero-based
index of the first exported example for that name and its top cosine scores.
The probe leaves the library and photo unchanged.

### Compare a reviewed library with Apple Vision

Use the private library that produced the face export, with its original
Photos and People folders and the same model directory. To use a snapshot
from before the Vision pass, set `DUCKSORT_BEFORE_VISION` to its People directory. The benchmark reads
cached YuNet records, ignores XMP, and fails if any exported face ID is
missing or its name has changed. Keep the app idle while measuring.

```sh
DUCKSORT_VISION_LIBRARY="$library" DUCKSORT_FACE_EXAMPLES="$export_file" \
  DUCKSORT_FACE_FIXTURES="$PWD/.build" swift test -c release --filter visionCoverage
```

The benchmark processes all JPEG and HEIC files directly inside Photos.
It pairs boxes greedily by descending intersection over union, one to one,
at 0.30 and again at 0.50. Recognition uses the 0.30 pairs and excludes all
examples from the query photo. Scores cover the current YuNet references,
the subset both pipelines could score, and a separate Vision gallery built
in memory from matched confirmations. Eligibility requires a reference for
the person's name in another photo. Photos from a single burst can still
appear on both sides. The review count tests score thresholds before grouping.

Timing includes source decode, detection, landmark alignment and AuraFace on
every 30th file in path order, alternating which pipeline runs first. It excludes
model loading, matching and cache writes. The full Vision time covers all files.
Confirmed examples were selected from YuNet detections, so this measures
retention of previous decisions. Unpaired detections require human review.

After both passes finish, check the old records against the current ones before
making further review edits. This reports counts only and leaves both folders untouched.

```sh
DUCKSORT_BEFORE_VISION="$snapshot/People" DUCKSORT_REVIEW_RECORDS="$library/People" \
  swift test --filter combinedScanRetainsPriorReview
```

### Local People preview

Use a benchmark manifest containing only person keywords and optional Team labels. From the DuckSort package directory, prepare a fresh private folder and launch a separate debug preview build with its own bundle identifier.

```sh
python3 -B scripts/prepare_people_preview.py .build/sports-test.tsv .build/PeopleSoccer
cp DuckSort/Info.plist .build/SoccerPreview.plist
plutil -replace CFBundleIdentifier -string com.oliver.DuckSort.SoccerPreview .build/SoccerPreview.plist
xcodebuild -scheme DuckSort -destination 'platform=macOS,arch=arm64' -configuration Debug \
  -derivedDataPath .build/SoccerDerivedData PRODUCT_BUNDLE_IDENTIFIER=com.oliver.DuckSort.SoccerPreview \
  INFOPLIST_FILE=.build/SoccerPreview.plist CODE_SIGN_IDENTITY=- build
open -n --env "DUCKSORT_PREVIEW_LIBRARY=$PWD/.build/PeopleSoccer" .build/SoccerDerivedData/Build/Products/Debug/DuckSort.app \
  --args -hasCompletedOnboarding YES -people.recognizer AuraFace -autoCheckForUpdates NO \
  -people.modelDirectory "$PWD/.build/PeopleModels" -lastSourceDirectories "(\"$PWD/.build/PeopleSoccer/Photos\")"
```

The script samples up to 20 JPEG copies per session by default. Use `--per-session` to change the limit. It creates XMP sidecars and a People category in tags.json. Team stays a photo keyword. No faces are confirmed automatically. The debug environment variable isolates tags and tag packs. Keep the manifest, copies and tag files private.

Run `python3 -B scripts/test_people_preview.py` after downloading the NASA fixture above.

For a Fish `rma` restart, pass `-DUCKSORT_PREVIEW_LIBRARY "$PWD/.build/PeopleSoccer"` after `--` along with the other launch arguments. The preview saves local face analysis and review decisions in `.build/PeopleSoccer/People` alongside its isolated tag store.
