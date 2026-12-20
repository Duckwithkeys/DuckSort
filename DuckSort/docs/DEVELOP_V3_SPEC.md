# DuckSort v3.0 — Complete Develop, Masking & Unified Export Specification (100% Photomator Parity + DuckSort Upgrades)

This specification documents the complete feature set required for DuckSort's built-in non-destructive photo editor (**Develop Mode**), targeting **100% functional parity with Photomator for macOS** plus DuckSort-native upgrades (People-aware masking, batch mask sync, and unified Master Move + Edited JPEG / Per-Person Export).

> **Invariants (must never break):**
> - Original files (`.RAF`, `.ARW`, `.DNG`, `.CR2`/`.CR3`, `.NEF`, `.JPG`/`.JPEG`, `.HEIF`/`.HEIC`/`.HIF`, `.TIFF`, `.PNG`, `.WebP`) are **never modified**.
> - All edits are stored non-destructively in paired `.duckedit` JSON sidecars that always move/copy alongside RAW + original JPEG + `.xmp` + `.photo`.
> - Existing DuckSort features (culling, flags, ratings, tags, sidebar search, People recognition, export rules, and `.photo` compatibility) remain 100% intact.

---

## 1. Universal Format & Color Pipeline

- **Supported Input Formats:**
  - **RAW:** `.RAF` (Fujifilm, incl. compressed X-Trans), `.ARW` (Sony), `.DNG` (Apple ProRAW, Leica, Adobe), `.CR2`/`.CR3` (Canon), `.NEF`/`.NRW` (Nikon), `.ORF`, `.RW2`, `.PEF`, `.SRW`, and all macOS `CIRAWFilter`-supported RAWs.
  - **Standard / 10-bit / HDR:** `.JPG`/`.JPEG`, `.HEIF`/`.HEIC`/`.HIF` (10-bit Fuji HIF & iPhone HEIC), `.TIFF`, `.PNG`, `.WebP`.
- **Smart Master Selection:** When a `PhotoSet` contains a RAW + JPEG/HEIF pair, Develop edits the **RAW** as master; standalone JPEGs/HEIFs/DNGs/ARWs/TIFFs/PNGs edit from their own source file.
- **Hybrid RAW Decode:**
  - Primary: Apple `CIRAWFilter` (hardware-accelerated, native macOS).
  - Optional Pro Backend: **LibRaw** (LGPL 2.1) + **LittleCMS2** (MIT) for edge-case sensors and maximum highlight recovery (no GPLv3 code).
- **Scene-Referred Linear Metal Pipeline:**
  - All inputs decode into a 16-bit half-float linear working space (`RGBAh`) on the GPU.
  - darktable-inspired **Sigmoid / Filmic RGB highlight roll-off** implemented natively in Apple Metal shaders for 60–120 FPS scrubbing.
  - **HDR / EDR Support:** Full Extended Dynamic Range preview & editing toggle on XDR/HDR Mac displays, plus HDR gain-map / 10-bit HEIF export.
  - **Live Histogram & Clipping Warnings:** RGB/Luminance histogram with toggleable highlight/shadow clipping overlays (`J`).

---

## 2. Complete Color & Tone Adjustments (100% Photomator Parity)

Every adjustment works both **globally** and **inside any selective adjustment / mask layer**, and follows **Photomator's calibrated slider ergonomics** — sliders are tastefully bounded and softly roll off at their extremes so nothing ever blows out, crushes harshly, or breaks into ugly artifacts even when pushed to the max:

### Slider Range Policy (Photomator-Calibrated)
- **Exposure:** **`-200%` to `+200%`** with soft filmic highlight/shadow roll-off (lifts or darkens cleanly without harsh clipping).
- **Bipolar Adjustments (`-100%` to `+100%`):** Brightness, Contrast, Highlights, Shadows, Whites, Blacks (Black Point), Texture, Clarity, Vibrance, Saturation, Temperature, Tint, Hue, Vignette Exposure, etc. — all capped at `±100%` with smooth photographic response curves.
- **Unipolar Adjustments (`0%` to `100%`):** Fade, Grain, Sharpen, Softness, Feather, Dehaze/Deband, LUT Intensity — capped at `100%` so maxing a slider stays clean and natural.

### Lightness & Tone
- **Exposure:** `-200%` to `+200%` with soft filmic highlight roll-off.
- **Brightness & Contrast** (`-100%` to `+100%`)
- **Highlights & Shadows** (`-100%` to `+100%`, texture-aware local recovery)
- **Whites & Blacks / Black Point** (`-100%` to `+100%`, absolute white/black point control)
- **Levels:** Input/output black, gray (gamma), and white points per channel (RGB, R, G, B).
- **Curves:** Multi-point spline curves for Master RGB, Red, Green, and Blue channels.
- **Texture & Clarity** (`-100%` to `+100%`, texture-aware fine detail and midtone micro-contrast without halos)
- **Fade** (`0%` to `100%`, matte / vintage lifted-black look)

### Color & Grading
- **White Balance:** Temperature, Tint, presets (Daylight, Cloudy, Shade, Tungsten, Fluorescent, Flash), and Neutral Eyedropper.
- **Color Balance (Color Wheels):** 3-way Shadow / Midtone / Highlight tint wheels + luminance/range controls.
- **Selective Color (HSL):** Independent Hue, Saturation, and Brightness per color range (Red, Orange, Yellow, Green, Cyan, Blue, Purple, Magenta) + on-image eyedropper.
- **Hue & Saturation + Vibrance:** Global saturation plus skin-tone-protecting vibrance.
- **Replace Color:** Eyedropper sample + Hue/Saturation/Brightness shift + Range tolerance.
- **Channel Mixer:** RGB output channel mixing for creative grading, split-toning, and infrared looks.
- **Black & White / Color Monochrome:** Per-channel B&W luminance mixer + single-hue monochrome tint.
- **Invert Colors** & **Sepia**.

### Detail, Optics & Film
- **Sharpen:** Intensity & Radius (unsharp mask / texture-aware sharpening).
- **Vignette & Inverted Vignette:** Exposure (darkening *or* brightening / inverted vignette), Black Point, Softness, Roundness, Feather, and Center point.
- **Grain:** Organic film-style grain (Amount, Size, Roughness).
- **Color Adjustments Presets & `.cube` LUTs:** Built-in looks (Classic Film, Vintage, B&W, Portrait, Sports), custom user presets, `.cube` LUT import/export, and LUT intensity slider.
- **Before / After:** Hold-to-compare (`\`) and draggable Split View comparison.

---

## 3. Complete Masking & Selective Adjustments (100% Photomator Parity + DuckSort Upgrades)

Full **layered selective adjustments** stack where each layer holds its own independent color/tone adjustments, opacity/density slider, visibility toggle, and composite mask:

### AI Automatic Masks
- **Select Subject** — BiRefNet / RMBG-2.0 CoreML (hair-strand & jersey-edge quality).
- **Select Sky** — Dedicated sky segmentation model (SkySeg / SegFormer CoreML) for clean horizon & tree-line masks.
- **Select Background** — Automatic inverse of Subject with edge refinement.
- **Click / Box Any Object (SAM 2)** — Click or drag a box on any player, ball, car, or sign for instant pixel-accurate segmentation.
- **DuckSort Exclusive — People-Aware Masks:**
  - **Select All People**
  - **Select Specific Person** (powered by `PeopleReview` face/person detections)
  - **Select Faces / Skin** (lift shadowed faces without brightening skies)

### Shape, Gradient, Range & Manual Masks
- **Linear Gradient Mask:** Draggable start/end horizon handles with feathering and rotation.
- **Radial Gradient Mask (incl. Inverted Vignette):** Draggable elliptical/circular spotlight or inverted vignette with adjustable feather, aspect ratio, rotation, and center.
- **Color Range Mask:** Eyedropper-sampled hue/saturation range with softness slider.
- **Luminance Range Mask:** Target highlights, midtones, or shadows smoothly.
- **Brush Mask (Add / Subtract / Erase):** Adjustable Size, Softness, Flow, Opacity, and Auto-Edge-Aware brush refinement.

### Composite Mask Operations & Batch Sync
- **Invert Mask** (1-click flip on any mask or composite layer — e.g. Inverted Vignette, Inverted Sky, Inverted Subject).
- **Add / Subtract / Intersect** multiple sub-masks in one layer (e.g., *AI Sky* minus *Brush* + *Linear Gradient*).
- **Mask Overlay Preview** (rubylith red / B&W matte / outline toggle) + guided-filter edge feathering to prevent halos.
- **Batch Mask Sync:** Copy/paste masked edits across a burst — DuckSort automatically recomputes AI Subject/Sky/People masks fresh for every photo.

---

## 4. Complete AI / ML & Retouching Suite (100% Photomator Parity)

Optional CoreML models are distributed on-demand via a dedicated `develop-models-v1` GitHub release (reusing `PeopleModelStore`'s SHA-256 verification + `libzstd` offline cache):

- **Auto Enhance (ML Enhance Style):**
  - 1-click button that analyzes light, dynamic range, contrast, and skin-tone-aware white balance (leveraging `PeopleReview` face boxes when present) and **populates the actual adjustment sliders** so everything stays editable.
  - Supports batch Auto Enhance across selected photos.
- **AI Denoise:** Tiled CoreML denoising (NAFNet / Restormer) removing high-ISO noise and JPEG artifacts while preserving detail, with Luminance/Color strength sliders.
- **Super Resolution:** Tiled CoreML 2×/4× upscaling (Real-ESRGAN / SwinIR) adding crisp detail to cropped or low-res photos.
- **Smart Deband:** Smooths 8-bit color banding in skies and gradients into 16-bit working space.
- **AI Repair (Object Removal):** Brush over blemishes, power lines, or distractions → local CoreML inpainting (LaMa / MI-GAN) removes them non-destructively.
- **Clone Tool:** Manual source-sampled pixel cloning with adjustable brush size, softness, and opacity (stored non-destructively in `.duckedit`).
- **Auto / ML Crop, Straighten & Perspective:**
  - Freeform & locked aspect ratios (1:1, 4:5, 3:2, 16:9, custom), rule-of-thirds/golden-ratio overlays, rotate/flip.
  - Auto Horizon Straighten + Vertical/Horizontal **Perspective Correction** (keystone fix).
  - ML Auto-Compose crop suggestion.

---

## 5. Unified Export & Workflow Routing

One **Export** action supports your complete workflow without bouncing between apps:
1. **Master Set Routing (Optional Move or Copy):** Move/copy the complete paired set (`RAW + original JPEG + .duckedit + .xmp + .photo`) into a chosen destination/archive folder.
2. **Full-Res Rendered Export:** Render edited files from `RAW/Source + .duckedit` through the full-resolution Metal pipeline to **JPEG, HEIF, PNG, or TIFF** (configurable quality, max dimensions, sRGB / Display P3 / HDR, full EXIF + XMP People keywords embedded).
3. **Direct Per-Person Delivery:** Route rendered JPEGs straight into your **By-Person** export rule folders, automatically copying multi-person photos into every tagged person's folder, with a live progress bar and atomic writes.

---

## 6. Implementation Phases

| Phase | Scope | Key Deliverables |
|---|---|---|
| **Phase 1** | Core Develop Engine & Sidecar | `.duckedit` sidecar + `PhotoSet` pairing, 16-bit linear Metal pipeline, Photomator-style Exposure (`-100%` to `+200%`), all global color/tone/crop/vignette/LUT sliders, Before/After, Copy/Paste Edits, live edited thumbnails |
| **Phase 2** | Unified Master Move + Rendered Export | Full-res Metal batch exporter (JPEG/HEIF/TIFF + EXIF/XMP stamping) integrated with `FileTransferService` & `RoutedTransferService` (Move Masters + Export Edited JPEGs / Per-Person delivery in one pass) |
| **Phase 3** | Auto Enhance & Retouching | 1-click Auto Enhance (populates sliders), Smart Deband, Crop/Perspective/Auto-Straighten, Clone Brush, HDR/EDR mode |
| **Phase 4** | Complete Masking Engine | Layered selective adjustments, Linear/Radial/Inverted Vignette, Color & Luminance Range, Refine Brush, Add/Subtract/Invert, People-Aware Masks (`PeopleReview`), BiRefNet Subject/Background, SkySeg Sky, SAM 2 Click/Box, Batch Mask Sync |
| **Phase 5** | Heavy CoreML AI Suite & Pro RAW | Tiled CoreML AI Denoise, Super Resolution, LaMa AI Repair/Object Removal (`develop-models-v1`), optional LibRaw + LittleCMS2 backend |
