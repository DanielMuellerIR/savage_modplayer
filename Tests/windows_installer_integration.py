#!/usr/bin/env python3
"""Prüft das gebaute Inno-Setup unter einem separaten Windows-Testkonto."""

import argparse
import ctypes
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


PROGID = "SavageModPlayer.Module"
CLASSES = r"Software\Classes"
UNINSTALL_KEY = r"Software\Microsoft\Windows\CurrentVersion\Uninstall\{1E3343DC-6899-4DEE-9445-7588A665CCD3}_is1"
EXTENSIONS = (".mod", ".s3m", ".xm", ".it")
ROOT_FILES = (
    "savage-launcher.exe", "savage-cli.exe", "savage-update.exe", "active.json",
    "archive.dll", "libcrypto-3-x64.dll", "liblzma.dll", "libz.dll",
    "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll",
)


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def shell_folder(identifier):
    # Die echten Windows-Benutzerordner sind maßgeblich, auch für Inno Setup.
    buffer = ctypes.create_unicode_buffer(260)
    result = ctypes.windll.shell32.SHGetFolderPathW(None, identifier, None, 0, buffer)
    require(result == 0 and bool(buffer.value), "Der Windows-Profilpfad ist nicht verfügbar.")
    return Path(buffer.value)


def query_value(path, name=""):
    import winreg

    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, path) as key:
            return winreg.QueryValueEx(key, name)
    except FileNotFoundError:
        return None


def default_associations():
    return {
        extension: (
            query_value(CLASSES + "\\" + extension),
            query_value(r"Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts"
                        + "\\" + extension + r"\UserChoice", "ProgId"),
        )
        for extension in EXTENSIONS
    }


def check_registration(root, shortcut, installed):
    import winreg

    command = query_value(CLASSES + "\\" + PROGID + r"\shell\open\command")
    uninstall = query_value(UNINSTALL_KEY, "DisplayName")
    expected = f'"{root / "savage-launcher.exe"}" "%1"'
    if installed:
        require(command == (expected, winreg.REG_SZ), "Der Öffnen-mit-Befehl ist falsch.")
        require(uninstall == ("Savage Mod Player", winreg.REG_SZ), "Der Eintrag unter Installierte Apps fehlt.")
    else:
        require(command is None and uninstall is None, "Die Produktregistrierung besteht weiterhin.")
    for extension in EXTENSIONS:
        offer = query_value(CLASSES + "\\" + extension + r"\OpenWithProgids", PROGID)
        require(
            offer == ("", winreg.REG_SZ) if installed else offer is None,
            f"Öffnen mit für {extension} hat den falschen Registrierungszustand.",
        )
    require(shortcut.is_file() == installed, "Der Startmenüeintrag hat den falschen Zustand.")


def run_command(arguments, work, environment, timeout, log=None):
    command = [str(argument) for argument in arguments]
    try:
        result = subprocess.run(command, cwd=work, env=environment, stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"Zeitlimit bei {Path(command[0]).name}.") from error
    if result.returncode:
        details = result.stderr.decode("utf-8", errors="replace").strip()
        if log is not None and log.is_file():
            details += "\n" + "\n".join(log.read_text(encoding="utf-8-sig", errors="replace").splitlines()[-12:])
        raise RuntimeError(f"{Path(command[0]).name} meldet Exitcode {result.returncode}. {details}")
    return result.stdout


def run_inno(program, work, environment, label, timeout):
    log = work / (label + ".log")
    arguments = [program, "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", f"/LOG={log}"]
    if label == "setup":
        arguments.append("/SP-")
    run_command(arguments, work, environment, timeout, log)


def wait_until(predicate, message, timeout=15):
    deadline = time.monotonic() + timeout
    while not predicate():
        require(time.monotonic() < deadline, message)
        time.sleep(0.1)


def ready_picture(path, data):
    try:
        with path.open("rb") as picture:
            png = picture.read(8) == b"\x89PNG\r\n\x1a\n"
            picture.seek(-12, os.SEEK_END)
            complete = picture.read(12) == b"\x00\x00\x00\x00IEND\xaeB`\x82"
    except OSError:
        return False
    return png and complete and not (data / "desktop.lock").exists()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("installer", type=Path)
    parser.add_argument("--confirm-disposable-profile", required=True, metavar=r"COMPUTER\KONTO",
                        help="Das aktive isolierte Windows-Testkonto laut whoami.")
    args = parser.parse_args()
    require(sys.platform == "win32" and sys.getwindowsversion().build >= 22000,
            "Der Test benötigt Windows 11.")
    require(not ctypes.windll.shell32.IsUserAnAdmin(),
            "Ein separates Windows-Testkonto ohne erhöhten Prozess verwenden.")

    system = Path(os.environ["SystemRoot"])
    account = subprocess.check_output([system / "System32" / "whoami.exe"], text=True, timeout=5).strip()
    require(account.casefold() == args.confirm_disposable_profile.casefold(),
            "Die Bestätigung stimmt nicht mit dem aktiven Windows-Konto überein.")

    installer = args.installer.resolve(strict=True)
    artifact = re.fullmatch(r"savage-mod-player-([0-9]+\.[0-9]+\.[0-9]+)-windows-x64-setup\.exe", installer.name)
    require(installer.is_file() and artifact is not None, "Pfad zum gebauten Windows-x64-Setup erwartet.")
    version = artifact.group(1)
    local_appdata = shell_folder(0x001C)  # CSIDL_LOCAL_APPDATA
    shortcut = shell_folder(0x0002) / "Savage Mod Player.lnk"  # CSIDL_PROGRAMS
    root = local_appdata / "Programs" / "SavageModPlayer"
    data = local_appdata / "SavageModPlayer"
    require(not root.exists() and not root.is_symlink() and not data.exists() and not data.is_symlink(),
            "Installation oder Nutzerdaten sind vorhanden. Ein frisches Testkonto verwenden.")
    check_registration(root, shortcut, installed=False)
    defaults = default_associations()

    environment = dict(os.environ)
    environment["PATH"] = str(system / "System32") + ";" + str(system)
    environment["LOCALAPPDATA"] = str(local_appdata)
    for name in tuple(environment):
        if name.startswith(("QT_", "QML", "SAVAGE_")):
            del environment[name]

    with tempfile.TemporaryDirectory(prefix="savage-installer-test-") as directory:
        work = Path(directory)
        bundle = root / "versions" / version
        sentinel = b"Daten des Windows-Installer-Tests\n"
        foreign = (root / "foreign-file.txt", data / "library-test-data.bin", bundle / "foreign-version-file.txt")
        uninstaller = root / "unins000.exe"
        backup = bundle.with_name(version + ".previous-1")
        make_cleanup_attempt = False
        try:
            root.mkdir(parents=True)
            data.mkdir()
            for path in foreign[:2]:
                path.write_bytes(sentinel)
            # Nach einem In-App-Update kann dieser Stand nach der Deinstallation bestehen bleiben.
            bundle.mkdir(parents=True)
            (bundle / ".savage-stage").write_bytes(b"a" * 64)
            (bundle / "preserve.txt").write_bytes(sentinel)
            make_cleanup_attempt = True
            run_inno(installer, work, environment, "setup", 120)

            require((backup / "preserve.txt").read_bytes() == sentinel,
                    "Setup hat die ältere Updateinstallation überschrieben.")
            state = json.loads((root / "active.json").read_text(encoding="utf-8"))
            require(state == dict(active=version, previous="", pending=False, rejected=""),
                    "Setup hat die erwartete Startversion nicht aktiviert.")
            require((bundle / "VERSION").read_text(encoding="ascii").strip() == version,
                    "Die installierte Versionsdatei ist falsch.")
            require(all((root / name).is_file() for name in ROOT_FILES), "Der Installation fehlen Programmdateien.")
            require((bundle / "plugins" / "platforms" / "qoffscreen.dll").is_file(),
                    "Der Installation fehlt das Qt-Offscreen-Plugin.")
            check_registration(root, shortcut, installed=True)
            require(default_associations() == defaults, "Setup hat Standarddateizuordnungen verändert.")

            output = run_command([root / "savage-cli.exe", "--help"], work, environment, 20)
            require(b"savage-cli" in output, "Die CLI-Weiterleitung lieferte keine Hilfe.")
            run_command([bundle / "savage-mod-player.exe", "--update-self-test"], work, environment, 35)
            capture = work / "installed player.png"
            capture_data = work / "capture-profile"
            capture_env = dict(environment, SAVAGE_DESKTOP_DATA=str(capture_data))
            run_command([root / "savage-launcher.exe", "--screenshot", capture], work, capture_env, 20)
            wait_until(lambda: ready_picture(capture, capture_data),
                       "Der installierte Starter hat keine vollständige Prüfansicht erzeugt.")

            # Diese Sperre hält der Updater schon während des Downloads,
            # wenn update.lock für weitere Player-Starts frei bleiben muss.
            for name in ("install.lock", "update.lock"):
                with (root / name).open("wb"):
                    blocked = subprocess.run([uninstaller, "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"],
                                             cwd=work, env=environment, timeout=30)
                    require(blocked.returncode != 0 and (root / "active.json").is_file(),
                            f"Die Deinstallation lief trotz belegter Sperre {name}.")
                    check_registration(root, shortcut, installed=True)
                (root / name).unlink()
                require(not (root / "install.lock").exists(), "Die Deinstallation hielt die Sperre weiter.")
            foreign[2].write_bytes(sentinel)
            require(all(path.read_bytes() == sentinel for path in foreign), "Setup änderte fremde Testdateien.")
            managed = [path for path in root.rglob("*") if path.is_file() and path not in foreign
                       and backup not in path.parents]
            make_cleanup_attempt = False
            run_inno(uninstaller, work, environment, "uninstall", 90)
            wait_until(lambda: not any(path.exists() for path in managed),
                       "Die Deinstallation ließ verwaltete Dateien zurück.")
            check_registration(root, shortcut, installed=False)
            require((backup / "preserve.txt").read_bytes() == sentinel
                    and (backup / ".savage-stage").read_bytes() == b"a" * 64,
                    "Die Deinstallation änderte die gesicherte Updateinstallation.")
            require(default_associations() == defaults, "Die Deinstallation änderte Standarddateizuordnungen.")
            require(all(path.read_bytes() == sentinel for path in foreign), "Die Deinstallation änderte fremde Testdateien.")
        finally:
            if make_cleanup_attempt and uninstaller.is_file():
                try:
                    run_inno(uninstaller, work, environment, "cleanup", 90)
                except RuntimeError as error:
                    print(f"Aufräumen fehlgeschlagen: {error}", file=sys.stderr)
            # Ausschließlich die eigenen Markierungen und danach leere Ordner entfernen.
            for path in foreign:
                if path.is_file() and not path.is_symlink() and path.read_bytes() == sentinel:
                    path.unlink()
            for parent in (backup, bundle):
                for name, expected in ((".savage-stage", b"a" * 64), ("preserve.txt", sentinel)):
                    path = parent / name
                    if path.is_file() and not path.is_symlink() and path.read_bytes() == expected:
                        path.unlink()
            for path in (backup, bundle, root / "versions", root, data):
                try:
                    path.rmdir()
                except OSError:
                    pass

    print("Windows-Setup, HKCU, CLI, GUI-Start und Deinstallation geprüft.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        raise SystemExit(f"FEHLER: {error}") from None
