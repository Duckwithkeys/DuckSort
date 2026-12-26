---
name: commit-messages
description: Use when writing, amending or reviewing a git commit message or pull request title in the DuckSort repository.
---

# Commit messages

Write the subject as `subsystem: imperative summary`:

```
viewer: keep decoded pixels when the image cache is evicted
```

- Name the part of the app that changed. Use a prefix such as `people`, `metadata`,
  `export`, `transfers`, `keyboard`, `sidebar`, `viewer`, `cache`, `thumbnails`, `build`,
  `ci`, `docs`, `tests` or `release`. Check `git log --oneline -- <files>` for others.
- Do not use Conventional Commits (`feat:`, `fix(viewer):`, `chore:`). Older history does.
- Say what the change does. "Code review fixes" tells a later reader nothing.
- Aim for 72 characters, with no period at the end.
- Make one change per commit. If the subject needs a list, split the commit. Keep
  features and fixes out of the release commit.

Add a body when the reason is not obvious. Say what was wrong, what the user saw, and why
this is the right fix. Include measurements for performance changes. Wrap at 72 columns.

If an agent helped, end with `Assisted-by: <tool>`, such as `Assisted-by: antigravity` or
`Assisted-by: claude-code`.
