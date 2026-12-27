"""Bereits veröffentlichte Pakete bleiben unter derselben Version unverändert."""
import hashlib
import json
from pathlib import Path
import sys


def missing_assets(remote, paths):
    existing = {item["name"]: item for item in remote}
    missing = []
    for path in paths:
        item = existing.get(path.name)
        # GitHub ersetzt Leerzeichen im DMG-Namen. Der Appcast verlangt genau ein DMG.
        if path.suffix == ".dmg":
            images = [asset for name, asset in existing.items() if name.endswith(".dmg")]
            if len(images) > 1:
                raise ValueError("Das Release enthält mehrere DMGs.")
            if images:
                item = images[0]
        if item is None:
            missing.append(path)
            continue
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        if item.get("state") != "uploaded" or item.get("digest") != "sha256:" + digest.hexdigest():
            raise ValueError(f"{path.name} ist bereits veröffentlicht und nicht als identisch bestätigt. Neue Version verwenden.")
    return missing


if __name__ == "__main__":
    try:
        for path in missing_assets(json.load(sys.stdin)["assets"], map(Path, sys.argv[1:])):
            print(path)
    except ValueError as error:
        sys.exit(str(error))
