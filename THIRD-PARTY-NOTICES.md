# Drittanbieterhinweise

Für den Projektcode gilt die [WTFPL](LICENSE). Die folgenden Hinweise
beschreiben die Bestandteile der verschiedenen Builds. Die Schriftarten
Geist und Geist Mono kamen unter Linux und Windows nach Version 1.6.75
hinzu. In den Paketen dieser Version sind sie noch nicht enthalten.

## macOS und iOS

Der macOS-Build enthält das Update-Framework Sparkle 2.10.0 unter seiner
MIT-Lizenz. [Package.swift](Package.swift) legt die Version fest.
[build_app.sh](build_app.sh) kopiert das Framework aus dem SwiftPM-Artefakt
nach `Contents/Frameworks/` und den vollständigen Lizenztext nach
`Contents/Resources/Sparkle-LICENSE.txt`. Das Framework aus dem Mac-Build
gehört nicht zur iPhone- oder iPad-App.

## Linux-Desktop

Das [Paketier-Skript](linux/package-gui.sh) liefert die Swift-Engine mit statisch
gebundener Swift-Laufzeit und die Schriftfamilien Geist und Geist Mono 1.10.0
aus. Im Archiv liegen [`Swift-LICENSE.txt`](linux/licenses/Swift-LICENSE.txt)
(Apache-2.0 mit Runtime Library Exception) und
[`Geist-OFL.txt`](linux/gui/fonts/Geist-OFL.txt) (SIL Open Font License 1.1).
Die Schriftdateien sind in die Qt-Oberfläche eingebettet. Qt, ALSA, D-Bus
und zlib kommen vom System. FFmpeg dient als separates Programm für den
Videoexport. Für die Videovorschau lädt Qt Multimedia ein System-Backend.
Der Player nutzt `bsdtar` für 7z-Archive.
[Voraussetzungen für den Linux-Desktop](docs/linux-gui.md)

## AppImage der Linux-CLI

[build-appimage.sh](linux/build-appimage.sh) verpackt die CLI mit statisch
gebundener Swift-Laufzeit und einer festgelegten AppImage-Runtime.
`usr/share/doc/savage-cli/licenses/` enthält den
[Swift-Lizenztext](linux/licenses/Swift-LICENSE.txt) und den
[MIT-Lizenztext der Runtime](linux/licenses/AppImage-runtime-LICENSE.txt).
Im selben Dokumentationsordner verzeichnet `build-info.txt` den Quellstand
der Runtime, die SHA-256-Prüfsummen und die zur Laufzeit benötigten
Systembibliotheken. `appimagetool` dient zur Erstellung des Pakets.

## Windows

[Herkunft und Lizenzen des Windows-Pakets](windows/THIRD-PARTY.txt)
nennt Qt einschließlich des Multimedia-Backends, den separaten FFmpeg-Build
für den Export, Geist und Geist Mono sowie die Swift-, MSVC-, Archiv- und
Update-Laufzeiten. Der [Paketbau](windows/README.md#paket-erstellen) legt
Lizenztexte passend zu den verwendeten Programmen und DLLs unter
`licenses/` ab. Im [Release 1.6.75](https://github.com/DanielMuellerIR/savage_modplayer/releases/tag/v1.6.75)
stehen `savage-mod-player-1.6.75-windows-x64-sources.zip` und die zugehörige
`.zip.sha256` neben Setup und Programmarchiv. Das Quellarchiv enthält unter
anderem sechs Qt-Module in Version 6.8.3, Quellen für beide FFmpeg-Builds,
die FFmpeg-Konfiguration für Version 7.1 und `SHA256SUMS`.

## Browserplayer und Vergleichstests

Der HTML5-Build verwendet Terser 5.51.4 als Minifier. Die
[Lockdatei](package-lock.json) führt dessen Build-Abhängigkeiten samt
Lizenzangaben. Die Anwendung lädt Terser zur Laufzeit nicht.
`openmpt123` ist ein separates Werkzeug für optionale Vergleichstests.
