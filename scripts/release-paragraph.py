"""Wählt den deutschen Absatz für genau eine Produktversion aus."""
from pathlib import Path
import re
import sys


def paragraph(history, version):
    prefix = "Savage Mod Player " + version
    for part in re.split(r"\n\s*\n", history.strip()):
        text = part.strip()
        if text == prefix or text.startswith((prefix + " ", prefix + "\n")):
            return text + "\n"
    return ""


if __name__ == "__main__":
    version, source, output = sys.argv[1:]
    Path(output).write_text(paragraph(Path(source).read_text(encoding="utf-8"), version), encoding="utf-8")
