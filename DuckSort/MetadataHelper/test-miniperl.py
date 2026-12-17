"""Compare persistent miniperl stamping with the full local Perl on disposable copies."""
import argparse
import filecmp
import io
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import xml.etree.ElementTree as ET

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


# Only accept known diagnostics when also present on the original.
KNOWN_WARNINGS = {
    "[Minor] Not decoding some large array(s). Ignore minor errors to decode",
    "[minor] Bad format (1792) for MakerNotes entry 0",
    "[minor] Unrecognized MakerNotes",
    "IPTCDigest is not current. XMP may be out of sync",
}


def read_block(path, tag):
    result = subprocess.run(["exiftool", "-b", tag, path],
                            capture_output=True, timeout=30, check=True)
    warning = result.stderr.decode().strip()
    if warning and warning not in {f"Warning: {msg} - {path}" for msg in KNOWN_WARNINGS}:
        raise RuntimeError(warning)
    return result.stdout, warning.removesuffix(f" - {path}")


def request(child, args, number):
    signal.alarm(30)
    try:
        child.stdin.write("\n".join([*args, "-echo3", "status=${status}", f"-execute{number}", ""]))
        child.stdin.flush()
        report = []
        for line in child.stdout:
            if line.strip() == f"{{ready{number}}}":
                return report
            report.append(line.strip())
        raise RuntimeError(f"ExifTool exited before response {number}: {report}")
    finally:
        signal.alarm(0)


def microsoft_uri(path):
    packet, _ = read_block(path, "-XMP")
    namespaces = ET.iterparse(io.BytesIO(packet), events=["start-ns"])
    return {uri for _, (prefix, uri) in namespaces if prefix == "MicrosoftPhoto"}


def check_write(child, source, target, fields, number, reject=False):
    reference = target.with_name("reference-" + target.name)
    args = [*fields, str(source), "-o"]
    full = subprocess.run([FULL, TOOL, "-config", "", *args, reference],
                          cwd=source.parent, env=ENV, timeout=30, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    full_report = [line.strip() for line in full.stdout.splitlines()]
    mini_report = request(child, [*args, str(target)], number)
    if [*full_report, f"status={full.returncode}"] != mini_report:
        raise ValueError(f"Reports differ: {full_report} vs {mini_report}")
    if reject:
        expected = [f"Error: Not a valid CR2 (looks more like a JPEG) - {source}",
                    "0 image files updated", "1 files weren't updated due to errors"]
        if full.returncode != 1 or full_report != expected or target.exists() or reference.exists():
            raise ValueError(f"Expected CR2 rejection without output: {full_report}")
        return
    repair = f"Warning: [minor] Fixed incorrect URI for xmlns:MicrosoftPhoto - {source}"
    if full_report == [repair, "1 image files created"]:
        uri = "http://ns.microsoft.com/photo/1.0"
        if microsoft_uri(source) != {uri + "/"} or microsoft_uri(target) != {uri}:
            raise ValueError("Unexpected MicrosoftPhoto namespace change")
        print("MicrosoftPhoto namespace rewritten, ", end="", flush=True)
    elif full_report != ["1 image files created"]:
        raise RuntimeError(f"Unexpected write response: {full_report}")
    if full.returncode:
        raise RuntimeError(f"ExifTool exited with status {full.returncode}")
    if not filecmp.cmp(target, reference, shallow=False):
        raise ValueError("Output differs from full Perl")


def verify(source, stamped, cleared):
    rows = subprocess.check_output(
        ["exiftool", "-T", "-ImageDataHash", *TAGS, source, stamped, cleared],
        text=True, timeout=30).splitlines()
    original = rows[0].split("\t")[0]
    if original in ("", "-") or [row.split("\t") for row in rows[1:]] != [
        [original, "4", "1", "DuckSort, Café", "Stamp test"],
        [original, "-", "-", "-", "-"],
    ]:
        raise ValueError(f"Unexpected image hash or XMP fields: {rows}")
    notes, warning = read_block(source, "-MakerNotes")
    for path in (stamped, cleared):
        after, diagnostic = read_block(path, "-MakerNotes")
        if notes != after:
            raise ValueError(f"MakerNotes changed in {path.name}")
        if warning != diagnostic:
            raise ValueError(f"Diagnostic changed from {warning!r} to {diagnostic!r}")
    return len(notes), warning


ENV = {"PATH": "/nonexistent", "LANG": "C"}


def compare(runtime, photos, work):
    command = [runtime / "perl", "-f", "-e", BOOT, runtime / "lib", TOOL,
               "-config", "", "-stay_open", "True", "-@", "-"]
    sidecar = work / "test.xmp"
    sidecar.write_text(PACKET, encoding="utf-8")
    stamp = ["-tagsFromFile", str(sidecar), *TAGS]
    clear = [tag + "=" for tag in TAGS]
    expected_exit = 0
    with subprocess.Popen(command, cwd=work, env=ENV, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as child:
        try:
            for index, photo in enumerate(photos, 1):
                print(f"{photo.name}: ", end="", flush=True)
                with tempfile.TemporaryDirectory(dir=work) as folder:
                    source = Path(folder) / f"café {index}{photo.suffix}"
                    shutil.copyfile(photo, source)
                    # Test rejection with the original extension before retrying
                    # the same bytes under their actual format in the scratch area.
                    if photo.suffix.lower() == ".cr2" and subprocess.check_output(
                        ["exiftool", "-s3", "-FileType", source], timeout=30
                    ).strip() == b"JPEG":
                        check_write(child, source, source.with_name("invalid.CR2"),
                                    stamp, index * 3, reject=True)
                        # ExifTool retains the last nonzero command status until exit.
                        expected_exit = 1
                        print("both rejected invalid CR2, JPEG retry: ", end="", flush=True)
                        source = source.rename(source.with_suffix(".jpg"))
                    stamped = source.with_name("stamped" + source.suffix)
                    cleared = source.with_name("cleared" + source.suffix)
                    check_write(child, source, stamped, stamp, index * 3 + 1)
                    check_write(child, stamped, cleared, clear, index * 3 + 2)
                    size, warning = verify(source, stamped, cleared)
                    print(f"stamp and clear verified, {size} MakerNotes bytes"
                          + (f", unchanged {warning}" if warning else ""))
            child.stdin.write("-stay_open\nFalse\n")
            child.stdin.flush()
            remaining, _ = child.communicate(timeout=10)
            if child.returncode != expected_exit or remaining:
                raise RuntimeError(f"Unexpected ExifTool exit {child.returncode}: {remaining!r}")
        finally:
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
