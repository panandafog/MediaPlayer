#!/usr/bin/env python3
"""Build a disposable, deterministic MP3 library from the bundled synthetic sample."""

import argparse
import json
from pathlib import Path
import shutil


FIXTURES = Path(__file__).resolve().parents[1] / "MediaPlayerTests/Fixtures/TagEditor"


def synchsafe(size):
    return bytes((size >> shift) & 127 for shift in (21, 14, 7, 0))


def frame(name, data):
    return name + synchsafe(len(data)) + b"\0\0" + data


def generate(output, tracks, albums, duplicates, problems):
    originals = tracks - duplicates
    if not (1 <= albums <= originals and 0 <= duplicates <= originals and 0 <= problems <= originals - duplicates):
        raise ValueError("Provide at least one original per album and a separate healthy original for each duplicate.")
    source = (FIXTURES / "Music/Duplicates/exact.mp3").read_bytes()
    if not source.startswith(b"ID3\x04") or any(b > 127 for b in source[6:10]):
        raise ValueError("Expected the bundled ID3v2.4 sample")
    offset = 10 + sum(b << shift for b, shift in zip(source[6:10], (21, 14, 7, 0)))
    audio = source[offset:]
    picture = frame(b"APIC", b"\x03image/png\0\x03\0" + (FIXTURES / "Artwork/front.png").read_bytes())
    output.parent.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(output.parent).free < tracks * (len(source) + 8192):
        raise ValueError("Not enough space to generate the requested library")
    output.mkdir()  # Never merge into, replace or clean an existing directory.
    for index in range(originals):
        album = index * albums // originals
        start = (album * originals + albums - 1) // albums
        artist = f"Artist {album // 5:06}"
        title = f"Album {album:06}"
        folder = output / "Music" / artist / title
        if index == start:
            folder.mkdir(parents=True)
        fields = {b"TIT2": f"Track {index:08}", b"TPE1": artist, b"TPE2": artist, b"TALB": title}
        if index < originals - problems:
            fields[b"TRCK"] = f"{index - start + 1:05}"
        tags = b"".join(frame(key, b"\x03" + value.encode()) for key, value in fields.items())
        tags += picture + bytes(32)
        content = b"ID3\x04\0\0" + synchsafe(len(tags)) + tags + audio
        (folder / f"{index:08}.mp3").write_bytes(content)
        if index < duplicates:
            (folder / f"{index:08}-copy.mp3").write_bytes(content)
    summary = dict(tracks=tracks, albums=albums, duplicatePairs=duplicates, missingTrackNumbers=problems)
    (output / "scale.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(output / "Music", summary, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="New directory")
    parser.add_argument("--tracks", type=int, default=1000, help="Total files including copies")
    parser.add_argument("--albums", type=int)
    parser.add_argument("--duplicates", type=int, help="Number of exact duplicate pairs")
    parser.add_argument("--problems", type=int, help="Files without track numbers")
    args = parser.parse_args()
    try:
        generate(args.output, args.tracks, args.albums if args.albums is not None else max(1, args.tracks // 20),
                 args.duplicates if args.duplicates is not None else args.tracks // 20,
                 args.problems if args.problems is not None else args.tracks // 100)
    except (OSError, ValueError) as error:
        parser.error(str(error))
