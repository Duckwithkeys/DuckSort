"""Package the compiled People models for a DuckSort GitHub release.

Run after compilation. Compare the generated catalog with the bundled one
before publishing. Requires zstd on the release machine only.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile

NOTICES = {
    "YuNet1280": "YuNet, OpenCV Zoo, face_detection_yunet_2023mar.onnx\n"
                 "https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet\n"
                 "DuckSort converted the ONNX graph to FP32 Core ML at 1280 by 1280 and compiled it.\n",
    "AuraFace": "AuraFace v1, fal, glintr100.onnx\nhttps://huggingface.co/fal/AuraFace-v1\n"
                "DuckSort converted the ONNX graph to FP32 Core ML with input normalization "
                "(pixels - 127.5) / 127.5 and an embedding output, then compiled it.\n",
}


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256")


def package(model, output):
    name = model.stem
    if model.is_symlink() or not model.is_dir() or name not in NOTICES:
        raise ValueError(f"Expected a compiled model directory at {model}")
    output.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    archive = output / f"{name}.tar.zst"
    with tempfile.TemporaryDirectory(dir=output) as tmp:
        source = Path(tmp) / "model.tar"
        with tarfile.open(source, "w", format=tarfile.USTAR_FORMAT) as tar:
            paths = sorted(model.rglob("*"), key=lambda p: p.relative_to(model).as_posix())
            for path in paths:
                if path.is_symlink() or not (path.is_dir() or path.is_file()):
                    raise ValueError(f"Unexpected model entry {path}")
                if path.is_dir() or path.name == ".DS_Store":
                    continue
                relative = path.relative_to(model).as_posix()
                digest.update(relative.encode() + b"\0" + sha256(path).digest())
                item = tarfile.TarInfo(f"{model.name}/{relative}")
                item.size = path.stat().st_size
                with path.open("rb") as data:
                    tar.addfile(item, data)
            license_file = Path(__file__).with_name("model-licenses") / f"{name}.txt"
            for filename, content in [("LICENSE.txt", license_file.read_bytes()),
                                      ("NOTICE.txt", NOTICES[name].encode())]:
                item = tarfile.TarInfo(filename)
                item.size = len(content)
                tar.addfile(item, io.BytesIO(content))
        compressed = Path(tmp) / archive.name
        subprocess.run(["zstd", "-q", "--single-thread", "-3", source, "-o", compressed], check=True)
        compressed.replace(archive)
        return dict(name=name, id=digest.hexdigest(), archiveSHA256=sha256(archive).hexdigest(),
                    bytes=archive.stat().st_size, tarBytes=source.stat().st_size)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("models", type=Path, help="folder containing compiled .mlmodelc directories")
    parser.add_argument("output", type=Path, help="release staging folder (replaces archives and catalog)")
    args = parser.parse_args()
    try:
        items = [package(args.models / f"{name}.mlmodelc", args.output) for name in NOTICES]
        catalog = args.output / "PeopleModels.json"
        catalog.write_text(json.dumps(items, indent=2) + "\n")
        print(f"Prepared {len(items)} archives and {catalog}")
    except (OSError, ValueError, subprocess.CalledProcessError, tarfile.TarError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
