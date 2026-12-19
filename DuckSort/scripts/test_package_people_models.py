"""Exercise the People release packager with small real archives."""
import hashlib
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest

from package_people_models import package


class ReleaseTest(unittest.TestCase):
    def test_deterministic_and_rejects_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            model = root / "YuNet1280.mlmodelc"
            model.mkdir()
            (model / "weights").mkdir()
            weights = model / "weights" / "weight.bin"
            weights.write_bytes(b"123")
            (model / "metadata.json").write_bytes(b"{}")
            a = package(model, root / "first")
            weights.touch()
            (model / ".DS_Store").write_bytes(b"ignore")
            b = package(model, root / "second")
            self.assertEqual(a, b)
            archive = root / "first" / "YuNet1280.tar.zst"
            self.assertEqual(hashlib.sha256(archive.read_bytes()).hexdigest(), a["archiveSHA256"])
            with subprocess.Popen(["zstd", "-qdc", archive], stdout=subprocess.PIPE) as process:
                with tarfile.open(fileobj=process.stdout, mode="r|") as tar:
                    self.assertEqual(tar.getnames(), ["YuNet1280.mlmodelc/metadata.json",
                        "YuNet1280.mlmodelc/weights/weight.bin", "LICENSE.txt", "NOTICE.txt"])
                self.assertEqual(process.wait(), 0)
            weights.write_bytes(b"124")
            self.assertNotEqual(a["id"], package(model, root / "third")["id"])
            (model / "link").symlink_to(weights)
            with self.assertRaises(ValueError):
                package(model, root / "bad")


if __name__ == "__main__":
    unittest.main()
