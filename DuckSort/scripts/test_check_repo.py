"""Test that the repository check names each bookkeeping problem it finds."""
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest

from check_repo import problems


class CheckRepoTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.package = self.root / "DuckSort"
        for folder in ("DuckSort/Views", "Tests/DuckSortTests", "DuckSort.xcodeproj"):
            (self.package / folder).mkdir(parents=True)
        (self.package / "DuckSort/Views/Grid.swift").touch()
        (self.package / "Tests/DuckSortTests/GridTests.swift").touch()
        self.project(["Views/Grid.swift"], ["GridTests.swift"])
        self.version("2.2.6")
        (self.root / "CHANGELOG.md").write_text("# Changelog\n\n## [v2.2.6] — 2026-12-26\n")

    def project(self, app, tests):
        """Write a project whose groups mirror the folders, as XcodeGen does."""
        objects = {"root": {"isa": "PBXProject", "mainGroup": "main", "targets": []},
                   "main": {"isa": "PBXGroup", "children": []}}
        for target, folder, files in (("DuckSort", "DuckSort", app),
                                      ("DuckSortTests", "Tests/DuckSortTests", tests)):
            group = {"isa": "PBXGroup", "path": folder, "children": []}
            phase = {"isa": "PBXSourcesBuildPhase", "files": []}
            for name in files:
                ref = f"{target}/{name}"
                objects[ref] = {"isa": "PBXFileReference", "path": name}
                objects[f"build {ref}"] = {"isa": "PBXBuildFile", "fileRef": ref}
                group["children"].append(ref)
                phase["files"].append(f"build {ref}")
            objects[f"{target} group"], objects[f"{target} sources"] = group, phase
            objects[target] = {"isa": "PBXNativeTarget", "name": target, "buildPhases": [f"{target} sources"]}
            objects["main"]["children"].append(f"{target} group")
            objects["root"]["targets"].append(target)
        with (self.package / "DuckSort.xcodeproj/project.pbxproj").open("wb") as file:
            plistlib.dump({"rootObject": "root", "objects": objects}, file)

    def version(self, value):
        with (self.package / "DuckSort/Info.plist").open("wb") as file:
            plistlib.dump({"CFBundleShortVersionString": value}, file)

    def test_consistent_repository_has_no_problems(self):
        self.assertEqual(problems(self.root), [])

    def test_names_swift_file_missing_from_project(self):
        self.project(["Views/Grid.swift"], [])
        self.assertEqual([text.split(". ")[0] for text in problems(self.root)],
                         ["Tests/DuckSortTests/GridTests.swift is missing from the DuckSortTests target"])

    def test_names_both_paths_when_a_file_moved(self):
        self.project(["Grid.swift"], ["GridTests.swift"])
        self.assertEqual([text.split(". ")[0] for text in problems(self.root)],
                         ["DuckSort/Views/Grid.swift is missing from the DuckSort target",
                          "DuckSort/Grid.swift is in the DuckSort target but not on disk"])

    def test_same_name_in_two_folders_is_checked_separately(self):
        (self.package / "DuckSort/Models").mkdir()
        (self.package / "DuckSort/Models/Grid.swift").touch()
        found = problems(self.root)
        self.assertEqual(len(found), 1)
        self.assertIn("DuckSort/Models/Grid.swift is missing", found[0])

    def test_version_needs_its_own_changelog_heading(self):
        for value in ("2.2.7", "2.2"):
            with self.subTest(value):
                self.version(value)
                found = problems(self.root)
                self.assertEqual(len(found), 1)
                self.assertIn(f"no entry for v{value}", found[0])


if __name__ == "__main__":
    unittest.main()
