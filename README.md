# DuckSort

A native macOS app for fast photo culling, tagging, and bulk file routing — built in Swift with zero Swift package dependencies, plus bundled Perl and ExifTool for optional embedded metadata on copy.

Drag a folder of photos onto DuckSort, review them at full resolution, tag or rate what you keep, and export with one click using configurable routing rules that organize everything into folders by camera model, lens, date, tag category, EXIF data, or custom text.

---

## Quick Start

1. **Open** DuckSort from your Applications folder.
2. **Add a source folder** — use the toolbar "Add Source" button (`⇧⌘O`), or drag-and-drop a folder of photos directly onto the grid.
3. **Review & cull** — scan through your photos in the thumbnail grid, zoom into full resolution with `Space` / `Return`, and flag the ones you want to keep.
4. **Organize** — apply tag packs (think "Wedding", "Portraits", "Cars") using keyboard shortcuts or the tag manager, rate photos, and set pick/reject status.
5. **Choose a destination** — click "Destination…" in the toolbar and pick where your organized files should go.
6. **Export** — select "Copy" or "Move" to apply your routing rule and transfer all selected photo sets to the destination folder.

For import into Photomator, choose **Copy** and check **Embed metadata in
copies** in the preview. DuckSort writes ratings, flags, keywords and captions
from the export XMP into the copied images and keeps the sidecars. The option
starts unchecked on each copy. Originals stay untouched. A stamping error
stops the batch and leaves earlier completed exports in place.

---

## Core Features

### Fast, Native UI
- Edge-to-edge grid with smooth scrolling and haptic feedback (trackpad)
- Dark / Light mode that follows your macOS system preference
- Full-screen image viewer with zoom and pan support, filmstrip navigation, and metadata inspector (`I`)
- Drag-and-drop source folders directly onto the grid

### Smart Photo Grouping & Safe Exports
Automatically groups RAW + HEIF + JPEG variants and sidecar files (`.photo-edit`, XMP) into unified sets so you're always reviewing a complete family — not individual files. Namespace-aware XMP patching preserves unrelated sidecar metadata, detects conflicting sidecars before editing or exporting, and uses collision-safe destination naming so exports never silently overwrite existing photos.

### Tag Packs & Routing Rules
- **Tag Packs**: Pre-built category/tag presets (Wedding, Portraits, Cars, Apparel, etc.) plus full support for custom packs with colored chips, icons, and per-tag keyboard shortcuts. Switch packs on the fly with a global hotkey.
- **Routing Rules**: Build export rules that route photos into nested folder hierarchies based on camera model, lens, date, tag category, EXIF data (ISO, aperture, shutter speed), star rating, pick status, or custom text. Apply "Copy" or "Move" to bulk-organize hundreds of files at once.

### AI Auto-Tagging
On-device image classification and face detection run directly on the Apple Neural Engine — no network calls, no API keys. Clustering suggestions appear inline for one-click import into your active tag pack.

### Insights Dashboard
Camera & lens pairing stats, focal-length / aperture / ISO distributions, and shutter-speed histograms — all drawn with SwiftUI Canvas (no Charts framework). See which gear combinations produce the most picks.

### Photomator Integration
Open the active photo directly into Photomator from the viewer with `E` or a click — seamless handoff for fine editing. When exporting via **Copy**, enable **Embed metadata in copies** in the preview to stamp ratings, picks, keywords, and captions into copied images so Photomator imports them alongside your XMP sidecars, while keeping originals untouched.

---

## Keyboard Shortcuts

| Action | Shortcut |
|---|---|
| Add source folder | `⇧⌘O` |
| Import files | `⇧⌘I` |
| Choose destination | `⇧⌘D` |
| Open viewer (grid) | `Space`, `Return`, `I` |
| Navigate photos | Arrow keys |
| Toggle inspector (viewer) | `I` |
| Toggle selection of focused photo | `S` |
| Clear selection (grid) | `Esc`, `Delete` |
| Zoom in / out | Click zoom buttons in toolbar |
| Toggle sidebar | `⌥⌘S` |
| Select all visible | `⌘A` |
| Undo / Redo culling | `⌘Z` / `⇧⌘Z` |
| Rate a photo (1–5) | Keys `1`–`5` |
| Clear rating, pick, & tags | `0` |
| Flag pick | `Z` |
| Reject & advance | `X` |
| Clear pick flag | `U` |
| Cycle tag category (viewer) | `[` / `]` |
| Edit in Photomator (viewer) | `E` |
| Toggle Advanced EXIF | `⇧⌘E` |
| Activity Console | `⇧⌘C` |
| Settings | `⌘,` |
| Close viewer | `Esc`, `Space`, `Return` |

Ratings, tags, `U`, and `0` apply to the selection, or to the focused photo when nothing is selected. `Z` and `X` always act on the focused photo. Undo restores all changes made by a single press of `0`.

Speed Culling advances focus in both the grid and the viewer. Rejecting a photo hides it from the default view and keeps the next visible photo in focus. When you type in a caption or search field, the field receives your keystrokes.

*Tag pack and tag-specific shortcuts are configurable per-pack in Settings → Tags.*

---

## Build & Development

**Requirements**: macOS 14.0+ (Sonoma), Xcode 16+, Swift 6

### Using Xcode
Run `DuckSort/MetadataHelper/prepare-stamping.sh` once from the checkout root,
then open `DuckSort/DuckSort.xcodeproj` and press Cmd+R. The script verifies
the downloaded Perl and ExifTool archives and builds for the current Mac.
Repeat after removing the Swift package's `.build` directory.

### Using the command line
```bash
cd DuckSort
MetadataHelper/prepare-stamping.sh
swift build    # Build the package
swift run      # Run the app
swift test     # Run the test suite
```

### Packaging for distribution
```bash
./package_app.sh        # Builds a DuckSort.app bundle
./create_dmg.sh         # Packages it into DuckSort.dmg
```

---

## Architecture at a Glance

| Layer | What it does |
|---|---|
| **Models** | `PhotoSet`, `TagPack`, `ExportPathRule`, `UserPreferences` — core data types |
| **ViewModels** | `PhotoLibraryViewModel`, `CullingUndoManager`, `FolderTreeIndex`, `InsightsCalculator` — central state, undo/redo, O(1) folder indexing, and EXIF analytics |
| **Views** | SwiftUI: grid, sidebar, viewer, insights, pre-flight visualizer, and Settings panes |
| **Utilities / AI** | Vision-based auto-tagging, face clustering, Neural Engine optimization |
| **Utilities / Cache** | Two-tier thumbnail cache (memory LRU + direct ImageIO disk JPEG, 500 MB budget) |
| **Utilities / Transfers** | Collision-safe routed copy/move with EXIF-aware path templating, symlink containment, sidecar writing, and optional embedded metadata stamping (`MetadataStamper`) |
| **Utilities / Metadata** | EXIF reading, namespace-aware XML XMP sidecar import/patching/export, EXIF privacy sanitization, VCard IPTC profiles |
| **Tests** | Swift Testing suites covering keyboard workflows, scanning, caching, routing, destination containment, and XMP sidecars |

See [CHANGELOG.md](CHANGELOG.md) for full release history, or download the latest build from [GitHub Releases](https://github.com/Duckwithkeys/DuckSort/releases).

---

## License

Private project. All rights reserved.

### Third-Party Notices

The packaged app bundles `miniperl` 5.42.0 (Artistic License / GPL) and vendored `ExifTool` 13.65 (Artistic License / GPL) for optional metadata embedding during Copy exports. Their license files are included inside the application bundle.
