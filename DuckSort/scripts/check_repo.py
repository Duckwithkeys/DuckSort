#!/usr/bin/env python3
"""Check bookkeeping that the compiler cannot see.

Run before pushing and before a release. CI runs it too. It fails when the Xcode
project and the Swift files on disk disagree (`swift test` ignores the project, so
nothing else notices), or when the version in Info.plist has no CHANGELOG.md entry.
"""
import argparse
import json
from pathlib import Path, PurePosixPath
import plistlib
import subprocess
import sys


TARGETS = {"DuckSort": "DuckSort", "DuckSortTests": "Tests/DuckSortTests"}


def compiled_files(project: Path) -> dict[str, set[str]]:
    """Map each target to the Swift files it compiles, as paths from the package folder."""
    output = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(project)],
                            check=True, capture_output=True).stdout
    data = json.loads(output)
    objects = data["objects"]
    paths = {}

    def walk(identifier: str, parent: PurePosixPath) -> None:
        item = objects[identifier]
        path = parent / item.get("path", "")
        paths[identifier] = str(path)
        for child in item.get("children", []):
            walk(child, path)

    root = objects[data["rootObject"]]
    walk(root["mainGroup"], PurePosixPath())
    compiled = {}
    for target in (objects[identifier] for identifier in root["targets"]):
        phases = (objects[identifier] for identifier in target["buildPhases"])
        files = (objects[identifier].get("fileRef") for phase in phases
                 if phase["isa"] == "PBXSourcesBuildPhase" for identifier in phase["files"])
        compiled[target["name"]] = {paths[file] for file in files if paths.get(file, "").endswith(".swift")}
    return compiled


def problems(root: Path) -> list[str]:
    package = root / "DuckSort"
    found = []

    compiled = compiled_files(package / "DuckSort.xcodeproj/project.pbxproj")
    fix = "In DuckSort/, run `xcodegen generate` (after `MetadataHelper/prepare-stamping.sh` on a new checkout)."
    for target, folder in TARGETS.items():
        listed = compiled.get(target, set())
        on_disk = {str(path.relative_to(package)) for path in (package / folder).rglob("*.swift")}
        found += [f"{path} is missing from the {target} target. {fix}" for path in sorted(on_disk - listed)]
        found += [f"{path} is in the {target} target but not on disk. {fix}" for path in sorted(listed - on_disk)]

    with (package / "DuckSort/Info.plist").open("rb") as file:
        version = plistlib.load(file)["CFBundleShortVersionString"]
    if f"## [v{version}]" not in (root / "CHANGELOG.md").read_text():
        found.append(f"CHANGELOG.md has no entry for v{version}, the version in Info.plist.")
    return found


if __name__ == "__main__":
    argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter).parse_args()
    found = problems(Path(__file__).resolve().parents[2])
    for problem in found:
        print(problem, file=sys.stderr)
    if found:
        sys.exit(1)
    print("Xcode project and changelog are up to date.")
