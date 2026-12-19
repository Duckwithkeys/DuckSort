# DuckSort — Primary Workflow & Product Priorities

This document describes how DuckSort is used in production so contributors and AI agents can make design, UX, and engineering decisions that directly serve the core workflow.

## End-to-End Workflow (Photomator + DuckSort)

1. **Edit & Flag in Photomator (outside DuckSort)**
   - Import the shoot into Photomator.
   - Edit selected photos (generating Photomator `.photo` sidecar edits) and flag keepers.

2. **Isolate Flagged Edits in DuckSort**
   - Open the edited Photomator library folder in DuckSort.
   - Filter for photos that have **both a Photomator edit (`.photo`) and a pick flag**.
   - Move those complete photo sets into a separate working folder.

3. **Export JPEGs in Photomator**
   - Return to Photomator and batch-export the isolated folder to JPEGs.

4. **Tag People on Exported JPEGs in DuckSort**
   - Open the exported JPEG folder in DuckSort.
   - Identify and tag every person in the shoot (using the People workspace / local face recognition and selective tagging).

5. **Export Per-Person Delivery Folders**
   - Run an export rule grouped by person to generate one folder per individual.
   - **Multi-person photos must be copied into each tagged person's folder** so everyone receives every photo they appear in.

6. **Deliver**
   - Send each person's folder directly to them.

## Non-Negotiable Priorities

When adding features, refactoring, or fixing bugs, protect these invariants above all else:

- **Strict Sidecar Pairing:** Source/RAW images, Photomator `.photo` edits, and `.xmp` sidecars must always stay paired when moving or copying photo sets.
- **Zero Data Loss:** Never overwrite or corrupt Photomator edits, sidecars, or original files.
- **Large-Shoot Performance:** The app must stay responsive and fast on shoots with hundreds to thousands of photos.
- **Minimal Friction:** Keep the handoff from tagging people to exporting per-person folders as fast and few-click as possible.
