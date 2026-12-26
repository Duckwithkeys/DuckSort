# Agent Guidance Implementation Plan

**Goal:** Give Claude Code and Antigravity one shared set of instructions.

**Spec:** `docs/superpowers/specs/2026-12-26-agent-guidance-design.md`

## Global Constraints

- `AGENTS.md` stays under 24,000 bytes. Python is standard library only.
- Every rule names a real file, command or commit.

## Review Focus

- A Swift file on disk but not in the project, and the reverse: both fail by name.
- A version whose changelog heading is only a prefix match (`2.2` against `v2.2.6`): fails.
- Links resolve in a fresh clone, and `.claude/settings*.json` stays ignored.

### Task 1: Repository check

- [ ] Write `DuckSort/scripts/test_check_repo.py` against `problems(root: Path) -> list[str]`
- [ ] Implement `DuckSort/scripts/check_repo.py`; exit 1 and list problems, else exit 0
- [ ] Run it against the old project file and see the two missing tests reported
- [ ] Commit the regenerated project, the script and the CI step

### Task 2: Instructions and skills

- [ ] Write `AGENTS.md`, `REVIEW.md`, both skills, links and `.gitignore` change
- [ ] Update the Copilot instructions
- [ ] In a fresh clone, confirm `agy` and `claude` each see the rules and both skills
- [ ] Commit, then have a fresh reviewer check the whole branch
