# DuckSort

A native macOS app for fast photo culling, on-device face recognition, tagging, and bulk file routing — built in Swift 6, with Zstandard (`zstd`) for compressed face-example exports plus bundled Perl and ExifTool for optional embedded metadata on copy.

![DuckSort edge-to-edge photo grid with frosted glass badges, pick flags, star ratings, and tag filters](docs/screenshots/ducksort-grid.webp)

> **Currently v2.4.2** — built for 10,000+ photo shoots with GPU-direct 120 Hz zooming, instant arrow-key scrubbing, local on-device **People** face recognition, built-in 1-click GitHub Releases updates, and deep [**DuckDevelop**](https://github.com/Duckwithkeys/DuckDevelop) integration. See [CHANGELOG.md](CHANGELOG.md) for the full release history.

Drag a folder of photos onto DuckSort, review them at full resolution, tag or rate what you keep, and export with one click using configurable routing rules that organize everything into folders by camera model, lens, date, tag category, EXIF data, or custom text.

> **Companion App — [DuckDevelop](https://github.com/Duckwithkeys/DuckDevelop):** DuckSort and DuckDevelop are buddy macOS apps built to work together. Cull, tag, and organize in **DuckSort**, then press **`D`** (customizable) or click **DuckDevelop** to open any RAW/JPEG straight into **DuckDevelop** (a fast, open-source Metal RAW developer powered by RAWmakase) — edits save as `.duckdevelop` and `.duckdevelop-fx` sidecars alongside your XMPs, and DuckSort displays the edited badge automatically.

---

## Quick Start

1. **Open** DuckSort from your Applications folder.
2. **Add a source folder** — use the toolbar "Add Source" button (`⌘O`, customizable), or drag-and-drop a folder of photos directly onto the grid.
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

### Fast, Native UI (Built for 10,000+ Photo Shoots)
- Edge-to-edge grid with **GPU-native 32-bit BGRA thumbnails** normalized off the main thread, zero-`stat()` RAM cache hits, smooth scrolling, and trackpad haptic feedback
- Dark / Light mode that follows your macOS system preference, with native toolbar styling and compact contact-sheet mode
- Full-screen image viewer with **120 Hz GPU-direct `CALayer` / `CATransform3D` zoom & pan** (>700× fewer SwiftUI invalidations), two-finger momentum panning clamped to photo edges, cursor-anchored double-click `Fit ↔ 1:1` toggle using true sensor dimensions, **O(1) recycled AppKit `CALayer` filmstrip** (~30 live cells for any library size), and collapsible metadata inspector (`I`)
- **Instant arrow-key scrubbing + high-res settle**: hold arrow keys to scrub through bursts immediately via a dedicated `.userInteractive` preview pipeline and 250-photo RAM preview cache, then snap smoothly to crisp `4096 px` full resolution ~0.75 s after pausing (auto-upgrading to `8192 px` when zooming past `1.75×`)
- **10,000-photo culling & metadata speed**: O(1) in-place Reject & Advance (`X`), O(K) grid selection updates, direct `CGImageMetadataCopyTagWithPath` embedded XMP reads, parallel batched SQLite cache lookups/stores, and **EXIF filtering** by camera model, lens, and focal length from the filter popover
- **Fujifilm (`X-H2S`, `X-T5`, `X100VI`) & RAW Fast Lanes**: POSIX `pread()` reads just a 64 KB slice of `.RAF` files for Stage-1 thumbnails and 96 KB + CFA sensor dimensions for instant EXIF without invoking `RawCamera.bundle`, lightweight hardware-backed buffers for 10-bit `.HIF` files, plus overflow-safe embedded preview extraction for TIFF RAWs and Canon `.CR3`
- **Live Folder Watcher & Write-Through SQLite Cache**: automatically detects added/edited/removed files on disk and keeps your EXIF/XMP cache warm as you cull so reopening shoots is instant
- Drag-and-drop source folders directly onto the grid

### Smart Photo Grouping & Safe Exports
Automatically groups RAW + HEIF + JPEG variants and sidecar files (`.photo-edit`, `.duckdevelop`, `.duckdevelop-fx`, `.xmp`) into unified sets so you're always reviewing a complete family — not individual files. Namespace-aware XMP patching preserves unrelated sidecar metadata, detects conflicting sidecars before editing or exporting, supports **Move Undo** and **Copy/Paste Tags (`⌥⌘C` / `⌥⌘V`)**, and uses collision-safe destination naming so exports never silently overwrite existing photos.

### Tag Packs & Routing Rules
- **Tag Packs**: Pre-built category/tag presets (Wedding, Portraits, Cars, Apparel, etc.) plus full support for custom packs with colored chips, icons, sidebar tag search, A–Z sorting, category moves, and per-tag keyboard shortcuts. Switch packs on the fly with a global hotkey.
- **Routing Rules**: Build export rules that route photos into nested folder hierarchies based on camera model, lens, date, tag category, EXIF data (ISO, aperture, shutter speed), star rating, pick status, or custom text. Toggle **Sort originals into subfolders** off to keep one flat copy of your RAWs + sidecars without duplicating large RAW files across multi-person photos, and track rules live from the Grid toolbar menu. Apply "Copy" or "Move" to bulk-organize hundreds of files at once.

### AI Auto-Tagging
Image classification uses Apple Vision on your Mac. For face review, open **People** and click **Download YuNet 1280 + AuraFace** (about 242 MB). Allow about 800 MB of free space during installation. DuckSort downloads two model archives from GitHub and verifies them before activating the pair. Photos and face examples stay on your Mac. You can review offline after installation.

In **Settings → Mode Switching → People**, use **Verify and Repair Models** to check a managed installation. DuckSort downloads only missing or damaged models. Existing manual installations keep their selected folder and models. Use **Choose Folder** to select a [prepared Core ML folder](DuckSort/scripts/README.md) and **Advanced** to change manual model choices. Release maintainers can follow the [model publishing instructions](DuckSort/scripts/people-models/README.md).

### People workspace

Once a model folder is configured, DuckSort scans the loaded library in the background using Accelerate (`vImage`/`vDSP`) preprocessing for YuNet and Apple Silicon `cblas_sgemv` matrix matching for AuraFace embeddings so suggestions stay responsive even with 20,000+ confirmed faces. Open **People** from the toolbar or People menu to pause or resume. New photos get a quick Apple Vision pass first. YuNet then checks them for additional faces. The rate and remaining time apply to the current pass. For an existing YuNet library, DuckSort runs only the missing Vision pass.

Each photo keeps one list of faces. The second pass appends new detections without moving existing boxes, renumbering them or changing their confirmations. DuckSort compares box positions and, when available, the eye and nose positions. These checks are approximate, especially for nearby faces. Each completed pass is saved so reopening skips that work.

For a post-edit shoot, open **Similar Faces** in the People toolbar. DuckSort compares unresolved faces from different photos and shows the largest proposed sets first. Click mismatches to exclude them, then choose **Save Unnamed** or enter a name and choose **Confirm Name**. **Undo Last Set** reverses a batch decision until a rescan or individual face edit clears the history. These actions leave photo keywords alone.

For a mismatched pair, choose **Different People** to keep those faces apart. If you later confirm a name for one face, DuckSort won't suggest that name for the other face in People or the viewer. **P** respects the same decision.

Named suggestions appear first. Only confirmations on individual faces supply examples. A photo keyword alone never counts. Review sets can combine different views when a face matches one confirmed example at 0.60 or two examples of the same name at 0.45 each. These experimental cutoffs are cosine similarities. Check for people who share a name before confirming.

Reopen the review with all photos from a saved unnamed set loaded to name it later. Use **Refresh** in Similar Faces to include new detections while scanning continues.

1. Choose a person to see photos with a confirmed face for that name, or choose **With Faces** to see every photo with detections. Select a photo to inspect its numbered face boxes. The People list and name autocomplete use confirmed faces in the open library. Photo keywords stay in the main window.
2. Click a numbered face box or the magnifier beside a face to open a close-up from the source image. Use the zoom slider and previous or next face buttons to review the photo. Confirm a name to use that face as a reference, or ignore an incorrect match. Reviewing faces leaves photo metadata untouched.
3. Check **Suggested People** directly under **Tags** in the large viewer’s right inspector. The grid keeps suggestions hidden. In either view, **P** adds all new suggestions to the focused photo’s XMP sidecars, even when several photos are selected. Existing keywords stay in place. Use Undo to reverse the addition.
4. **Shift-P** opens that photo in People for corrections. **Review Faces in People** and **Apply People Tags** are also in the People menu and beside **Reveal in Finder** when you right-click a photo. Right-click actions target the clicked photo. Custom tag shortcuts take precedence.

#### Rename or merge people

Right-click a name in the People sidebar, or select it and open **More**. Choose **Rename** to correct a spelling or **Merge** to move the confirmed faces to an existing name. Check the destination and counts before confirming. A photo containing both names counts once in the merged total.

Changes apply to confirmed faces in the open library. Group memberships stay with the faces. Existing photo tags and XMP sidecars stay unchanged, so an old spelling may still appear in the main window.

#### Apply confirmed names

In the main window, open the arrow beside **People** in the toolbar and choose **Apply Confirmed Tags…**. Choose **All confirmed people** or one person in the preview. Check the proposed names and uncheck any photos to skip. Skipped photos stay unchecked when you switch people. Apply adds only the displayed, checked names to XMP and leaves the grid selection unchanged. Undo reverses the batch and keeps the face confirmations. The separate **P** shortcut also includes predictions.

#### Use confirmed examples on another Mac

1. Choose **People → More → Export Confirmed Faces…**. Check the model version, names and counts before saving. This exports all confirmed faces from the open library across all filters. Imported references, predictions and unnamed faces are excluded.
2. Treat the Zstandard-compressed JSON file (`.json.zst`) as **unencrypted biometric data**. It stores a file format version, a model version and each example’s name, random face ID and numerical face embedding. It contains no photos, crops, paths, keywords, group memberships or model weights. DuckSort does not send it anywhere. Use a private location and share only with a trusted recipient.
3. On the receiving Mac, install the matching detector and recognizer, open a shoot, then choose **People → More → Import Face Examples…**. Review the contents before importing. The app skips duplicate IDs and stops on conflicting examples. Imported examples support suggestions in **Global** and **Prefer Groups**. They have no group memberships and do not create confirmations or tags on new photos.

#### Recognition groups

In People, use **Groups** to create a group and select one or more groups for matching. Use **Add** next to a group for all confirmed faces in the open library or those of the selected name. The **Groups** menu beside each confirmed face lets you add or remove individual references. Membership belongs to specific face examples. A new confirmation needs to be added explicitly, even when it shares a name with someone in a group. Group names never become keywords.

| Recognition mode | Which references are used |
| --- | --- |
| **Global** | All compatible confirmed faces across previously opened folders. Reopen older folders once to include their confirmations. |
| **Group Only** | Members of any selected group. Selecting none stops automatic matches. |
| **Prefer Groups** | All compatible faces. A selected member can win a close call if its cosine similarity is at least 0.60 and within 0.03 of the best outside match. |

Explicit confirmations always count. Other suggestions require a cosine similarity of at least 0.60. The cutoff and preference margin are experimental. Check names before applying, especially in group photos. The recognition mode and group selection persist across launches and folders. Check them when switching events.

DuckSort saves face boxes, embeddings, confirmed names and ignored faces in `~/Library/Application Support/DuckSort/People`. Treat these local files as sensitive. They use an owner-only directory without separate encryption. Applied names are ordinary keywords and can travel with exports.

Reopening a source restores completed photos even when analysis is paused. DuckSort checks the preview path, size, modification time, model contents and model version. Identical compiled models can share a review across folders. Open existing shoots once with the original manual folder selected before switching to a managed installation so DuckSort can recover older path-based reviews. Changing the model contents starts a separate analysis. Returning to the original inputs restores the previous review. To clear face reviews, quit DuckSort and remove the People folder. This leaves applied keywords and downloaded models intact.

### Insights Dashboard
Camera & lens pairing stats, focal-length / aperture / ISO distributions, and shutter-speed histograms — all drawn with SwiftUI Canvas (no Charts framework). See which gear combinations produce the most picks.

### DuckDevelop Integration (Companion App)
DuckSort pairs directly with **[DuckDevelop](https://github.com/Duckwithkeys/DuckDevelop)**, a lightweight native macOS RAW editor built on RAWmakase's Metal engine. Open any photo directly into DuckDevelop with **`D`** (customizable), from the top toolbar, Large Image Viewer, or right-click (**Open in DuckDevelop** / **Reveal in Finder** across Grid, Filmstrip, and Large Viewer) — edits are saved non-destructively as `.duckdevelop` and `.duckdevelop-fx` sidecars next to your XMPs, and DuckSort reflects edited status automatically with amber wand badges.

Export developed photos in **JPEG (`.jpg`)**, **HEIF (`.heic`)**, **16-bit TIFF (`.tif`)**, or **JPEG XL (`.jxl`)** via Export Rules or **Export Flagged via DuckDevelop**, with optional lossless embedded XMP metadata while keeping originals untouched:
- **Flat Deduplicated Developed Folder**: generate a single deduplicated copy of every developed photo (with embedded XMP/IPTC keywords) ready to drag straight into Apple Photos alongside optional per-person sorted delivery folders (e.g. `Game One Edited/` + `Game One Edited Sorted/Alex/`).
- **Keep Originals Flat (Zero Duplicate RAWs)**: disable **Sort originals into subfolders** to keep a single flat copy of RAWs and edit sidecars while routing developed outputs into per-person folders.
- **Render-Once, Stamp-Once Fan-Out**: multi-person photos are rendered by DuckDevelop and XMP-stamped once off the main thread, then distributed via collision-safe parallel copies with live progress and clean cancellation.

### Built-In Software Updates
Check for new releases right from **DuckSort → Check for Updates…** or **Settings → Updates** (automatic launch checks enabled by default). Click **Install & Relaunch** to download, verify, swap in place with rollback protection, and relaunch automatically — or download the `.dmg` directly from [GitHub Releases](https://github.com/Duckwithkeys/DuckSort/releases).

---

## Keyboard Shortcuts

| Action | Shortcut |
|---|---|
| Add source folder | `⌘O` *(customizable)* |
| Import files | `⇧⌘I` |
| Open in DuckDevelop | `D` *(customizable)* |
| Open viewer / Compare selected (grid) | `Space`, `Return`, `I` |
| Navigate photos | Arrow keys |
| Toggle inspector (viewer) | `I` |
| Toggle selection of focused photo | `S` |
| Clear selection (grid) | `Esc`, `Delete` |
| Zoom in / out (viewer) | Trackpad pinch, scroll wheel, or double-click (cursor-anchored) |
| Apply People tags (focused photo) | `P` |
| Review faces in People | `⇧P` |
| Copy / Paste tags | `⌥⌘C` / `⌥⌘V` |
| Select all visible | `⌘A` |
| Undo / Redo culling | `⌘Z` / `⇧⌘Z` |
| Rate a photo (1–5) | Keys `1`–`5` |
| Clear rating, pick, & tags | `0` |
| Flag pick | `Z` |
| Reject & advance | `X` |
| Clear pick flag | `U` |
| Cycle tag category (viewer) | `[` / `]` |
| Toggle Advanced EXIF | `⇧⌘E` |
| Activity Console | `⌥⌘L` |
| Show Welcome Guide | `⌘/` |
| Settings | `⌘,` |
| Close viewer | `Esc`, `Space`, `Return` |

Ratings, tags, `U`, and `0` apply to the selection, or to the focused photo when nothing is selected. `Z` and `X` always act on the focused photo. Undo restores all changes made by a single press of `0`.

Speed Culling advances focus in both the grid and the viewer. Rejecting a photo hides it from the default view and keeps the next visible photo in focus. When you type in a caption or search field, the field receives your keystrokes.

*Tag pack and tag-specific shortcuts are configurable per-pack in Settings → Tags.*

---

## Build & Development

**Requirements**: macOS 27.0+, Xcode 27+, Swift 6

### Using Xcode
Run `DuckSort/MetadataHelper/prepare-stamping.sh` once from the checkout root,
then open `DuckSort/DuckSort.xcodeproj` and press Cmd+R. The script verifies
the downloaded Perl and ExifTool archives and builds for the current Mac.
Repeat after removing the Swift package's `.build` directory.

### Using the command line
```bash
cd DuckSort
MetadataHelper/prepare-stamping.sh
swift build                      # Build the package
swift run                        # Run the app
swift test                       # Run the test suite
python3 -B scripts/check_repo.py # Verify Xcode project & changelog stay in sync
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
| **ViewModels** | `PhotoLibraryViewModel`, `PeopleReview`, `CullingUndoManager`, `FolderTreeIndex`, `InsightsCalculator` — central state, local face review, undo/redo, O(1) folder indexing, and EXIF analytics |
| **Views** | SwiftUI + AppKit bridges: GPU `CALayer` grid/viewer/filmstrip, sidebar, People workspace, insights, pre-flight visualizer, and Settings panes |
| **Utilities / AI** | Vision-based auto-tagging, vectorized YuNet + AuraFace (`cblas_sgemv`) recognition, Neural Engine optimization |
| **Utilities / Cache** | Two-tier GPU-native BGRA thumbnail cache (memory LRU with zero-`stat()` `peekImage` + off-actor ImageIO disk JPEG, 500 MB budget), 250-photo viewer preview cache, and POSIX `pread()` RAW preview extractor (`.RAF`, `.CR3`, TIFF RAWs) |
| **Utilities / Transfers** | Collision-safe routed copy/move with EXIF-aware path templating, flat originals & flat/sorted DuckDevelop companion exports, symlink containment, sidecar writing, move undo, and optional embedded metadata stamping (`MetadataStamper`) |
| **Utilities / Metadata** | EXIF reading (with instant `.RAF` header/CFA fast lane), direct `CGImageMetadataCopyTagWithPath` embedded XMP reads, WAL-mode parallel `SQLiteMetadataCache` with write-through updates, namespace-aware XML XMP sidecar import/patching/export, EXIF privacy sanitization, VCard IPTC profiles |
| **Utilities / Updates** | Zero-dependency GitHub Releases updater (`AppUpdateService`) with 1-click verified in-place **Install & Relaunch** |
| **Tests** | Swift Testing suites (**306 tests across 44 suites**) covering keyboard workflows, People matching, scanning, caching, routing, destination containment, XMP sidecars, and performance benchmarks |

See [CHANGELOG.md](CHANGELOG.md) for full release history, or download the latest build from [GitHub Releases](https://github.com/Duckwithkeys/DuckSort/releases).

---

## License

Private project. All rights reserved.

### Third-Party Notices

The packaged app bundles `miniperl` 5.42.0 (Artistic License / GPL) and vendored `ExifTool` 13.65 (Artistic License / GPL) for optional metadata embedding during Copy exports. Their license files are included inside the application bundle.
