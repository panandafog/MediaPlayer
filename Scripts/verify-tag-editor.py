#!/usr/bin/env python3
"""Verify the actual files saved by Trackfold, exported from an XCTest result."""

import argparse
import base64
import io
import json
from pathlib import Path
import unicodedata

from mutagen.aiff import AIFF
from mutagen.asf import ASF
from mutagen.flac import FLAC
from mutagen.id3 import ID3
from mutagen.mp3 import MP3
from mutagen.mp4 import MP4
from mutagen.oggopus import OggOpus
from mutagen.oggvorbis import OggVorbis
from mutagen.trueaudio import TrueAudio
from mutagen.wave import WAVE
from mutagen.wavpack import WavPack


ROOT = Path(__file__).resolve().parents[1] / "MediaPlayerTests/Fixtures/TagEditor"
READERS = {"mp3": MP3, "flac": FLAC, "aac": MP4, "alac": MP4, "wav": WAVE, "aiff": AIFF,
           "wma": ASF, "tta": TrueAudio, "wavpack": WavPack, "opus": OggOpus, "vorbis": OggVorbis}
FRAMES = {"TIT2": "TITLE", "TPE1": "ARTIST", "TPE2": "ALBUMARTIST", "TALB": "ALBUM",
          "TRCK": "TRACKNUMBER", "TPOS": "DISCNUMBER", "TCOM": "COMPOSER",
          "TCON": "GENRE", "TDRC": "DATE", "COMM": "COMMENT"}
ATOMS = {"©nam": "TITLE", "©ART": "ARTIST", "aART": "ALBUMARTIST", "©alb": "ALBUM",
         "©gen": "GENRE", "©wrt": "COMPOSER", "©day": "DATE", "©cmt": "COMMENT"}
ASF_KEYS = {"Title": "TITLE", "Author": "ARTIST", "WM/AlbumTitle": "ALBUM",
            "WM/TrackNumber": "TRACKNUMBER", "Description": "COMMENT"}
FIELDS = {"TITLE": ["Ночная запись 🌙"], "ARTIST": ["Künstler"], "ALBUM": ["試験"],
          "ALBUMARTIST": ["Various Artists"], "COMPOSER": ["Zoë"], "GENRE": ["Jazz"],
          "DATE": ["2025"], "TRACKNUMBER": ["12/20"], "DISCNUMBER": ["2/3"],
          "COMMENT": ["Строка 1\n第二行\n" * 300]}


def read(raw, fmt):
    audio = READERS[fmt](io.BytesIO(raw))
    tags, images = {}, []
    if isinstance(audio, (MP3, AIFF, WAVE, TrueAudio)):
        # Mutagen normally merges the legacy ID3v1 footer into v2. Read the
        # actual v2 frames alone so a v1 fallback cannot mask a missing field.
        frames = ID3(io.BytesIO(raw), load_v1=False) if isinstance(audio, MP3) and raw.startswith(b"ID3") else audio.tags
        for frame in (frames or {}).values():
            if frame.FrameID == "APIC":
                images.append((int(frame.type), frame.data))
            else:
                key = frame.desc if frame.FrameID == "TXXX" else FRAMES[frame.FrameID]
                tags.setdefault(key, []).extend(map(str, frame.text))
    elif isinstance(audio, MP4):
        for key, values in audio.items():
            if key == "covr":
                images = [(3, bytes(value)) for value in values]
            elif key in ("trkn", "disk"):
                name = "TRACKNUMBER" if key == "trkn" else "DISCNUMBER"
                tags[name] = [f"{n}/{total}" if total else str(n) for n, total in values]
            else:
                tags[ATOMS[key]] = values
    elif isinstance(audio, ASF):
        for key, values in audio.items():
            # ASF content description fields are present even when cleared.
            if any(str(value) for value in values):
                tags[ASF_KEYS[key]] = list(map(str, values))
    elif isinstance(audio, WavPack):
        for key, value in audio.items():
            name = "TRACKNUMBER" if key.upper() == "TRACK" else key.upper()
            tags[name] = str(value).split("\0")
    else:
        tags = {key.upper(): values for key, values in audio.items()}
        if isinstance(audio, FLAC):
            images = [(int(picture.type), picture.data) for picture in audio.pictures]
    return tags, images


def attachments(folder):
    scenarios = {}
    for test in json.loads((folder / "manifest.json").read_text()):
        for item in test["attachments"]:
            name = item["suggestedHumanReadableName"].split("_")[0].removesuffix(".json")
            if not name.startswith("trackfold-"):
                continue
            scenario = name.removeprefix("trackfold-")
            if scenario in scenarios:
                raise ValueError(f"Duplicate attachment for {scenario}")
            data = json.loads((folder / item["exportedFileName"]).read_bytes())
            scenarios[scenario] = {unicodedata.normalize("NFC", k): base64.b64decode(v, validate=True)
                                   for k, v in data.items()}
    return scenarios


def verify(folder):
    specs = {f["path"]: f for f in json.loads((ROOT / "manifest.json").read_text())["files"] if f["readable"]}
    covered = {path for path, spec in specs.items() if spec["artwork"]}
    cases = {"edited": set(specs), "covers": covered, "removed": covered,
             "tools": {"Problems/whitespace.flac", "Credits/structured.flac", "Signal Garden/01-first-light.mp3"}
                      | {p for p in specs if p.startswith("Multi Disc/")},
             "fields": {p for p in specs if p.startswith("Signal Garden/")}}
    exported = attachments(folder)
    if exported.keys() != cases.keys():
        raise ValueError(f"Unexpected or missing test attachments: {exported.keys() ^ cases.keys()}")
    exported["original"] = {p: (ROOT / "Music" / p).read_bytes() for p in specs}
    cases["original"] = set(specs)
    errors = []
    for scenario, paths in cases.items():
        if paths != exported[scenario].keys():
            raise ValueError(f"{scenario}: unexpected or missing files {paths ^ exported[scenario].keys()}")
        for path in sorted(paths):
            spec = specs[path]
            expected = spec["properties"].copy()
            artwork = spec["artwork"]
            if scenario == "edited":
                expected["ALBUM"] = ["Edited Album — Тест"]
                expected.pop("COMMENT", None)
            elif scenario == "fields":
                expected.update(FIELDS)
            elif scenario == "tools":
                if path == "Problems/whitespace.flac":
                    expected.update(TITLE=["Padded Signal"], ARTIST=["Fixture Ensemble"])
                elif path == "Credits/structured.flac":
                    expected["ARTIST"] = ["Fixture Ensemble", "Гость"]
                elif path == "Signal Garden/01-first-light.mp3":
                    expected.update(TITLE=["first-light"], TRACKNUMBER=["1"])
                else:
                    track = int(Path(path).stem) + 3
                    disc = 2 if "/CD 1/" in path else 3
                    expected.update(TRACKNUMBER=[f"{track}/6"], DISCNUMBER=[f"{disc}/3"])
            elif scenario == "covers":
                artwork = ["back.png"]
            elif scenario == "removed":
                artwork = []
            try:
                tags, images = read(exported[scenario][path], spec["format"])
            except Exception as error:
                errors.append(f"{scenario}/{path}: cannot decode: {error}")
                continue
            for key in sorted(tags.keys() | expected.keys()):
                if tags.get(key) != expected.get(key):
                    errors.append(f"{scenario}/{path}: {key} expected {str(expected.get(key))[:90]}, got {str(tags.get(key))[:90]}")
            # APIC frame order is not significant. Verify role and full bytes.
            expected_images = [(3 if i == 0 else 4, (ROOT / "Artwork" / name).read_bytes())
                               for i, name in enumerate(artwork)]
            if sorted(images) != sorted(expected_images):
                errors.append(f"{scenario}/{path}: embedded image bytes or roles differ")
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"Mutagen verified {len(specs)} originals and {sum(map(len, cases.values())) - len(specs)} saved files.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("attachments", type=Path, help="Directory exported by xcresulttool export attachments")
    verify(parser.parse_args().attachments)
