# DuckSort (Swift Package)

This directory contains the **DuckSort** Swift 6 package, Xcode project (`DuckSort.xcodeproj`), test suites, metadata stamping helper, and packaging scripts.

For the full feature overview, keyboard shortcuts, People workspace guide, and DuckDevelop companion workflow, see the repository root [README.md](../README.md) and [CHANGELOG.md](../CHANGELOG.md) (currently **v2.4.2**).

---

## Requirements

- **macOS**: 27.0 or newer
- **Developer Tools**: Xcode 27+ / Swift 6 (Swift Package Manager)
- **Optional**: `xcodegen` when adding, moving, renaming, or deleting Swift files

---

## Directory Layout

- `Package.swift` — Swift Package Manager configuration (`DuckSort` executable + `DuckSortTests` target, `zstd` 1.6.0 dependency)
- `DuckSort/` — Application sources:
  - `Models/` — `PhotoSet`, `TagPack`, `ExportPathRule`, `RoutedOperation`, `UserPreferences`
  - `ViewModels/` — `PhotoLibraryViewModel`, `PeopleReview`, `CullingUndoManager`, `FolderTreeIndex`, `InsightsCalculator`
  - `Views/` — SwiftUI views and AppKit `CALayer` bridges (grid, sidebar, Large Image Viewer, People workspace, Pre-Flight visualizer, Insights, Settings)
  - `Utilities/` — `AI/`, `Cache/`, `Logging/`, `Metadata/`, `Scanner/`, `Transfers/`, `UI/`, `Updates/`
  - `Resources/` — App icons and bundled assets
- `Tests/DuckSortTests/` — Swift Testing suites (306 tests across 44 suites)
- `MetadataHelper/` — Builds the bundled `miniperl` + `ExifTool` runtime for optional embedded metadata on copy
- `scripts/` — Repository checks (`check_repo.py`) and face model conversion/packaging tools
- `package_app.sh` — Builds the release binary and packages `DuckSort.app`
- `create_dmg.sh` — Packages `DuckSort.app` into a distributable `.dmg`

---

## Building & Testing

Run `MetadataHelper/prepare-stamping.sh` once per checkout (and again after deleting `.build`). It verifies the pinned Perl and ExifTool archives and stages the stamping runtime in `.build/StampRuntime`.

### Xcode

Open **`DuckSort.xcodeproj`** and press `⌘R` to build and run. After adding, moving, renaming, or deleting any `.swift` file, regenerate the project with:

```bash
xcodegen generate
```

### Command Line

```bash
MetadataHelper/prepare-stamping.sh
swift build                      # Build the package
swift run                        # Run the app
swift test                       # Run all Swift Testing suites
python3 -B scripts/check_repo.py # Verify Xcode project and CHANGELOG.md stay in sync
```

---

## Packaging for Distribution

```bash
./package_app.sh   # Compiles release build and creates DuckSort.app (strictly verified)
./create_dmg.sh    # Packages DuckSort.app into DuckSort.dmg
```
