# DuckSort — Primary Workflow & Product Priorities

This document describes how DuckSort is used in production so contributors and AI agents can make design, UX, and engineering decisions that directly serve the core workflow. Repository layout, commands and coding rules are in [AGENTS.md](../AGENTS.md).

## End-to-End Workflow (DuckSort + DuckDevelop)

1. **Cull & Flag in DuckSort**
   - Open the full shoot in DuckSort.
   - Scrub through every photo in the grid and large viewer, flagging keepers (and optionally rating them).

2. **Develop Flagged Photos in DuckDevelop**
   - Send the flagged keepers from DuckSort to DuckDevelop.
   - Develop them in DuckDevelop (generating `.duckdevelop` and `.duckdevelop-fx` sidecars).

3. **Tag People & Subjects in DuckSort**
   - Return to DuckSort (which refreshes live `.duckdevelop` edits).
   - Identify and tag every person/subject in the shoot (using the People workspace / local face recognition and selective tagging).

4. **Routed Export (Originals + Developed Sorted + Developed Flat)**
   - Run an export rule under the chosen destination folder to produce:
     - **Routed originals** (RAW/HEIF/JPEG + `.duckdevelop` / `.duckdevelop-fx` / `.xmp`).
     - **Developed sorted folders** (per-person developed JPEGs/HEICs where multi-person photos appear in each tagged person's folder for delivery).
     - **Developed flat folder** (optional single deduplicated copy of every developed photo with embedded XMP/IPTC keywords, ready for direct import into Apple Photos without duplicates).

5. **Deliver & Archive**
   - Send each person's sorted folder directly to them, and import the flat developed folder into Apple Photos.

## Photomator Support

DuckSort also preserves full pairing and safety for Photomator `.photo-edit` sidecars for photographers who edit in Photomator. They follow the same strict pairing and zero-data-loss rules as DuckDevelop sidecars.

## Non-Negotiable Priorities

When adding features, refactoring, or fixing bugs, protect these invariants above all else:

- **Strict Sidecar Pairing:** Source/RAW images, Photomator `.photo-edit` files, DuckDevelop `.duckdevelop` and `.duckdevelop-fx` files, and `.xmp` sidecars must always stay paired when moving or copying photo sets.
- **Zero Data Loss:** Never overwrite or corrupt Photomator or DuckDevelop edits, sidecars, or original files.
- **Large-Shoot Performance:** The app must stay responsive and fast on shoots with hundreds to thousands of photos.
- **Minimal Friction:** Keep the handoff from tagging people to exporting per-person folders as fast and few-click as possible.
