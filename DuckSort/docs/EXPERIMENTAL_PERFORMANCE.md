# Experimental Performance Track

This branch tracks three high-impact rendering and caching experiments aimed at pushing DuckSort's cold-start and scrolling throughput further without leaving Swift.

## Planned Experiments

1. **Single-file thumbnail pack cache (SQLite / mmap blob store)**
   - Replace thousands of loose `.jpg` files in `~/Library/Caches/com.ducksort/thumbnails/` with a single indexed pack store (e.g. SQLite WAL blob store or mmap'd packfile).
   - Goal: drastically reduce APFS `open`/`stat`/`close` syscall overhead on cold starts and large libraries.

2. **Cache `ThumbnailSource` on `PhotoSet`**
   - Compute and cache `ThumbnailSource` metadata once during folder scanning (invalidating on file watcher / reload).
   - Goal: eliminate repeated `stat()` syscalls while scrolling the Grid, Filmstrip, and Large View.

3. **Bypass `Image(nsImage:)` in hot grid / viewer paths**
   - Render `CGImage` directly via `Image(decorative: cgImage, scale:)` or `IOSurface`/Metal layers (`IOSurfaceMetalRenderer.swift`).
   - Goal: cut AppKit wrapper overhead and reduce SwiftUI view-diffing cost during high-FPS scrolling and rapid frame flipping.
