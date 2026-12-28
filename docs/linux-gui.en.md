# Linux Desktop App

The Qt interface uses Geist and Geist Mono 1.10.0.
The fonts are bundled unmodified under the SIL Open Font License 1.1.
The package includes the license as `Geist-OFL.txt`.

**Language / Sprache:** [English](linux-gui.en.md) · [Deutsch](linux-gui.md)

Since 1.6.55, Savage Mod Player includes a Qt 6 desktop interface for Linux.
`linux/gui/` renders the interface; `savage-desktop-engine` uses the shared
Swift playback coordinator, storage formats, and render core. The audio thread
runs independently of the UI's JSON message channel. The CLI and its AppImage
remain separate deliverables.

## Build and Installation

Requirements: CMake ≥ 3.21, a C++17 compiler, Docker, Python 3, Qt ≥ 6.4 with
Quick, Quick Controls, Widgets, DBus, Network, Multimedia, and LinguistTools, plus the QML
modules for Controls, Layouts, Window, and Multimedia. The Swift build runs in
the official `swift:6.2.1-noble` container with ALSA, DBus, and zlib
development packages installed inside the container. The host does not need a
Swift runtime. At runtime, ALSA, libdbus, zlib, and the matching Qt system
libraries are required. FFmpeg is used for video export and preview; `.7z`
additionally requires `bsdtar` from libarchive.

```bash
./build.sh
./install.sh
~/.local/bin/savage-mod-player
~/.local/bin/savage-mod-player song.mod other.xm music-folder
```

On Debian/Ubuntu, the Qt build packages are typically `qt6-base-dev`,
`qt6-declarative-dev`, `qt6-multimedia-dev`, and `qt6-tools-dev`; the QML
runtime modules must also be installed. Qt Multimedia's GStreamer backend
also requires `gstreamer1.0-plugins-base` and `gstreamer1.0-plugins-good`
on Debian/Ubuntu. On Arch, the Qt packages are `qt6-base`,
`qt6-declarative`, `qt6-multimedia`, and `qt6-tools`. CMake reports any missing development
components.

`linux/build-gui.sh --image <image>` selects the Swift toolchain image.
`linux/install-gui.sh --prefix <path> --build-dir <path>` installs an existing
build without elevated privileges. Binaries are stored in versioned directories;
the launcher switches atomically to the new version. Any existing CLI `.desktop`
entry is backed up, hidden, and forwarded to the GUI so previous file
associations continue to work. `./install.sh --uninstall` removes the GUI launch
entries and restores the previous CLI entry. Collection data and versioned
installations are preserved.

## GitHub Updates and Prebuilt Linux Packages

Linux desktop releases with the updater provide
`savage-mod-player-<version>-linux-x86_64.tar.gz` and its matching SHA-256
checksum file. This archive bundles the Qt app, the static Swift engine, and the
installer; neither Docker nor Swift is needed to install it. The CLI AppImage is
a separate build and does not include the GUI updater.

On Ubuntu 24.04, the following runtime packages are required:

```bash
sudo apt install python3 openssl libasound2t64 libdbus-1-3 libqt6widgets6t64 \
  qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-layouts \
  qml6-module-qtquick-window qml6-module-qtmultimedia \
  qml6-module-qtqml-workerscript qml6-module-qtquick-templates \
  gstreamer1.0-plugins-base gstreamer1.0-plugins-good
```

Download the archive and checksum from the same GitHub release page, verify the
checksum with `sha256sum -c <archive-name>.sha256`, and extract the archive.
Inside the extracted `savage-mod-player-linux` directory, run `bash install.sh`.
Pass `--prefix <path>` to choose another user installation directory. Existing
collections and the previous version are preserved. A startup smoke check aborts
if required libraries are missing before replacing the active version. Already
running player instances can continue playback.

The player checks for updates at launch and at most once per day while running.
**Settings → Check for updates automatically** disables background checks.
**Help → Check for Updates…** and the matching button in Settings trigger a
manual check. New versions are shown and downloaded/installed only after
confirmation. The new version takes effect on the next launch; the player does
not restart itself after installation.

The update feed is published at
`https://danielmuellerir.github.io/savage_modplayer/linux/stable.json`. Ed25519
signatures use the same public key as the macOS updater. OpenSSL 3 verifies the
signature over the unmodified manifest bytes. The package must match the
product, architecture, package type, and a newer version, as well as the signed
size and SHA-256 digest. Redirects are restricted to GitHub HTTPS endpoints.
Unsafe archive paths, links, and special files are rejected. The feed tracks
published Linux packages independently of macOS releases. The already installed
installer verifies and activates the new package; parallel installations,
cancellation, and errors leave the active version intact.

**One-time migration:** Linux versions 1.6.57 and earlier do not yet include
this updater. Install 1.6.58 or newer once manually from the release archive or
a local source build; subsequent updates then work from inside the player.
Non-active source or test builds cannot update an existing user installation.
Automatic checks contact GitHub Pages, and confirmed downloads contact GitHub
Releases. Music and library data are never transmitted.

## Controls and Features

The main window mirrors the macOS layout in content and proportions: a 260 px
sidebar, header bar, position slider, channel meters/oscilloscopes, tracker
view, master oscilloscope, and transport bar. Narrow windows switch to compact
mode. Light/Dark themes, font zoom, and sidebar width are configurable.
Visualizers run at 60 FPS by default; Settings also offer 15 FPS as a
power-saving mode. A compact, hidden, or minimized main window stops scope/VU
capture and visualizer frame transfer while keeping transport and elapsed time
active. The separate Note Rain window follows the selected frame rate.

Files, recursive folders, and archives can be opened or dropped onto the window;
additional launches pass their files to the running instance. The library offers
a folder tree, metadata search/filters, favorites, saved filters, playlists,
queue, and history. The Instruments view supports previewing and sample WAV
export. The module and sample inspectors use the shared diagnostic models,
including envelopes, keymaps, and loop regions.

Playback, row/time jumps, tempo/speed, mute/solo, loop/shuffle, per-track sound
settings, sleep timer, and A/B looping share the same coordinator. The separate
Note Rain window uses the shared sequencer preview. Stereo WAV, channel stems,
batch and sample exports, and H.264/MOV video with lossless Float32 audio are
all available. Confirmed replacements of stereo and sample WAVs publish only
after export succeeds; failed exports preserve the previous destination file.
Sample exports keep the track selected before opening the save dialog.
`.savagecollection` transfers playlists, favorites, song markers, and sound
settings with track mapping, conflict resolution, and a recovery journal.

Space toggles Play/Pause; arrow keys switch tracks. On Linux, Ctrl shortcuts
replace Command shortcuts: Ctrl+O, Ctrl+F, Ctrl+,, and Ctrl+Shift+N for Note
Rain. Desktop media controls use MPRIS2, including position, seek, volume, loop,
and shuffle.

### Media Keys

Since 1.6.60, the running app registers the stable session-bus name
`org.mpris.MediaPlayer2.savage`, allowing KDE Plasma and Cinnamon to route
Play/Pause, Play, Pause, Stop, and Next/Previous track even when the window is
minimized. Load a track first. Pause preserves the position and Play resumes;
after Stop, Play restarts from the beginning of the track. Repeated Play or
Pause does not toggle the state.

When multiple players are running, the desktop chooses the target. Check the
Media widget in Plasma or Sound/Media keyboard shortcuts in Cinnamon. The key
must send a media event; a regular function key or Space is not enough. Do not
bind an extra global shortcut if the desktop already delivers the same key.
Volume/Mute keys control system output; MPRIS `Volume` controls the app's
volume. Media keys do not launch a closed app.

Without a media keyboard, delivery can be tested from a terminal in the same
graphical session:

```bash
gdbus call --session --dest org.mpris.MediaPlayer2.savage \
  --object-path /org/mpris/MediaPlayer2 \
  --method org.mpris.MediaPlayer2.Player.PlayPause
```

With `playerctl` installed, `playerctl --player=savage play-pause` also works.
Additional instances with separate collections receive the `.desktop<PID>`
suffix if the base name is already taken. A missing session bus or registration
error is reported on stderr while normal playback remains available. A D-Bus
test verifies app control; physical key delivery under KDE and Cinnamon remains
a separate desktop verification step.

## Concrete Platform Differences

| Area | Linux behavior and technical reason |
|---|---|
| Interface | Qt Quick instead of SwiftUI, because SwiftUI is unavailable on Linux. Geist and Geist Mono are bundled. The desktop controls window frames, file dialogs and menus. The app uses its own geometric icons. |
| Audio output | ALSA instead of AVAudioEngine. The external 3.2 kHz LED output filter is computed as a two-pole low-pass filter since Apple's EQ implementation is unavailable. The shared tracker DSP is identical. |
| Collection sync | CloudKit requires Apple's framework, account access, and a signed Apple app. Linux provides the verified `.savagecollection` file exchange and does not emulate CloudKit. |
| File preview | Quick Look and Finder integration are macOS services. Linux registers file types and opens them in the GUI; no file-manager preview extension is included. |
| Updates | Linux uses a signed GitHub feed and atomic user installations; macOS uses Sparkle. Both platforms require confirmation for download and installation. |
| Video | FFmpeg handles H.264/Float32 MOV instead of AVFoundation. Audio and video share the same integer 48 kHz sample clock; the final frame ends at the end of audio. |

The GUI is tested against synthetic modules without bundled music. Test commands
and boundaries are documented in the [test runbook](testing.md#linux-gui)
(German).
