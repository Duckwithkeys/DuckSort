# Review guidelines

Read [AGENTS.md](AGENTS.md) for the rules and the commits behind them. Look hardest
for these, in this order.

1. **Lost or damaged files.** An original deleted before its whole family is copied, a
   sidecar left behind or overwritten, an edit that drops metadata DuckSort does not
   understand, or output that escapes the destination.
2. **Silent failure.** A failed write or partial move reported as success. The user must
   learn which photos were affected.
3. **Unsafe parsing.** RAW and XMP readers that trust a length, offset or link from the file.
4. **Stale data.** A write that misses one of the caches, a late result applied to a
   different photo, or a value read back from a cache that may have been emptied.
5. **Main-thread stalls.** File, SQLite or decoding work on the main actor, or work that
   grows with the size of the shoot on each keypress or scroll.
6. **Tests that touch real data or depend on timing.** Default stores, shared caches
   outside a serialized suite, fixed sleeps.

## Reporting

- For each finding, give the steps that trigger it and what the user would see.
- Check findings on older commits against the latest one before reporting them.
- Ask for a test when you can name the bug it would catch.
- Skip what CI already checks: the package build, the test suite, Xcode project
  membership and the changelog entry. CI does not build the Xcode project itself.
- Leave dated records in `DuckSort/docs/superpowers/` and `DuckSort/docs/security/` alone.
