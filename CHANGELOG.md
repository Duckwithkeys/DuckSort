# Changelog

All notable changes to DuckSort are documented here. This project follows [Semantic Versioning](https://semver.org/) and [Keep a Changelog](https://keepachangelog.com/) conventions.

---

## [v1.0.0] — 2026-07-29

Welcome to the first official release of DuckSort. This version introduces comprehensive performance optimizations across on-device AI Neural Engine inference and photo rendering pipelines, native Xcode project integration (`DuckSort.xcodeproj`), and robust file organization, tagging, and routing controls.

### 📥 Download & Installation

Download the `DuckSort.dmg` from the [GitHub Releases page](https://github.com/Duckwithkeys/DuckSort/releases). Double-click the `.dmg`, drag DuckSort into Applications, and launch.

### Key Features at v1.0

| Area | Highlights |
|---|---|
| **🛡️ Resilient Error Handling & Core Health** | Two-tier thumbnail cache (memory LRU + disk JPEG, 500 MB budget); structured `AppLogger` subsystem logging; SwiftUI `ErrorBoundaryView` for graceful failure; dismissable grid error banners; adaptive metadata batching; memory-pressure auto-eviction. |
| **🧠 On-Device AI Neural Engine** | Persistent `VNClassifyImageRequest` / `VNDetectHumanBodyPoseRequest` keeping ANE weights warm; background-thread inference routes; downsampled (1024 px) face detection — RAM down 150 MB → ~3 MB per image, 5× throughput boost. |
| **⚡ Photo Rendering & Metal** | Persistent `CVMetalTextureCache` eliminating per-frame texture allocation; high-DPI Retina pixel budgeting in `ThumbnailView`; fast ImageIO fallback for HEIF; dynamic RAM-adaptive large-image cache (up to 600 MB on 32 GB+ systems). |
| **📊 EXIF Analytics Dashboard** | Canvas-based animated chart sheets — focal length, aperture, ISO, shutter speed distributions. Top camera + lens combos with frequency and pick ratios. |
| **🎨 Photomator Integration** | One-click "Edit" button overlay + global hotkey `E` on the large photo viewer launching directly into Photomator. |
| **🎛️ Speed Culling & Haptics** | Configurable auto-advance sound / trackpad haptics; triple-pulse mechanical tactile vibration sequence. |
| **🧭 Unified Header Navigation** | Edge-to-edge grid (removed redundant `TransferFooter`); unified top toolbar with destination, routing rules, copy/move triggers; full-window overlay large viewer. |
| **🛠️ Native Xcode Build Tooling** | Standalone `DuckSort.xcodeproj` (via XcodeGen) alongside the Swift package build. |
| **🎨 Tag Packs Overhaul** | Single-column resizable tag editor (960×720); inline swatch color picker on every `TagChip`; 50+ SF Symbol icon catalog. |
| **📁 Files-in-Set Inspector** | Viewer sidebar showing RAW / JPEG / HEIF / sidecar role breakdown with colored chips; reveal-in-Finder and copy-filename actions. |
| **🔍 XMP Tag Inspector Overlay (⌘⇧X)** | Floating scan panel reading undocumented keywords from XMP sidecars; one-click optimistic tag import into active packs. |
| **🏷️ Smart Photo Grouping** | Dynamic sidecar pairing (RAW + HEIF + JPEG + .photo-edit); automatic XMP export on copy/move with full EXIF / IPTC preservation. |
| **⚙️ Performance & Engine Retuning** | O(1) dictionary subscripts replacing linear scans; precompiled regex in `XMPSchema`; collapsed filter loops; capped file concurrency at 16; zero-memory (should-not-cache) EXIF during scans. |

---

## [v1.1.0] — 2026-10-13

Small but meaningful polish release on top of v1.0 — focusing on **security**, **grid ergonomics**, and **visual polish**. No feature bloat; just the things that kept us up at night.

### 🔒 Security Hardening

| What | Why | Impact |
|---|---|---|
| Refuse symlinked or non-XMP sidecar files | Prevent symlink traversal attacks on untrusted photo folders | Sidecar writes are now safe against external links pointing to arbitrary paths |
| Resolve symlinks after directory creation + contain routed output | Prevent "escape the destination" attacks via symlinks in the target folder tree | Files can no longer be written outside the chosen export destination |
| Sanitize dot-only path components (`.` and `..`) | Mitigate ambiguity in path canonicalization | Cleaner, safer relative paths during routing |
| Re-check sidecar containment post-move (round 1) | Ensure sidecars land inside the destination even when nested folders have symlinks | Sidecar safety verified after the fact, not just before |
| Fix non-deterministic namespace collision in `mergeAttributes` | Set-based merging of XMP attributes could produce different output across runs | Deterministic metadata export — sidecars are identical on re-runs |
| Stop Move Originals from deleting uncopied sources | A copy-only transfer shouldn't also remove the source file | Move Originals mode now correctly only moves what it copied |

**Residual risks**: We still trust directory listings for photo scanning. If a folder contains thousands of symlinks, `readdir` performance may degrade. Mitigation: add an optional `.ducksortignore` to exclude large or suspicious trees (tracking issue open).

### 🧭 Grid & Sort UX

| What | Why |
|---|---|
| Unified single sort dropdown in the top window toolbar and macOS menu bar | Collapsed a scattered set of corner icons, header buttons, and popover menus into one coherent control. One click → choose Date / Name / Size / Custom Rules. |
| Grid view header with compact sort menu icon (`⚤`) | Replaced the redundant header bar entirely. The grid is now fully edge-to-edge with maximum vertical space for thumbnails. |
| Sort by date, name, and file size controls in grid view header + filter popover | Inline sorting and filtering without leaving your workflow. No more popping out a separate settings dialog to sort. |
| Hide the dropdown chevron arrow indicator on the sort toolbar button | Visual polish — macOS-native menus don't show nested chevron indicators. Looks cleaner, reads better. |

### 🎨 Appearance & Assets

| What | Why |
|---|---|
| Dynamic dark/light dock icon switching | The dock icon now automatically swaps between dark and light variants matching your macOS appearance setting. Settings selector in the Preferences pane. |
| New 3D duck artwork for `AppIcon.icns` | Fresh visual identity — updated gradient background, rendered with proper alpha channel support. |
| Configure DMG volume icon | The mounted disk image now shows a custom DuckSort icon instead of the generic computer graphic. |
| Standardize dock icon scaling, squircle radius, shadow | Adheres to macOS human-interface guidelines for icon rendering under the magnifying glass. |

### ⚙️ Fixes & Improvements

| Category | What | Why |
|---|---|---|
| **Concurrency** | Isolated dock icon notification handling to `@MainActor` Task | Race condition between background thread updates and main-thread UI could cause a crash on status change. |
| **Lifecycle** | Prevent `dispatch_once` deadlock in `appIconStyle` loading | A circular initialization dependency caused the app to freeze on launch if called from a background queue. |
| **Onboarding** | Cleaned up outdated EXIF references, polished navigation tour links | The first-run walkthrough mentioned deprecated features and dead links. |
| **Documentation** | Rewrote README for clarity and usability | Original README was a wall of text. Now structured with Quick Start, Core Features, Keyboard Shortcuts, and Build sections. |

---

## [v1.3.0] — 2026-11-20

Full-system stability, privacy, and performance release — fixing critical crash, data-loss, and UI-freeze bugs uncovered across the entire codebase, plus major scrolling, transfer, and metadata optimizations.

### 🛡️ Critical Fixes & Data Safety

| Area | What Changed |
|---|---|
| **XMP Sidecar Engine** | Fixed guaranteed `NSRangeException` crash in `XMPTaggingService.mergeDescription` when updating or clearing captions on existing sidecars; fixed malformed `<<rdf:Description` output on self-closing tags; escaped `$0`/`$1`/`\` regex backreferences in tag names and IPTC fields; replaced per-process `Set.hashValue` with deterministic SHA-256 hashing for `xattr` freshness checks. |
| **EXIF Privacy Sanitizer** | Fixed `EXIFSanitizer.sanitizeImage` to set `kCFNull` (instead of `removeValue`) so ImageIO actually strips GPS coordinates and camera/lens serial numbers when exporting. |
| **Safe File Transfers** | Deferred orphan `.xmp` deletion in `FileTransferService` until after all jobs finish (preventing RAW+JPEG sibling races and never deleting source sidecars on write failure); made `RoutedTransferService` `.overwrite` copy to a temp sibling and atomically replace; added pre-creation ancestor symlink containment checks before `createDirectory`. |
| **Concurrency & Crashes** | Eliminated potential double-resume crash in `FaceClusteringService.detectFaces`; fixed cross-string `String.Index` crash risk in subfolder filtering; moved synchronous XMP sidecar I/O and `PreFlightVisualizerView` simulation off `@MainActor`. |
| **Keyboard Focus Isolation** | Prevented the global keyboard monitor in `ContentView` from firing culling actions on the background grid while Settings, Activity Console, Onboarding, or modal sheets are active; required plain (unmodified) keys for `0–5`, `z`, `x`, `u`; fixed inverted `[` / `]` category cycling. |

### 🐛 Bug Fixes

- **Metadata & EXIF:** Properly apply GPS `S`/`W`/below-sea-level signs; fixed scrambled EXIF flash mode bitmask (`0x18`); fixed XMP fallback parsing for `exif:FocalLength`, APEX `ApertureValue` (`2^(Av/2)`), and `flashFired`.
- **Insights Dashboard:** Fixed focal length and aperture bucket boundaries so fractional zoom focal lengths (e.g., `24.5mm`, `50.2mm`) and `f/2.8` are categorized accurately; collapsed 7 passes into a single pass.
- **Folder Indexing & Scanning:** Added `"/"` path boundary checks in `FolderTreeIndex` so sibling folders with shared prefixes never false-match; caught per-file `resourceValues` errors in `FileScanner` so one unreadable file won't abort a scan; classified `.raw`, `.avif`, `.heics`, and `.heifs` accurately.
- **ViewModel & Undo/Redo:** Fixed `rejectAndAdvance` stale-index bug; cleared `CullingUndoManager` and caches on scan/clear; fixed task cancellation guards and weak `self` captures; fixed `PhotoIndexStore` stale rating/pick entries on re-index.
- **Settings & UI:** Fixed Contact vCard import prompting for the file twice; fixed `OnboardingFlow` marking source picked when cancelled; refreshed `FolderTreeNode` when library contents change; preserved Settings tab state on re-focus; fixed `UserPreferences` overwriting defaults on first launch and re-saving during `clear()`; allowed modifier combos in `TagHotkeyRules.reservedReason`; removed dangling `⇧⌘X` shortcut row; fixed `IOSurfaceMetalRenderer` ARGB histogram channel order.

### ⚡ Performance Optimizations

- **Faster Transfers:** `CollisionResolver.resolve` now stats and compares file sizes before streaming SHA-256 hashes (skipping hashing on size mismatch); IPTC preferences are read once per transfer plan instead of per file.
- **Parallel Metadata:** `MetadataReaderActor.batchMetadata` now runs in bounded parallel chunks off-actor instead of serializing onto a single actor; guarded UTF-8 XMP fallback against loading >1 MB corrupt binary files into RAM.
- **Smoother Scrolling & UI:** Eliminated `@Published` spam in `ScrollStateObserver`; stopped `PhotoSetCell` `.onHover` from triggering 3072px full-res decodes; gated `.trace`/`.debug` logs out of `@MainActor` `LogConsoleStore` hops; coalesced `tagStore.objectWillChange` refreshes; broke recursive `sortOption`/`sortOrder`/`sortDirection` `didSet` cascade; cached `DateFormatter` instances in `LargeImageViewerSidebar` and `LogConsoleView`.
- **Disk & Scanner I/O:** `DiskThumbnailCache` now encodes JPEG directly via ImageIO `CGImageDestination` (avoiding TIFF round-trips) and tracks overwrite sizes accurately; `FileScanner` reads prefetched `resourceValues` before standardizing URLs; `PhotoIndexStore` pre-normalizes feature prints for single-`vDSP_dotpr` cosine similarity; batched `TagStore.ensureTags(named:)`.

### 🧪 Testing & Build

- Added `AuditRegressionTests` (10 new tests) bringing the suite to **110 tests across 21 suites** — all passing.
- Excluded `Info.plist` in `Package.swift` for clean, zero-warning `swift test` builds.
- Extracted `CullingUndoManager`, `FolderTreeIndex`, and `InsightsCalculator` from `PhotoLibraryViewModel`.

---

## [v1.3.1] — 2026-11-20

Major performance, responsiveness, and UI polish release built for 5,000+ photo libraries — eliminating Xcode hang risks, saturating all CPU cores for thumbnail decoding, making the large viewer open instantaneously, and moving the thumbnail size slider into the top glass toolbar.

### ⚡ Massive Speed & Responsiveness Gains

- **Full-Core LIFO Thumbnail Engine:** Raised `ThumbnailService` decode concurrency to `max(8, activeProcessorCount * 2)`, switched `AsyncSemaphore` from FIFO to LIFO so visible cells always jump ahead of off-screen tasks, made `DiskThumbnailCache.image(for:size:)` `nonisolated` (lock-free multi-core reads with zero actor contention), right-sized Retina cache buckets (`220 / 320 / 440 pt`), and enabled single-pass hardware JPEG/HEIF decoding with two-stage embedded previews for RAWs.
- **Instant Large Image Viewer:** Replaced the thousands-of-pages `LazyHStack` in `LargeImageViewer` with direct active-photo rendering, added `ThumbnailCache.global.anyCachedImage(for:)` for frame-0 thumbnail promotion, used fast full-size embedded RAW previews (`≥1600 px`), removed array copies in `FilmstripView`, and deferred neighbor preloading by 150 ms so the focused photo gets 100% of disk/CPU bandwidth first.
- **Two-Pass Metadata Loading:** Pass 1 reads lightweight `.xmp` sidecars in parallel (32 workers) so flags, star ratings, tags, and captions appear immediately; Pass 2 quietly trickles full ImageIO EXIF (4 workers) with live progress in the bottom-right pill without re-sorting or cancelling visible thumbnails mid-load.
- **Zero-`GeometryReader` Grid Scrolling:** Removed per-cell `GeometryReader`s and `CellFramePreferenceKey` in `PhotoGridView` (using pure-math marquee hit-testing + non-`@State` scroll offset tracking), pre-cached dynamic `NSColor`s in `Theme.Color`, and skipped redundant `FolderTreeIndex` rebuilds on rating/pick edits.

### 🧭 Toolbar & Grid UI

- **Top Glass Toolbar Slider:** Moved the thumbnail size slider (`120...360` + small/large photo buttons) from the bottom footer bar into the top macOS glass toolbar.
- **Edge-to-Edge Grid + Floating Glass Pill:** Replaced the full-width bottom footer bar with a compact floating `.ultraThinMaterial` status pill in the bottom-right corner showing status messages and live background EXIF progress.

### 🐛 Fixes

- **Fuji `.HIF` / HEIF Rotation:** Excluded `.hif`/`.heic`/`.heif` from the RAW-only embedded preview fast path and added `ensureOrientedIfNeeded` in both `LargeImagePane` and `ThumbnailView` so vertically shot `.HIF` photos always display upright.
- **Xcode Hang Risks & Warnings:** Eliminated `.userInitiated` → `.default` QoS priority inversions in `LargeImagePane` and `ThumbnailView` using dedicated `.default`-QoS decode queues; fixed the SwiftUI `"Publishing changes from within view updates"` warning in `ExportRuleStore` / `SettingsRulesPaneView`.
- **GitHub Actions CI:** Added `working-directory: DuckSort` to `.github/workflows/swift.yml` so `swift build` and `swift test` run cleanly in CI.

---

## [v1.3.2] — 2026-11-21

Visual polish and ergonomics release — refining the grid badges, status pill, Large Image Viewer controls, and live theme updates.

### 🎨 UI & Visual Polish

- **Frosted Glass Grid Badges:** Replaced solid opaque format (`RAW + HEIF`, `JPEG`, `RAW`), edit wand, pick/reject flag, and star rating pills with translucent `.ultraThinMaterial` glass capsules with colored dot/icon accents so photos stay the visual hero.
- **Compact Contact-Sheet Mode:** Sliding the grid thumbnail size below `155 pt` hides subtitles and tag pills and tightens cell padding for a clean, dense contact sheet.
- **Auto-Fading Status Pill:** Transient messages in the bottom-right floating status pill now auto-fade out after 3 seconds, staying pinned only while background EXIF or transfer work is active.
- **Floating Glass Viewer Controls & Collapsible Inspector:** Kept the macOS titlebar band clear of overlapping text and placed a clickable frosted glass bar just below it with filename/format, **Edit in Photomator (`E`)**, **Toggle Inspector (`I`)**, and **Close (`Esc`)**; wired `I` to smoothly collapse/expand the right inspector sidebar.
- **Culling Feedback Toast:** Rating (`1–5`), clearing (`0`), picking (`Z`), rejecting (`X`), or unflagging (`U`) in the viewer flashes a subtle frosted glass HUD capsule above the filmstrip.
- **Live Accent Color & High Contrast:** Changing Accent Color or High Contrast in Settings now redraws the main window and sidebar live.

---

## [v1.4.0] — 2026-12-16

Major data-safety, keyboard workflow, and XMP/Photomator interoperability release — incorporating PRs #7, #8, #9, and #10 by Gavin Carothers (`gcarothers`).

### 🏷️ XMP Interoperability & Embedded Metadata (#9)

- **Opt-In Embedded Metadata for Photomator:** Added an **Embed metadata in copies** checkbox (unchecked by default) in the Copy Originals preview. When enabled, DuckSort stamps ratings, picks, keywords, and captions from the exported XMP packet into copied images using a bundled `miniperl` 5.42.0 + vendored `ExifTool` 13.65 runtime, while keeping XMP sidecars and leaving source originals untouched.
- **Namespace-Aware XMP Preservation:** Replaced string-based XMP editing with namespace-aware XML parsing and patching (`XMPDocument`, `XMPEditor`) so unrelated XMP metadata is preserved and sidecar writes remain atomic.
- **Conflicting Sidecar Protection:** Matches both basename and full-filename sidecars, warns once per scan on conflicts, and blocks edits/transfers for photos with conflicting sidecars.
- **Staged Publishing:** Stages each stamped copy before publishing; a stamping error stops the batch while leaving earlier completed copies intact.

### 🛡️ Export Safety & Cache Freshness (#7)

- **Collision-Safe Destination Naming:** Preflight and execution now share a single destination planner that reserves basenames across RAW, JPEG, `.photo-edit`, and `.xmp` sets with a shared suffix on collisions. Routed transfers skip verified identical sets, stop on hash read errors, and remove the unsafe overwrite option.
- **Normalized Destination Paths:** Normalizes symlinked destination bases (e.g. `/tmp` vs `/private/tmp`) before building preview and transfer paths so valid destinations no longer trigger false "Outside Destination" blocks.
- **Safer Move & Current Edits:** Preserves source sidecars when XMP reads fail, retains shared sidecars if sibling files remain, surfaces failed cleanup removals in the UI, waits for pending sidecar writes before transferring, and strips both attribute and element representations when clearing ratings/picks.
- **Fresh Thumbnails:** Memory and disk thumbnail cache keys now include file identity, size, and timestamps so replaced photos at the same path invalidate stale thumbnails.

### ⌨️ Unified Keyboard Culling Workflows (#8)

- **Grid & Viewer Speed Culling:** Speed Culling now advances focus in both the grid and viewer; rejecting a photo keeps focus on the next visible photo without skipping.
- **Single-Step Undo on Clear (`0`):** Pressing `0` clears ratings, picks, and tags in one undoable edit restored together by `⌘Z`.
- **Stricter Shortcut Matching:** Modifier-specific custom tag bindings (e.g. `Shift+Z`) take precedence over plain `Z`, undo/redo require exact modifiers (`⌥⌘Z` no longer triggers undo), and equivalent modifier spellings cannot claim duplicate tags.

### 🐛 Sidebar Launch Fix (#10)

- **No Reentrant Table Layout at Launch:** Initialized `expandedCategoryIDs` in `TagsSectionView.init` instead of `.onAppear`, eliminating AppKit's reentrant `NSTableView` layout warning on startup.

---

## [v1.4.1] — 2026-12-16

Diagnostics and test coverage polish release — making strict XMP sidecar errors clear and actionable in both UI banners and the Activity Console.

### 🔍 Clearer XMP Sidecar Errors & Activity Console Logging

- **Specific XMP Validation Reasons:** Added `SidecarError.unsupportedXMP` so when DuckSort refuses to touch a sidecar with duplicate or unsupported XML structures, it explains why (e.g. `"DSCF4544.xmp was left untouched because it contains duplicate xmp:Rating fields."`) instead of reporting a generic `"isn't an XMP sidecar"` error.
- **Export Failure Reasons:** Copy and Move summaries (`TransferSummary`, `RoutedSummary`) now surface the specific sidecar failure reason in the UI banner instead of only a failure count.
- **Contextual Recovery Guidance:** Updated `ErrorFormatter` so XMP/sidecar banners point users to inspect the `.xmp` sidecar and check the Activity Console (`⇧⌘C`) instead of generic volume/permission suggestions.
- **Activity Console Logging:** Logged XMP validation and export sidecar failures with full file paths to `AppLogger.metadata` and `AppLogger.transfer` so every affected sidecar appears in the Activity Console (`⇧⌘C`).

### 🧪 Expanded Full-Family Test Coverage

- Added 9 new test cases across `TransferSafetyTests` and `StampedCopyTests` covering full **RAW + JPEG + `.photo-edit` + `.xmp`** sets for routed/unrouted Copy and Move, Photomator XMP preservation, embedded metadata stamping, and duplicate-field XMP protection (**167 tests across 29 suites**).

---

## [v1.4.2] — 2026-12-16

Pre-Flight Visualizer polish release — showing `.xmp` sidecars directly in the dry-run folder tree so file counts match what lands on disk.

### 🧭 Pre-Flight Smart Routing Visualizer

- **Preview `.xmp` Sidecars:** Generated and copied `.xmp` sidecars now appear in the simulated target folder tree with **`Generated XMP`**, **`XMP sidecar`**, or **`Rename XMP`** badges (matching `CollisionResolver`'s exact destination naming).
- **Accurate File Counts:** Folder badges and top `New` / `Rename` totals now include `.xmp` sidecars so the preview count matches the exact number of files created in each destination folder.
- **Singular/Plural Polish:** Fixed `"1 files"` → `"1 file"` in both the source and simulated target panes.

---

## [v1.5.0] — 2026-12-16

Built-in GitHub Releases updater release — check for updates, read release notes, and download/open the latest `DuckSort.dmg` right from DuckSort.

### 🔄 Built-In Software Updates

- **Settings → Updates Tab:** Displays your installed version/build, live update status, a **Check for Updates** button, release notes preview, **Download & Open DMG** / **View on GitHub** actions, and an **Automatically check for updates on launch** toggle (enabled by default).
- **Menu Bar Integration:** Added **DuckSort → Check for Updates…** (automatically updates to **Update Available (vX.Y.Z)…** when a startup check finds a newer release).
- **Zero External Dependencies:** Uses GitHub's Releases REST API directly over `URLSession` with semantic version comparison (`AppUpdateService`, `AppUpdateServiceTests` — **169 tests across 30 suites**).

---

## [v1.5.1] — 2026-12-16

Tag color polish release — newly scanned/discovered people and tags now get randomized, well-distributed colors instead of all defaulting to blue.

### 🎨 Randomized Colors for Discovered Tags

- **Balanced Random Tag Colors:** Replaced the hardcoded `#007AFF` blue in `TagStore.ensureTags(named:)` with `nextRandomDistinctColor()`, which picks randomly from the least-used colors in a 16-color palette (`TagStore.tagColorPalette`) for both scanned/discovered tags and newly added tags.

---

## [v1.5.2] — 2026-12-16

1-click **Install & Relaunch** self-update release — no manual DMG dragging required.

### 🔄 Automatic In-Place Updates

- **1-Click Install & Relaunch:** Clicking **Install & Relaunch** in **Settings → Updates** now downloads the release DMG in the background, silently extracts and strictly verifies `DuckSort.app`, swaps it in place with automatic rollback protection, and relaunches the new version automatically (keeping a secondary **Download DMG** option as well).
- **Strict Packaging Verification:** Updated `package_app.sh` to run `touch` before `xattr -cr` and verify `codesign --verify --deep --strict` automatically on every build (**170 tests across 30 suites**).

---

## [v2.0.0] — 2026-12-19

Major release introducing local on-device **People** face review, recognition, selective XMP tagging, and on-demand verified model downloads — plus sidebar and workflow polish.

### 👤 Local People Workspace & Face Recognition (PR #11)

- **On-Device Face Detection & Recognition:** Apple Vision scans first, then YuNet 1280 checks for additional faces; AuraFace generates local embeddings for recognition across shoots. All analysis runs locally on your Mac.
- **Review & Grouping:** Review similar faces together in the resizable **Similar Faces** sheet, save unnamed groups, inspect close-ups, filter photos with unconfirmed faces, and rename or merge confirmed people independently of photo keywords.
- **Selective XMP Tagging with Live Progress:** Apply confirmed names to checked photos from the **Apply Confirmed Tags** sheet with a live progress bar (`completed / total`), preview, and batch undo. Confirmed people tags always land in the **People** category (creating it if needed). Press `P` to apply suggestions to the focused photo.
- **On-Demand Model Downloads:** Download `YuNet 1280` + `AuraFace` directly from the People window or Settings (`people-models-v1` release). DuckSort verifies SHA-256 hashes for both archives and extracted `.mlmodelc` bundles, stores models by content hash, and reuses them offline with automatic corruption repair.
- **Shareable Face Examples:** Export and import confirmed face examples as compressed `.json.zst` files (kept separate from public releases).

### ✨ Workflow & UI Polish

- **Sidebar Tag Search & A–Z Sorting:** Added a quick search button right next to **Clear** in the sidebar tag bar (`Search tags…`) with auto-expanding matches, and sorted all tags alphabetically within each category.
- **Thumbnail Loading Indicator:** Photo tiles now display a subtle spinning `ProgressView` while thumbnails are decoding, disappearing as soon as cached or EXIF previews arrive.
- **Resizable Similar Faces Sheet:** Drag any edge or corner of **Similar Faces** to scale it larger (with a `740 × 520` minimum size constraint).
- **Verified Test Suite:** All **239 tests across 34 suites** passing.

---

## [v2.0.1] — 2026-12-19

Quick follow-up release adding sidebar tag reorganization and refreshed onboarding.

### ✨ Improvements

- **Move Tags Between Categories:** Right-click any tag in the sidebar and choose **Move to Category** to move it between categories (or create a new **People** category on the fly if one doesn't exist yet).
- **Updated Welcome Guide:** Highlights local on-device **People** face recognition (`⇧P`) and reflects the updated `P` shortcut for applying People tags.

---

## [v2.1] — 2026-12-20

Seamless companion workflow with **DuckDevelop**, configurable **Edited** companion export folders with full embedded XMP metadata, and a refreshed Light Mode icon.

### ✨ Highlights

- **DuckDevelop Integration:** Send selected photos or all flagged photos directly to **DuckDevelop** from the top toolbar, Large Image Viewer, or right-click context menu.
- **Live `.duckdevelop` Sidecar & Edit Sync:** DuckSort recognizes `.duckdevelop` recipe sidecars alongside RAW/JPEG/HIF sets and displays live edit badges as you develop photos in DuckDevelop.
- **Configurable Edited Companion Export Folders:** Enable **Also export developed photos via DuckDevelop** inside any Export Rule to automatically render developed JPEG/TIFF/PNG/JXL copies into a parallel sibling `<Folder> Edited` tree mirroring every subfolder (e.g. `Game One (Date)/Cash` untouched + `Game One (Date) Edited/Cash` developed) with lossless embedded XMP metadata.
- **New Crisp Ocean-to-Cobalt Light Mode Icon:** Higher-contrast macOS Light Mode gradient that makes the white duck and photo stack pop cleanly in the Dock.
- **Verified Test Suite:** All **242 tests across 35 suites** passing.

---

## [v2.1.7] — 2026-12-21

Workflow and culling upgrades adding EXIF filtering, live folder watching, tag copy/paste, and move undo.

### ✨ Highlights

- **EXIF Filters:** Filter shoots by camera model, lens, and focal length directly from the filter popover.
- **Live Folder Watcher:** Automatically picks up newly added, modified, or deleted photos and sidecars on disk without rescanning manually.
- **Tag Copy & Paste (`⌥⌘C` / `⌥⌘V`):** Copy tags from one photo and paste them onto one or more selected photos with single-step undo.
- **Move Undo & Person Review Faces:** Undo file moves safely and jump straight into reviewing faces for any person.

---

## [v2.2.0] — 2026-12-23

Companion sidecar support for DuckDevelop's `.duckdevelop-fx` edits.

### ✨ Highlights

- **`.duckdevelop-fx` Sidecar Pairing:** Recognizes, counts, displays, and transfers `.duckdevelop-fx` companion sidecars alongside `.duckdevelop`, RAW, HEIF, JPEG, and `.xmp` files.

---

## [v2.2.1] — 2026-12-24

Quick navigation between DuckSort, DuckDevelop, and Finder from anywhere in the app.

### ✨ Highlights

- **Context Menus Everywhere:** Added **Open in DuckDevelop** and **Reveal in Finder** to right-click context menus across the Grid, Filmstrip, and Large Image Viewer.

---

## [v2.2.2] — 2026-12-24

Code-review hardening release for `.duckdevelop-fx` sidecars and DuckDevelop launching.

### 🐛 Fixes

- Fixed `.duckdevelop-fx` scanning and live folder-watcher updates, unified `DuckDevelopLauncher`, fixed selected file counts with companion sidecars, and added regression tests.

---

## [v2.2.3] — 2026-12-24

Added HEIF (`.heic`) export support across Export Rules and DuckDevelop batch exports.

### ✨ Highlights

- **HEIF (`.heic`) Export via DuckDevelop:** Added `HEIF (.heic)` with adjustable quality (60–100%) to Export Rules (Settings and Rule Editor) and added **HEIF (.heic, 92%)** to the **Export Flagged via DuckDevelop** toolbar menu.

---

## [v2.2.4] — 2026-12-25

Major responsiveness, zooming, and Fujifilm (`X-H2S`, `X-T5`, `X100VI`) performance release — keeping AuraFace on-device recognition intact while accelerating everything around it.

### ⚡ Smooth Zooming & Instant High-Res Pop-In

- **120 Hz Direct Trackpad Zoom & Momentum Pan:** Direct AppKit trackpad/mouse bridge delivers smooth cursor-anchored pinch and scroll zoom, rubber-band snap-back below Fit (`1.0×`), two-finger momentum panning clamped to photo edges, and cursor-anchored double-click `Fit ↔ 1:1` toggle.
- **Instant Sharp Photo on Settle:** Holding arrow keys skips heavy intermediate decodes so burst flipping stays instant; stopping on a photo immediately pops in a crisp `4096 px` render (and auto-upgrades to `8192 px` full resolution when zooming past `1.75×`).

### 📷 Fujifilm (`X-H2S`, `X-T5`, `X100VI`) & RAW Fast Lanes

- **64 KB `.RAF` Thumbnail Fast Lane & Instant EXIF:** Uses POSIX `pread()` to read just the first 64 KB of `.RAF` embedded JPEGs for Stage-1 thumbnails (~240× less SSD I/O on 40.2 MP `X-T5`/`X100VI` files) and 96 KB + CFA tag `0x0100` for instant EXIF & true sensor dimensions (`7728 × 5152` / `6240 × 4160`) without waking `RawCamera.bundle`. Also added POSIX `pread()` preview extraction for Canon `.CR3` (`PRVW` box).
- **2–4× Lighter `.HIF` Memory Footprint:** Decodes 10-bit Fujifilm `.HIF` and 40.2 MP viewer previews into lightweight hardware-backed buffers instead of 64/128-bit float bitmaps.

### 🚀 Grid, Filmstrip, Culling & People Speedups

- **Zero-Flicker Grid & 40 fps Filmstrip:** Path-indexed `peekImage` hits RAM synchronously without main-thread `stat()` calls; `Equatable` grid and filmstrip cell isolation redraws only changed cells; filmstrip prefetching debounces during burst scrubbing.
- **O(1) Speed Culling & Write-Through SQLite Cache:** Rating (`1–5`) and flagging (`Z`/`X`/`U`) update photos in place without re-sorting; fast ASCII natural sorting; 12-worker parallel XMP writes; off-MainActor `TagStore` JSON saves; POSIX `stat()` SQLite fingerprinting with write-through updates after XMP edits.
- **Faster People / AuraFace Pipeline:** Decodes `3200 px` frames for face detection (~5× less work on 40–60 MP files with identical accuracy) and accelerates AuraFace embedding matching with Apple Silicon `cblas_sgemv` matrix math.
- **Verified Test Suite:** All **270 tests across 42 suites** passing.

---

## [v2.2.5] — 2026-12-26

Code-review hardening and polish release on top of `v2.2.4` — strengthening RAW preview bounds safety, external disk-edit cache invalidation, zoomed viewer interactions, background decode cancellation, and SQLite write-through coverage.

### 🛡️ Hardening & Fixes

- **Crash-Proof Malformed RAW Bounds:** Added overflow-safe 64-bit box bounds checks for Canon `.CR3` (`largesize`) and strict full-length embedded JPEG verification across `.RAF`, `.CR3`, and TIFF RAW previews so corrupt or truncated files fall back safely without crashing.
- **Instant Peek + External Disk-Change Refresh:** Kept 0 ms Frame-0 `peek` rendering while verifying file timestamps in the background so photos edited or deleted outside DuckSort immediately refresh in the viewer and grid.
- **Viewer Zoom & Menu Polish:** Preserved `Control + Click` context menus while zoomed in, balanced cursor hand-icon push/pop across teardown and double-clicks, paused viewer mouse/scroll capture when overlays or sheets are open, and used true sensor pixel dimensions for double-click `1:1` zoom.
- **True In-Flight Decode Cancellation:** Cancelling rapid-scrub frames or neighbor preloads now immediately aborts detached high-res background decodes, and format toggles (`RAW | HIF/JPEG`) no longer inherit the rapid-scrub settle delay.
- **Complete SQLite Cache Sync & Green CI:** Added SQLite write-through updates for captions, Undo/Redo, Clear Tags, and Clear (`0`) with microsecond timestamp precision, plus macOS 26/27 GitHub Actions compatibility (**272 tests across 42 suites**).

---

## [v2.2.6] — 2026-12-26

Inspector UI polish, faster settled AI Vision suggestions during rapid arrow-key scrubbing, and strict macOS 27.0+ runtime enforcement.

### ✨ Improvements & Fixes

- **Clean Inspector Dividers:** Removed double divider lines and empty gaps in the Large Viewer Inspector when `AI Vision Machine Learning` or `Caption` sections have nothing to show yet.
- **Instant Settled Vision ML:** Cancels skipped-photo Vision ML jobs while holding arrow keys so the photo you stop on classifies immediately instead of waiting behind intermediate frames.
- **Strict macOS 27.0+ Enforcement:** Added an explicit macOS 27.0+ runtime check on launch alongside `LSMinimumSystemVersion = 27.0`.

---

## [v2.3.0] — 2026-12-29

Smarter DuckDevelop routed exports for Apple Photos and per-person delivery, flat originals without RAW duplication, live Grid toolbar rules, and transfer reliability hardening.

### 📂 Configurable Exports & Apple Photos Workflow

- **Flat Deduplicated Developed Folder:** Export rules can now generate a single deduplicated copy of every developed photo (with embedded XMP/IPTC keywords) ready to drag straight into Apple Photos alongside your per-person sorted delivery folders (e.g. `Game One Edited/` and `Game One Edited Sorted/Alex/`).
- **Keep Originals Flat (Zero Duplicate RAWs):** Toggle **Sort originals into subfolders** off on any export rule to keep one flat copy of your RAWs and edit sidecars (`.duckdevelop`, `.duckdevelop-fx`, `.photo-edit`, `.xmp`) without duplicating large RAW files across multiple tagged people, while still routing developed JPEGs into each person's folder.
- **All Exports Stay Inside Your Destination:** Developed folders (including optional custom subfolders) now always stay inside your chosen destination directory—even on single-level rules—with automatic clean spacing for folder suffixes (e.g. `RAW's` → `Game One RAW's`) and live previews in Settings and Pre-Flight.
- **Live Grid Toolbar Export Rule Menu:** The top toolbar in Grid View now tracks export rule changes live and shows each rule's folder structure and developed outputs clearly.

### 🛡️ Faster, Safer DuckDevelop Exports & Codebase Hardening

- **Render-Once, Stamp-Once Export Engine:** Multi-person photos are now rendered by DuckDevelop and XMP-stamped **once** off the main thread, then distributed via collision-safe copies (never deleting or overwriting existing files).
- **Responsive Cancellation & Honest Error Reporting:** Cancelling mid-export cleanly terminates the headless DuckDevelop process and refreshes moved source folders, and transfer + DuckDevelop warnings/errors are combined so nothing is hidden.
- **Verified Test Suite & Concurrency Hardening:** Isolated unit tests from live user stores/preferences, tightened Swift 6 `@MainActor`/`Sendable` isolation, and verified all **281 tests across 42 suites**.

---

## [v2.4.0] — 2026-12-29

Major runtime, People, Grid, and Large Image Viewer performance overhaul — delivering smoother 120 Hz zooming, faster GPU-direct thumbnail rendering, and dramatic speedups on large shoots without reducing photo resolution.

### ⚡ Grid & Large Image Viewer Speedups

- **120 Hz GPU-Direct Zoom & Pan:** The Large Image Viewer now renders images directly on a hardware `CALayer` and drives pinch/scroll/double-click zoom and pan via `CATransform3D`, cutting SwiftUI view invalidations by over **700×** during zooming while keeping full photo resolution.
- **GPU-Native 32-Bit BGRA Thumbnails:** Grid thumbnails (including warm disk-cache hits) are normalized off the main thread into macOS's native 32-bit BGRA format and painted directly onto `CALayer`s, eliminating main-thread pixel swizzling while preserving alpha on transparent images.
- **O(1) Grid & Filmstrip Diffing:** Replaced O(N) photo-array equality checks with a monotonic revision counter and paused hidden Grid scroll-sync/prefetch work while the Large Viewer is open.
- **Cleaner Grid Cells:** Removed the grey hover border around thumbnails while keeping the blue focus and green selection rings.

### 🚀 Runtime, People & Export Performance

- **Instant Sidebar, Tagging & People Lookups:** Replaced repeated linear scans with O(1) folder membership indexes, revision-keyed `pendingConfirmedTagCount()`, memoized `PeopleReview` suggestions and confirmed person names, non-blocking `FaceCropLoader.cachedCrop` (zero main-thread `stat()`), and single-publish batched tag edits (`setTagsBatch`, `deleteCategory`, `deleteTag`).
- **Faster Transfers, Metadata & Parallel Exports:** Eliminated O(N²) collision planning overhead, switched sidecar existence checks to POSIX `lstat()`, added a fast-path EXIF timestamp parser, deduplicated routing containment checks, parallelized People keyword stamping (12 workers) and DuckDevelop export stamping/copy fan-out with accurate cancellation reporting, and moved disk thumbnail JPEG encoding off-actor.
- **Verified Test Suite:** Added automated runtime and rendering benchmark suites; all **297 tests across 44 suites** passing.

---

## [v2.4.1] — 2026-12-29

Instant arrow-key filmstrip scrubbing on 5,000+ photo shoots, elimination of main-thread beach balls when tagging with large face libraries, and full-screen Large Image Viewer layout polish.

### ⚡ Instant Filmstrip & Large Viewer Scrubbing

- **Instant Preview + ~0.75 s Full-Res Upgrade:** Holding arrow keys in the Large Image Viewer now paints every photo immediately via a dedicated `.userInteractive` preview pipeline and 250-photo RAM preview cache (with rolling directional lookahead), then snaps smoothly to crisp 4096 px full resolution once you pause on a photo for ~0.75 s.
- **Persistent GPU `CALayer` Canvas:** Keeps the viewer's `ZoomEventHostView` permanently mounted so stepping through uncached photos swaps only `imageLayer.contents` in 1 ns without recreating views or event monitors.
- **O(1) Recycled `CALayer` Filmstrip:** Replaced SwiftUI's 5,000-item `LazyHStack` filmstrip with a fixed-stride recycled AppKit `CALayer` strip (at most ~30 live cells for any library size) that pauses Stage-2 Retina upgrades and disk writes while arrow-key scrubbing.

### 🧠 People & Tagging Responsiveness

- **No More Tag + Arrow Beach Ball:** Replaced the O(N²) Copy-on-Write matrix builder and scalar loop in `PeopleReview.bestMatch` and `FaceClusters.suggest` with a zero-CoW `BucketBuilder` + Apple Silicon `cblas_sgemv` (and `vDSP.dot` in `FaceEmbedding.similarity`), keeping face suggestions instantaneous even with 21,000+ AuraFace embeddings.
- **Instant Tag + Next Photo:** Cached `selectedPhotoIDs` for O(1) `selectedPhotoSets`, froze the hidden 5,000-photo Grid while the Large Viewer is open, deferred `updateGlobalCounts()` during rapid viewer tagging, and allowed read-only arrow-key navigation while the previous photo's People XMP write finishes in the background.

### 🖥️ Grid & Full-Screen Polish

- **Full-Screen Viewer Toolbar & Inspector:** Keeps the `[DuckDevelop | Inspector]` pill flush left of the Inspector divider in windowed mode (never overlapping Quick Actions stars/flags), and uses macOS's native toolbar above the safe area with a clipped Inspector `ScrollView` in full screen so nothing gets cut off.
- **Clean Grid Cell Clipping:** Moved `ThumbnailView` corner clipping outside `.overlay` so aspect-filled thumbnails always stay cleanly inside their rounded cells.
- **Verified Test Suite:** All **299 tests across 44 suites** passing.

---

## [v2.4.2] — 2026-12-31

Major 10,000+ photo performance release eliminating hidden main-thread churn during culling, cutting cold and warm metadata load times, speeding up People face scanning, and keeping `tags.json` lean across rescans.

### ⚡ Culling, Grid & Viewer Responsiveness

- **Instant Reject & Advance (`X`):** Fixed a double-run derived update bug, added an in-place removal path when no flag filter is active, used O(1) index lookups, and stopped running spring animations over 10,000-item lists or while the Large Image Viewer is open.
- **O(K) Grid Clicks & Clears:** Plain grid clicks and selection clears now update only the changed photos instead of copying the entire library array twice.
- **Smoother 4K/8K Viewer & Hidden UI Freeze:** The Large Image Viewer now normalizes decoded frames to GPU-native 32-bit BGRA off the main thread, checks EXIF orientation only for HEIF containers, coalesces loader publishes, skips redundant reloads on unchanged cached frames, freezes hidden sidebar diffs while open, and guards `WindowConfigurator` against repeated configuration dispatches.
- **Faster Warm Grid Scrolling:** `ThumbnailView` now returns immediately on an exact RAM cache hit without dispatching a redundant disk `stat()`.

### 🚀 Faster Library Loads & Insights

- **Instant Insights Sheet:** `computeInsights()` now runs once when opening the Insights sheet instead of re-aggregating 10,000 photos on every UI redraw while open.
- **Faster Cold & Warm Metadata Pipeline:** Queries embedded XMP tags directly via `CGImageMetadataCopyTagWithPath` instead of serializing EXIF to XML and re-parsing with `XMLParser`, splits `SQLiteMetadataCache` lookups/stores into lock-minimal phases with parallel `stat()` and JSON work for large batches, carries discovered `.xmp` paths from `FileScanner` to skip missing sidecars and double reads, mutates `photoMetadata` in place to eliminate Copy-on-Write clones, and moves post-scan sorting off the main actor.
- **No More Bloated `tags.json`:** Stopped persisting ephemeral photo-UUID assignments into `tags.json` (XMP sidecars and SQLite remain the path-keyed durable source of truth), pre-sorted category tags once in `TagStore`, and kept legacy `tags.json` files loading cleanly.

### 🧠 People, Face Scanning & Background Polish

- **Faster YuNet & Recognizer Pipeline:** Reuses preallocated `CGContext`, planar buffers, and `MLMultiArray` inputs using Accelerate (`vImage`/`vDSP`) instead of allocating scratch buffers per tile, and reads dense Float32/Float16 outputs directly (with `Float16` pointer conversion gated to Apple Silicon so Intel builds remain clean).
- **Non-Blocking People Reviews & Faster Restore:** Stopped bumping `confirmationRevision` on unconfirmed face updates (eliminating O(N²) `pendingConfirmedTagCount()` scans during background analysis), added a `faceToPhotoID` reverse map, moved `.plist`/`groups.json`/`index` writes onto a utility queue, batched scan UI publishes, cached `modelIdentity` by per-file `stat()` bundle signatures, parallelized `restoreAll`, and consolidated `PeopleWorkspace` passes into a cached snapshot.
- **Background Polish:** Reused cached thumbnails and fast RAW previews in `VisionEngineActor`, moved `DiskThumbnailCache` launch scans/eviction/clearing off the actor executor, switched `PreFlightVisualizerView` to `LazyVStack` with an O(1) child map and cached `totalFilesCount`, and trimmed unused `FaceClusteringService` helpers.
- **Verified Test Suite:** All **306 tests across 44 suites** passing.

---

### How to Upgrade

1. Open **DuckSort → Check for Updates…** (or **Settings → Updates → Check for Updates**), or download directly from [GitHub Releases](https://github.com/Duckwithkeys/DuckSort/releases).
2. No migration needed — your existing tag packs, rules, and settings carry over seamlessly.
