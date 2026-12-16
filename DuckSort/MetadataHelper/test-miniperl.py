"""Compare persistent miniperl stamping with the full local Perl on disposable copies."""
import argparse
import filecmp
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
TOOL = HERE / "node_modules/exiftool-vendored.pl/bin/exiftool"
FULL = HERE.parent / ".build/perl-5.42.0/runtime/bin/perl"
# Disable buildcustomize.pl and replace @INC so no system or working-directory
# modules can fill gaps in the staged runtime.
BOOT = 'BEGIN { @INC = (shift) } $0 = shift; do $0; die $@ if $@'
PACKET = """<x:xmpmeta xmlns:x="adobe:ns:meta/">
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
 xmlns:xmpDM="http://ns.adobe.com/xmp/1.0/DynamicMedia/"
 xmlns:dc="http://purl.org/dc/elements/1.1/" xmp:Rating="4" xmpDM:pick="1">
<dc:subject><rdf:Bag><rdf:li>DuckSort</rdf:li><rdf:li>Café</rdf:li></rdf:Bag></dc:subject>
<dc:description><rdf:Alt><rdf:li xml:lang="x-default">Stamp test</rdf:li></rdf:Alt></dc:description>
</rdf:Description></rdf:RDF></x:xmpmeta>"""
TAGS = ["-XMP:Rating", "-XMP:Pick", "-XMP:Subject", "-XMP:Description"]


def timeout(*_):
    raise TimeoutError("ExifTool did not respond within 30 seconds")


def maker_notes(path):
    result = subprocess.run(["exiftool", "-b", "-MakerNotes", path],
                            capture_output=True, timeout=30, check=True)
    warning = result.stderr.decode().strip()
    large_array = ("Warning: [Minor] Not decoding some large array(s). "
                   f"Ignore minor errors to decode - {path}")
    if warning and (path.suffix.lower() != ".dng" or warning != large_array):
        raise RuntimeError(warning)
    return result.stdout


def compare(runtime, photos, work):
    command = [runtime / "perl", "-f", "-e", BOOT, runtime / "lib", TOOL,
               "-config", "", "-stay_open", "True", "-@", "-"]
    env = {"PATH": "/nonexistent", "LANG": "C"}
    sidecar = work / "test.xmp"
    sidecar.write_text(PACKET, encoding="utf-8")
    with subprocess.Popen(command, cwd=work, env=env, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as child:
        try:
            for index, photo in enumerate(photos, 1):
                source = work / f"café {index}{photo.suffix}"
                shutil.copyfile(photo, source)
                result = work / f"result{index}{photo.suffix}"
                reference = work / f"reference{index}{photo.suffix}"
                args = ["-tagsFromFile", str(sidecar), *TAGS, str(source), "-o"]
                subprocess.run([FULL, TOOL, "-config", "", *args, reference],
                               cwd=work, env=env, check=True, timeout=30)
                signal.alarm(30)
                child.stdin.write("\n".join([*args, str(result), f"-execute{index}", ""]))
                child.stdin.flush()
                report = []
                for line in child.stdout:
                    if line.strip() == f"{{ready{index}}}":
                        break
                    report.append(line.strip())
                signal.alarm(0)
                if report != ["1 image files created"]:
                    raise RuntimeError(f"{photo.name}: {report}")
                if not filecmp.cmp(result, reference, shallow=False):
                    raise ValueError(f"Output differs for {photo.name}")
                values = subprocess.check_output(
                    ["exiftool", "-T", "-ImageDataHash", *TAGS, source, result],
                    text=True, timeout=30).splitlines()
                original = values[0].split("\t")[0]
                if original in ("", "-") or values[1].split("\t") != [
                    original, "4", "1", "DuckSort, Café", "Stamp test"
                ]:
                    raise ValueError(f"Unexpected hash or tags for {photo.name}: {values}")
                notes = [maker_notes(path) for path in (source, result)]
                if notes[0] != notes[1]:
                    raise ValueError(f"MakerNotes changed for {photo.name}")
                print(f"{photo.name}: identical output, image hash and four fields verified, "
                      f"{len(notes[0])} MakerNotes bytes preserved")
            child.stdin.write("-stay_open\nFalse\n")
            child.stdin.flush()
            if child.wait(timeout=10):
                raise RuntimeError("ExifTool shutdown failed")
        finally:
            signal.alarm(0)
            if child.poll() is None:
                child.kill()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", type=Path, help="runtime directory from build-miniperl.sh")
    parser.add_argument("photos", type=Path, nargs="+", help="source images to copy")
    args = parser.parse_args()
    signal.signal(signal.SIGALRM, timeout)
    with tempfile.TemporaryDirectory() as temp:
        compare(args.runtime.resolve(), args.photos, Path(temp))
