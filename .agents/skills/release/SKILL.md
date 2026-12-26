---
name: release
description: Use when preparing, versioning, packaging, tagging or publishing a DuckSort release, or when a published release turns out to be broken.
---

# Release DuckSort

The app's updater offers GitHub's latest release to every user as soon as it is published.
Every release from v2.1.7 to v2.2.6 went out with failing CI. Publish only a commit whose
own CI run passed.

## 1. Prepare

1. Merge the features and fixes first. The release commit holds only the version and changelog.
2. In `DuckSort/DuckSort/Info.plist`, set `CFBundleShortVersionString` and add one to
   `CFBundleVersion`. Never reuse a version or lower the build number.
3. Add a `## [vX.Y.Z] — YYYY-MM-DD` entry to `CHANGELOG.md`, written for photographers. Entries run
   oldest to newest, so it goes last, just above "How to Upgrade".
4. From `DuckSort/`, run `swift test` and `python3 -B scripts/check_repo.py`.
5. Commit as `release: prepare vX.Y.Z` and get it onto `main`.

## 2. Wait for CI on that commit

From an up-to-date `main` with no local changes:

```sh
sha=$(git rev-parse HEAD)
gh run list -R Duckwithkeys/DuckSort --workflow swift.yml --commit "$sha"
gh run watch <run-id> -R Duckwithkeys/DuckSort --exit-status
```

If it fails, stop. Read `gh run view <run-id> -R Duckwithkeys/DuckSort --log-failed`, fix the
cause in its own commit, and start this step again with the new commit. Do not rerun a
failing test until it passes.

## 3. Package

Still on that commit, from `DuckSort/`:

```sh
./package_app.sh
./create_dmg.sh
mv DuckSort.dmg DuckSort-vX.Y.Z.dmg
```

Open the packaged app and check the version and the main changes.

## 4. Publish

Ask the person you are working for before publishing. Then:

```sh
gh release create vX.Y.Z DuckSort-vX.Y.Z.dmg -R Duckwithkeys/DuckSort \
  --target "$sha" --title "DuckSort vX.Y.Z" --notes-file <notes.md>
gh api repos/Duckwithkeys/DuckSort/releases/latest --jq '.tag_name, .assets[].name'
```

The updater installs the first `.dmg` on the release, so attach exactly one. Face model
releases must use `--latest=false`. Follow `DuckSort/scripts/people-models/README.md` for those.

## If a release is broken

Fix it and publish a higher version. Do not move a tag or replace a published DMG.
