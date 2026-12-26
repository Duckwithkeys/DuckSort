# Agent guidance for DuckSort

**Why:** Agents working for both contributors repeat mistakes the history already
shows: releases on red CI, tests that read app state, stale caches, main-thread
stalls, and Swift files missing from the Xcode project.

**Goal:** One set of instructions that Claude Code and Antigravity both load.

**Not included:** kata, roborev config, a justfile, commit hooks. Nothing in the
history calls for them.

## Approaches

1. **Shared files with links (chosen).** `AGENTS.md` and `.agents/skills/` are the
   real files. `CLAUDE.md` and `.claude/skills/*` link to them. One copy to maintain.
2. Separate files per tool. They would drift apart.
3. Guidance on the fork only. It would miss the agents that make the releases.

Checked with `agy` 1.6.4 on 2026-12-26: it loads a root `AGENTS.md` and skills in
`.agents/skills/`, including when opened in a subfolder of the repository. Its docs
say each rule file is cut off at 24,000 bytes, and that rules in folders below the
open one are not loaded, so all rules live in the root file.

## Contents

- `AGENTS.md`: repo map, commands, rules with the commits behind them.
- `REVIEW.md`: what reviewers should look for, in order.
- `commit-messages` skill: `subsystem: imperative summary`.
- `release` skill: version, changelog, green CI on the exact commit, then publish.
- `DuckSort/scripts/check_repo.py`, also run by CI: fails when the Xcode project and
  the Swift files on disk disagree, or the app version has no changelog entry.
- Copilot instructions stay as the workflow description, with DuckDevelop added.
