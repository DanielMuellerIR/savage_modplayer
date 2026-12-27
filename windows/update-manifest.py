#!/usr/bin/env python3
"""Erstellt oder prüft das signierte Manifest eines Windows-Updatepakets."""

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import stat
import struct
import subprocess
import tempfile
import zipfile
import zlib


ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = "https://github.com/DanielMuellerIR/savage_modplayer"
MAX_PACKAGE = 512 * 1024**2
MAX_EXPANDED = 1024**3
MAX_FILES = 20_000
MAX_CENTRAL_DIRECTORY = 16 * 1024**2
MAX_MANIFEST = 65_536
MAX_NOTES = 8192
PROGRAMS = ("savage-mod-player.exe", "savage-desktop-engine.exe", "savage-cli.exe")
LAUNCHER_DLLS = (
    "archive.dll", "libcrypto-3-x64.dll", "liblzma.dll", "libz.dll",
    "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll",
)
DLL_NAME = re.compile(r"[a-z0-9][a-z0-9._-]*\.dll", re.ASCII | re.IGNORECASE)
REQUIRED_FILES = (
    "VERSION",
    *PROGRAMS,
    "qt.conf",
    "Qt6Core.dll",
    "Qt6Gui.dll",
    "Qt6Qml.dll",
    "Qt6Quick.dll",
    "plugins/platforms/qwindows.dll",
    "plugins/platforms/qoffscreen.dll",
    "qml/QtQuick/qmldir",
    "qml/QtQuick/Controls/qmldir",
    "qml/QtQuick/Controls/Basic/qmldir",
    "qml/QtMultimedia/qmldir",
    "swiftCore.dll",
    "msvcp140.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
    "licenses/Savage-LICENSE.txt",
    "licenses/Swift-LICENSE.txt",
    "licenses/Qt-LICENSE.txt",
    "licenses/MSVC-REDIST.txt",
)
VERSION_PATTERN = re.compile(r"(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}")
NAME_PATTERN = re.compile(r"[-a-zA-Z0-9._+@ ()]+")
DEVICE_PATTERN = re.compile(r"(?:CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])", re.IGNORECASE)


def read_limited(path, limit):
    with path.open("rb") as stream:
        raw = stream.read(limit + 1)
    if len(raw) > limit:
        raise ValueError(f"{path.name} überschreitet die erlaubte Größe.")
    return raw


def validate_entry(member):
    # zipfile kürzt Dateinamen mit NUL. Für die Prüfung zählt der gespeicherte Name.
    name = member.orig_filename
    directory = member.is_dir()
    path = name[:-1] if directory else name
    parts = path.split("/")
    kind = stat.S_IFMT(member.external_attr >> 16) if member.create_system == 3 else 0
    if (len(name) > 240 or len(parts) > 24 or parts[0].lower() == ".savage-stage"
            or any(len(part) > 200 or not NAME_PATTERN.fullmatch(part) or part.endswith((".", " "))
                   or DEVICE_PATTERN.fullmatch(part.split(".", 1)[0].rstrip(" "))
                   for part in parts)
            or kind not in (0, stat.S_IFDIR if directory else stat.S_IFREG)
            or member.external_attr & 0x400
            or (member.external_attr & 0x10 and not directory)
            or member.flag_bits & 0x2041
            or member.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED)
            or (directory and member.file_size != 0)):
        raise ValueError(f"Unzulässiger Windows-Archivpfad oder Dateityp: {name!r}.")
    return parts


def validate_pe(stream, name, size, subsystem=None):
    header = stream.read(64)
    if len(header) != 64 or header[:2] != b"MZ":
        raise ValueError(f"{name} ist keine Windows-x64-PE-Datei.")
    offset = struct.unpack_from("<I", header, 60)[0]
    # Das PE-Header-Lesen muss auch bei komprimierten Einträgen begrenzt bleiben.
    if not 64 <= offset <= min(size - 94, 1024**2):
        raise ValueError(f"Ungültiger PE-Header in {name}.")
    stream.seek(offset)
    pe = stream.read(94)
    if (pe[:6] != b"PE\0\0\x64\x86" or len(pe) != 94 or pe[24:26] != b"\x0b\x02"
            or bool(struct.unpack_from("<H", pe, 22)[0] & 0x2000) != name.lower().endswith(".dll")):
        raise ValueError(f"{name} hat die falsche Prozessorarchitektur oder den falschen PE-Typ.")

    if subsystem is not None and struct.unpack_from("<H", pe, 92)[0] != subsystem:
        raise ValueError(f"{name} hat das falsche Windows-Subsystem.")


def central_directory_count(stream, size):
    # Die Standardbibliothek lädt den gesamten ZIP-Index. Vorher Eintragszahl
    # und Größe begrenzen. Die Paketgrenzen erfordern weder ZIP64 noch Split-ZIP.
    tail_size = min(size, 22 + 65535)
    stream.seek(-tail_size, 2)
    tail = stream.read(tail_size)
    end = tail.rfind(b"PK\x05\x06")
    if end >= 0 and end + 22 <= tail_size:
        _, disk, central_disk, local_count, count, length, offset, comment = struct.unpack_from(
            "<4s4H2LH", tail, end,
        )
        if (disk == central_disk == 0 and 0 < local_count == count <= MAX_FILES
                and 0 < length <= MAX_CENTRAL_DIRECTORY
                and offset + length == size - tail_size + end
                and end + 22 + comment == tail_size):
            return count
    raise ValueError("Unzulässiges ZIP-Inhaltsverzeichnis.")


def inspect_launchers(directory, runtime_directory):
    for name, subsystem in (("savage-launcher.exe", 2), ("savage-cli.exe", 3), ("savage-update.exe", None)):
        with (directory / name).open("rb") as stream:
            stream.seek(0, 2)
            size = stream.tell()
            stream.seek(0)
            validate_pe(stream, name, size, subsystem)
            stream.seek(0)
            binary = stream.read()
            if (b"SavageModPlayer-Update-Production" not in binary
                    or b"SavageModPlayer-Update-Testing" in binary
                    or b"11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=" in binary):
                raise ValueError(f"{name} ist kein Produktionsbau.")
    present = set()
    for path in runtime_directory.iterdir():
        name = path.name.lower()
        if not DLL_NAME.fullmatch(path.name) or not path.is_file() or path.is_symlink() or name in present:
            raise ValueError(f"Unzulässige Launcher-Laufzeitdatei: {path.name!r}.")
        with path.open("rb") as stream:
            validate_pe(stream, path.name, path.stat().st_size)
        present.add(name)
    missing = [name for name in LAUNCHER_DLLS if name not in present]
    if missing:
        raise ValueError("Unvollständige Launcher-Laufzeit: " + ", ".join(missing))


def inspect_package(archive, version):
    if not VERSION_PATTERN.fullmatch(version):
        raise ValueError("Ungültige Windows-Releaseversion.")
    if archive.name != f"savage-mod-player-{version}-windows-x64.zip":
        raise ValueError("Der ZIP-Dateiname passt nicht zum Windows-Release.")
    with archive.open("rb") as stream:
        stream.seek(0, 2)
        size = stream.tell()
        if not 0 < size <= MAX_PACKAGE:
            raise ValueError("Unzulässige Paketgröße.")
        expected_count = central_directory_count(stream, size)
        with zipfile.ZipFile(stream) as package:
            members = package.infolist()
            if len(members) != expected_count or sum(m.file_size for m in members) > MAX_EXPANDED:
                raise ValueError("Das entpackte Windows-Paket ist zu groß.")
            entries = {}
            directories = {}
            files = {}
            for entry in members:
                parts = validate_entry(entry)
                name = "/".join(parts)
                lower = name.lower()
                if lower in entries:
                    raise ValueError(f"Doppeltes Archivziel: {name!r}.")
                entries[lower] = entry
                depth = len(parts) + int(entry.is_dir())
                for end in range(1, depth):
                    parent = "/".join(parts[:end])
                    key = parent.lower()
                    if key in files or directories.setdefault(key, parent) != parent:
                        raise ValueError(f"Konflikt zwischen Windows-Archivpfaden: {name!r}.")
                if not entry.is_dir():
                    if lower in directories:
                        raise ValueError(f"Datei ersetzt ein Archivverzeichnis: {name!r}.")
                    files[lower] = entry
                if len(files) + len(directories) > MAX_FILES:
                    raise ValueError("Das Windows-Paket enthält zu viele Archivziele.")
            missing = [name for name in REQUIRED_FILES if name.lower() not in files]
            if not any(name.startswith("plugins/multimedia/") and name.endswith(".dll") for name in files):
                missing.append("plugins/multimedia/*.dll")
            if missing:
                raise ValueError("Unvollständiges Windows-Paket: " + ", ".join(missing))
            with package.open(files["version"]) as version_file:
                expected = version.encode("ascii")
                if version_file.read(64) not in (expected, expected + b"\n", expected + b"\r\n"):
                    raise ValueError("VERSION im Paket stimmt nicht.")
            for name, entry in files.items():
                if not entry.file_size and name.startswith("licenses/"):
                    raise ValueError(f"Leerer Lizenzhinweis: {entry.filename!r}.")
                with package.open(entry) as payload:
                    if name.endswith((".dll", ".exe")):
                        subsystem = {"savage-mod-player.exe": 2, "savage-cli.exe": 3}.get(name)
                        validate_pe(payload, entry.filename, entry.file_size, subsystem)
                    for _ in iter(lambda: payload.read(1024**2), b""):
                        pass  # Bis zum Ende lesen, damit zipfile die CRC prüft.
        stream.seek(0)
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024**2), b""):
            digest.update(block)
    return size, digest.hexdigest()


def decode_base64(data, length):
    encoded = data.rstrip(b"\r\n")
    raw = base64.b64decode(encoded, validate=True)
    if len(raw) != length or base64.b64encode(raw) != encoded:
        raise ValueError("Ungültige Base64-Kodierung für Ed25519-Schlüssel oder Signatur.")
    return raw


def verify_signature(raw, signature, key_bytes, openssl):
    key = decode_base64(key_bytes, 32)
    sig = decode_base64(signature, 64)
    with tempfile.TemporaryDirectory(prefix="savage-windows-signature-") as path:
        root = Path(path)
        # RFC 8410 SubjectPublicKeyInfo, passend zum Linux-Manifestformat.
        (root / "key.der").write_bytes(bytes.fromhex("302a300506032b6570032100") + key)
        (root / "manifest").write_bytes(raw)
        (root / "signature").write_bytes(sig)
        result = subprocess.run(
            [openssl, "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(root / "key.der"),
             "-rawin", "-in", str(root / "manifest"), "-sigfile", str(root / "signature")],
            capture_output=True, timeout=10,
        )
        if result.returncode:
            raise ValueError("Die Ed25519-Signatur konnte nicht verifiziert werden.")


def manifest_json(document):
    raw = (json.dumps(document, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")
    if len(raw) > MAX_MANIFEST:
        raise ValueError("Das Update-Manifest ist zu groß.")
    return raw


def read_notes(path):
    if path is None:
        return ""
    with path.open(encoding="utf-8") as stream:
        notes = stream.read(MAX_NOTES).encode("utf-8")[:MAX_NOTES].decode("utf-8", errors="ignore")
    if any(ord(char) < 32 and char not in "\r\n\t" for char in notes):
        raise ValueError(f"{path.name} enthält unzulässige Steuerzeichen.")
    return notes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("output", type=Path, nargs="?")
    parser.add_argument("--version")
    parser.add_argument("--notes", type=Path)
    parser.add_argument("--notes-de", type=Path)
    parser.add_argument("--verify", action="store_true")
    parser.add_argument("--public-key", type=Path)
    parser.add_argument("--openssl", default="openssl")
    parser.add_argument("--launcher-directory", type=Path)
    parser.add_argument("--launcher-runtime-directory", type=Path)
    args = parser.parse_args()
    if args.verify and (not args.public_key or not args.output):
        parser.error("--verify benötigt ein Manifest und --public-key.")
    if bool(args.launcher_directory) != bool(args.launcher_runtime_directory):
        parser.error("--launcher-directory und --launcher-runtime-directory gehören zusammen.")
    try:
        version = args.version or (ROOT / "VERSION").read_text(encoding="ascii").strip()
        if args.launcher_directory:
            inspect_launchers(args.launcher_directory, args.launcher_runtime_directory)
        size, digest = inspect_package(args.archive, version)
        if args.output is None:
            return
        document = dict(
            schema=1, product="savage-mod-player", platform="windows", arch="x64",
            package="zip", version=version,
            url=f"{REPOSITORY}/releases/download/v{version}/{args.archive.name}",
            size=size, sha256=digest, notes=read_notes(args.notes),
        )
        notes_de = read_notes(args.notes_de)
        if notes_de:
            document["notes_de"] = notes_de
        expected = manifest_json(document)
        if args.verify:
            raw = read_limited(args.output, MAX_MANIFEST)
            sig = read_limited(args.output.with_suffix(".json.sig"), 256)
            verify_signature(raw, sig, read_limited(args.public_key, 256), args.openssl)
            if raw != expected:
                raise ValueError("Signiertes Manifest passt nicht zum Windows-Release.")
        else:
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_bytes(expected)
    except (OSError, ValueError, zipfile.BadZipFile, zlib.error, subprocess.TimeoutExpired) as error:
        parser.exit(1, f"FEHLER: {error}\n")


if __name__ == "__main__":
    main()
