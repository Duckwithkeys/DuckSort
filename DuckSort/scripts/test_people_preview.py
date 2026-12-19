"""Test that the demo library contains independent files with photo keywords."""
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from xml.etree import ElementTree

from prepare_people_preview import prepare


class PreviewTests(unittest.TestCase):
    def test_copies_keep_photo_labels_separate_from_face_assignments(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            photo = root.resolve() / "Portrait.jpg"
            subprocess.run(["sips", "-s", "format", "jpeg", ".build/astronaut.png",
                            "--out", str(photo)], check=True, stdout=subprocess.PIPE)
            manifest = root / "sample.tsv"
            manifest.write_text(f"20260101\tSam & Jo|Team\t{photo}\n"
                                f"20260101\tSkipped\t{photo}\n"
                                f"20260101\t\t{photo}\n"
                                f"20260102\tTeam\t{photo}\n")
            destination = root / "preview"
            with self.assertRaises(ValueError):
                prepare(manifest, destination, 0)
            self.assertEqual(prepare(manifest, destination, 2), (3, 1))
            copy = destination / "Photos/20260101-001.jpg"
            self.assertFalse((destination / "Photos/20260101-002.xmp").exists())
            self.assertFalse(copy.samefile(photo))
            self.assertEqual(copy.read_bytes(), photo.read_bytes())
            tags = json.loads((destination / "tags.json").read_text())
            self.assertEqual([tag["name"] for tag in tags["tags"]], ["Sam & Jo"])
            self.assertEqual(tags["assignments"], [])
            entries = ElementTree.parse(copy.with_suffix(".xmp")).findall(".//{*}li")
            self.assertEqual({entry.text for entry in entries}, {"Sam & Jo", "Team"})
            with self.assertRaises(FileExistsError):
                prepare(manifest, destination, 3)


if __name__ == "__main__":
    unittest.main()
