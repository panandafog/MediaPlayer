#!/usr/bin/env python3
"""Regenerate committed synthetic audio from the hand-authored manifest.

Requires ffmpeg on PATH and tag-editor-fixtures-requirements.txt. Neither is
needed by Xcode tests. Tags are authored with Mutagen, independently of TagLib.
"""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import zlib

from mutagen import id3
from mutagen.aiff import AIFF
from mutagen.asf import ASF
from mutagen.flac import FLAC, Picture
from mutagen.mp4 import MP4, MP4Cover
from mutagen.oggopus import OggOpus
from mutagen.oggvorbis import OggVorbis
from mutagen.wavpack import WavPack
from mutagen.wave import WAVE


FIXTURES = Path(__file__).resolve().parents[1] / "MediaPlayerTests/Fixtures/TagEditor"
ID3_FRAMES = {
    "TITLE": id3.TIT2, "ARTIST": id3.TPE1, "ALBUM": id3.TALB,
    "ALBUMARTIST": id3.TPE2, "COMPOSER": id3.TCOM, "GENRE": id3.TCON,
    "DATE": id3.TDRC, "TRACKNUMBER": id3.TRCK, "DISCNUMBER": id3.TPOS,
}
MP4_ATOMS = {
    "TITLE": "\xa9nam", "ARTIST": "\xa9ART", "ALBUM": "\xa9alb",
    "ALBUMARTIST": "aART", "COMPOSER": "\xa9wrt", "GENRE": "\xa9gen",
    "DATE": "\xa9day", "COMMENT": "\xa9cmt",
}
CODECS = {"mp3": "libmp3lame", "flac": "flac", "aac": "aac", "alac": "alac", "wav": "pcm_s16le"}
CODECS.update({"aiff": "pcm_s16be", "opus": "libopus", "vorbis": "vorbis",
               "wavpack": "wavpack", "tta": "tta", "wma": "wmav2"})


def png(rgb):
    """A tiny original cover, made with stdlib; no downloaded artwork."""
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    pixels = (b"\0" + bytes(rgb) * 32) * 32
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 32, 32, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))


def legacy_mp3(path, spec):
    """Write the two ID3 versions Mutagen reads but cannot save."""
    props = spec["properties"]
    def value(key):
        return props[key][0].encode("latin1")
    if spec["id3Version"] == 1:
        fields = b"".join(value(key).ljust(30, b"\0") for key in ("TITLE", "ARTIST", "ALBUM"))
        with path.open("ab") as stream:
            stream.write(b"TAG" + fields + b"\0" * 33 + bytes([int(value("TRACKNUMBER")), 255]))
    else:
        frames = bytearray()
        for key, frame in [("TITLE", b"TT2"), ("ARTIST", b"TP1"), ("ALBUM", b"TAL"), ("TRACKNUMBER", b"TRK")]:
            data = b"\0" + value(key)
            frames.extend(frame + len(data).to_bytes(3, "big") + data)
        size = bytes((len(frames) >> shift) & 127 for shift in (21, 14, 7, 0))
        path.write_bytes(b"ID3\x02\0\0" + size + frames + path.read_bytes())


def write_tags(path, spec, artwork):
    properties = spec["properties"]
    pictures = spec["artwork"]
    if spec.get("id3Version") in (1, 2):
        legacy_mp3(path, spec)
    elif spec["format"] == "flac":
        audio = FLAC(path)
        audio.clear()
        audio.update(properties)
        audio.clear_pictures()
        for index, name in enumerate(pictures):
            image = Picture()
            image.data = (artwork / name).read_bytes()
            image.mime = "image/png"
            image.type = 3 if index == 0 else 4
            image.desc = "Front" if index == 0 else "Back"
            image.width = image.height = 32
            image.depth = 24
            audio.add_picture(image)
        audio.save()
    elif spec["format"] in ("vorbis", "opus", "wavpack", "wma"):
        audio = {"vorbis": OggVorbis, "opus": OggOpus, "wavpack": WavPack, "wma": ASF}[spec["format"]](path)
        if audio.tags is None:
            audio.add_tags()
        audio.clear()
        if spec["format"] == "wma":
            keys = {"TITLE": "Title", "ARTIST": "Author", "ALBUM": "WM/AlbumTitle",
                    "TRACKNUMBER": "WM/TrackNumber", "COMMENT": "Description"}
            audio.update({keys[key]: values for key, values in properties.items()})
        elif spec["format"] == "wavpack":
            audio.update({key: "\0".join(values) for key, values in properties.items()})
        else:
            audio.update(properties)
        audio.save()
    elif spec["format"] in ("aac", "alac"):
        audio = MP4(path)
        audio.clear()
        for key, values in properties.items():
            if key in MP4_ATOMS:
                audio[MP4_ATOMS[key]] = values
            elif key in ("TRACKNUMBER", "DISCNUMBER"):
                numbers = [int(part) for part in values[0].split("/")]
                audio["trkn" if key == "TRACKNUMBER" else "disk"] = [(numbers[0], numbers[1] if len(numbers) > 1 else 0)]
            else:
                raise ValueError(f"Unsupported MP4 fixture property: {key}")
        if pictures:
            audio["covr"] = [MP4Cover((artwork / name).read_bytes(), imageformat=MP4Cover.FORMAT_PNG) for name in pictures]
        audio.save()
    else:
        container = {"wav": WAVE, "aiff": AIFF}.get(spec["format"])
        tags = id3.ID3()
        for key, values in properties.items():
            if key in ID3_FRAMES:
                tags.add(ID3_FRAMES[key](encoding=3, text=values))
            elif key == "COMMENT":
                tags.add(id3.COMM(encoding=3, lang="eng", desc="", text=values))
            else:
                tags.add(id3.TXXX(encoding=3, desc=key, text=values))
        for index, name in enumerate(pictures):
            tags.add(id3.APIC(encoding=3, mime="image/png", type=3 if index == 0 else 4,
                              desc=name, data=(artwork / name).read_bytes()))
        if container is not None:
            # The bare WAV deliberately has no ID3 chunk at all.
            if properties or pictures:
                wave = container(path)
                wave.add_tags()
                wave.tags.update(tags)
                wave.save()
        else:
            version = spec.get("id3Version", 4)
            if version == 3:
                tags.update_to_v23()
            tags.save(path, v2_version=version)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reuse-base", action="store_true",
                        help="Copy existing base tracks and rebuild the transcoded, retagged and truncated fixtures")
    parser.add_argument("--output", type=Path, default=FIXTURES,
                        help="Destination for Music, Artwork and checksums.json; defaults to committed fixtures")
    args = parser.parse_args()
    encoder = shutil.which("ffmpeg")
    if not encoder:
        parser.error("ffmpeg is required to regenerate fixtures")
    manifest = json.loads((FIXTURES / "manifest.json").read_text())
    output = args.output.resolve()
    music = output / "Music"
    artwork = output / "Artwork"
    music.mkdir(parents=True, exist_ok=True)
    artwork.mkdir(parents=True, exist_ok=True)
    for name, color in [("front.png", (30, 100, 210)), ("back.png", (210, 70, 40))]:
        (artwork / name).write_bytes(png(color))
    for spec in manifest["files"]:
        path = music / spec["path"]
        path.parent.mkdir(parents=True, exist_ok=True)
        if "transcodeFrom" in spec:
            # The native Vorbis encoder requires stereo and explicit experimental mode.
            options = ["-ac", "2", "-strict", "experimental"] if spec["format"] == "vorbis" else []
            subprocess.run([
                encoder, "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
                "-i", str(music / spec["transcodeFrom"]), "-map", "0:a:0", "-map_metadata", "-1",
                "-c:a", CODECS[spec["format"]], *options, "-fflags", "+bitexact", "-flags:a", "+bitexact", str(path),
            ], check=True)
            write_tags(path, spec, artwork)
        elif "retagFrom" in spec:
            shutil.copyfile(music / spec["retagFrom"], path)
            if spec["format"] == "mp3":
                id3.delete(path)
            write_tags(path, spec, artwork)
        elif "truncateFrom" in spec:
            path.write_bytes((music / spec["truncateFrom"]).read_bytes()[:spec["keepBytes"]])
        elif args.reuse_base:
            if output != FIXTURES:
                shutil.copyfile(FIXTURES / "Music" / spec["path"], path)
        elif "copyOf" in spec:
            shutil.copyfile(music / spec["copyOf"], path)
        elif not spec["readable"]:
            path.write_bytes(b"Trackfold synthetic damaged MP3 fixture. This is not audio.\n")
        else:
            subprocess.run([
                encoder, "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
                "-f", "lavfi", "-i", f"sine=frequency={spec['frequencyHz']}:sample_rate=44100",
                "-t", str(spec["durationSeconds"]), "-ac", "1", "-c:a", CODECS[spec["format"]],
                "-map_metadata", "-1", "-fflags", "+bitexact", "-flags:a", "+bitexact", str(path),
            ], check=True)
            write_tags(path, spec, artwork)
    # Expected tags/problems remain hand-authored. Only byte checksums are generated.
    paths = sorted([music / spec["path"] for spec in manifest["files"]] + list(artwork.glob("*.png")))
    hashes = {str(path.relative_to(output)): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}
    (output / "checksums.json").write_text(json.dumps(hashes, indent=2, ensure_ascii=False) + "\n")
    if output != FIXTURES:
        shutil.copyfile(FIXTURES / "manifest.json", output / "manifest.json")
    print(f"Generated {len(manifest['files'])} audio fixtures in {output}")


if __name__ == "__main__":
    main()
