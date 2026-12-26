#!/usr/bin/env python3
"""Wählt unabhängig das neueste vollständige Release jeder Desktopplattform."""
import json
import re
import sys


def select_releases(pages):
    selected = {}
    for page in pages:
        for release in page:
            tag = release["tag_name"]
            match = re.fullmatch(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", tag)
            if not match or release["draft"] or release["prerelease"]:
                continue
            version = tuple(map(int, match.groups()))
            names = [asset["name"] for asset in release["assets"] if asset["state"] == "uploaded"]
            expected_linux = f"savage-mod-player-{tag[1:]}-linux-x86_64.tar.gz"
            windows = f"savage-mod-player-{tag[1:]}-windows-x64"
            available = {
                "macos": sum(name.endswith(".dmg") for name in names) == 1,
                "linux": names.count(expected_linux) == 1,
                "windows": all(names.count(windows + suffix + checksum) == 1
                               for suffix in (".zip", "-setup.exe", "-sources.zip")
                               for checksum in ("", ".sha256")),
            }
            for platform, complete in available.items():
                if complete and (platform not in selected or version > selected[platform][0]):
                    selected[platform] = (version, tag)
    if set(selected) != {"macos", "linux", "windows"}:
        raise ValueError("Für macOS, Linux und Windows ist jeweils ein vollständiges stabiles Release erforderlich.")
    return {platform: selected[platform][1] for platform in ("macos", "linux", "windows")}


if __name__ == "__main__":
    print(json.dumps(select_releases(json.load(sys.stdin))))
