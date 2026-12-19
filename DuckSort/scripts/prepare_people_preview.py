"""Make a private, disposable DuckSort library from the local People benchmark TSV."""
import argparse
from collections import defaultdict
import json
from pathlib import Path
import shutil
from uuid import uuid4
from xml.sax.saxutils import escape


def prepare(manifest, destination, per_session):
    if per_session < 1:
        raise ValueError("Choose at least one photo per session")
    sessions = defaultdict(list)
    for index, line in enumerate(manifest.read_text().splitlines(), 1):
        fields = line.split("\t")
        if len(fields) != 3 or not fields[0].isdigit():
            raise ValueError(f"Invalid manifest row {index}")
        day, labels, path = fields
        source = Path(path)
        if not source.is_absolute() or source.suffix.lower() not in (".jpg", ".jpeg"):
            raise ValueError(f"Expected an absolute JPEG path on row {index}")
        sessions[day].append((source, list(filter(None, labels.split("|")))))
    if not sessions:
        raise ValueError("No photos in manifest")
    destination.mkdir(mode=0o700)
    folder = destination / "Photos"
    folder.mkdir(mode=0o700)
    people = set()
    for day, photos in sorted(sessions.items()):
        count = min(per_session, len(photos))
        for i in range(count):
            # Include both ends of a session, where team portraits are common.
            source, keywords = photos[round(i * (len(photos) - 1) / max(1, count - 1))]
            copy = folder / f"{day}-{i + 1:03}.jpg"
            shutil.copyfile(source, copy)
            if not keywords:
                continue
            people.update(name for name in keywords if name.casefold() != "team")
            items = "".join(f"<rdf:li>{escape(name)}</rdf:li>" for name in keywords)
            copy.with_suffix(".xmp").write_text(
                '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF '
                'xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
                '<rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">'
                f'<dc:subject><rdf:Bag>{items}</rdf:Bag></dc:subject>'
                '</rdf:Description></rdf:RDF></x:xmpmeta>')
    category = str(uuid4())
    tags = [{"id": str(uuid4()), "categoryID": category, "name": name, "colorHex": "#398578"}
            for name in sorted(people)]
    (destination / "tags.json").write_text(json.dumps({
        "categories": [{"id": str(uuid4()), "name": "General"}, {"id": category, "name": "People"}],
        "tags": tags, "assignments": []}))
    return len(list(folder.glob("*.jpg"))), len(tags)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, help="TSV with session date, keywords and local JPEG path")
    parser.add_argument("destination", type=Path, help="New private directory outside version control")
    parser.add_argument("--per-session", type=int, default=20, help="Maximum previews per game (default 20)")
    args = parser.parse_args()
    try:
        photos, names = prepare(args.manifest, args.destination, args.per_session)
        print(f"Copied {photos} photos with {names} distinct person keywords")
    except (OSError, ValueError) as error:
        parser.error(str(error))
