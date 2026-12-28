Savage Mod Player 1.6.77 restores the correct pattern loop, tempo and volume when seeking to a specific time. Stopping resets the time display after a seek made while stopped. WAV replacement keeps a complete file at the chosen path, and the export dialog rejects invalid folder names before opening the folder picker. Windows updates remain retryable with older launchers, and cleanup can resume after a file lock is released.

Savage Mod Player 1.6.76 bundles Geist for the Linux and Windows interface and Geist Mono for the tracker and technical readouts. The Linux desktop package is smaller because the engine ships without debug symbols.

Savage Mod Player 1.6.75 protects WAV files changed during export and prevents a desktop restart while an export is running. On Windows, playback keeps pending audio when the output device changes, and seeking from media controls follows tempo changes. The Windows launcher handles busy instances and invalid arguments without rejecting a working update. To replace the launcher itself, uninstall the previous version and run Setup again. Your library and settings are kept.

Savage Mod Player 1.6.74 is the first public Windows release. Setup supports Windows 11 x64 and Windows 11 ARM64 through Prism. The installed player can check GitHub for signed updates and return to the previous version if startup fails. Windows Setup does not yet have a publisher signature. Uninstall the 1.6.73 preview once before running Setup. Your library and settings are kept. The desktop layout now responds to the space beside the sidebar. This release also includes fixes for archives, IT files and language selection on Linux.

Savage Mod Player 1.6.73 introduces a Windows 11 x64 preview with a Qt interface, WASAPI, media controls, CLI, archive import, and exports. Setup and the updater support versioned installations and rollback. The public Windows update channel is still inactive. The desktop layout now switches to compact mode based on the width of the main panel. ZIP links use the selected name to choose the archive reader.

Savage Mod Player 1.6.72 hardens the macOS appcast workflow for empty German release notes under Bash 3.2, fixes German `--help` and glob-safe `LANGUAGE` parsing in the Linux shell installers, deduplicates Linux shell and Python locale helpers, validates `version` and `sha256` fields on Linux update offers, enforces 1..4 byte widths on the remaining numeric OpenMPT STPM song chunks (`..MT`, `.MMP`, `.VWC`, `VWSL`), and uses a positive loop-type check in the Linux sample waveform view.

Savage Mod Player 1.6.71 completes English and German localization across macOS, Linux, and the shared core: fixes the remaining metadata progress label and adds `en.lproj/InfoPlist.strings` on macOS, translates remaining library, audio output, video/stem export, and OpenMPT diagnostic messages, localizes Linux installer and updater error messages, and updates English menu labels and the Linux GUI guide (`docs/linux-gui.en.md`).

Savage Mod Player 1.6.70 translates the macOS Instruments tab when the app is set to English.

Savage Mod Player 1.6.69 adds English and German menus, dialogs, tooltips, and playback and export messages to the Mac and Linux apps. Quick Look previews, the web player, and command-line help are available in both languages. The iPhone and iPad apps also translate library scan and skipped track messages.

Savage Mod Player 1.6.68 shows archive unpacking failures directly in the iOS library. The web player keeps the selected module available for retry when audio preparation fails after choosing a file or folder.

Savage Mod Player 1.6.67 reports failures to remove unpacked archives and failed library scans after import on iOS. The import report still lists the tracks that were copied. The web player restores its controls and reports audio initialization failures during file drops.

Savage Mod Player 1.6.66 rejects Linux update manifests that declare an unsupported package format. Earlier signed manifests remain compatible.

Savage Mod Player 1.6.65 keeps Linux playback controls responsive while a title is loading and stops superseded playlist scans. On macOS, a queued title can be retried after an audio start failure without losing the playlist position. Linux updates validate the download size header as ASCII decimal digits, and the web build safely embeds the audio worklet.

Savage Mod Player 1.6.64 gives the Linux command protocol typed request fields and separates export and note-preview jobs. The module and ZIP parsers separate structural checks from decoding. Mac and iPhone share playback settings presentation and CloudKit service construction.

Savage Mod Player 1.6.63 checks the JavaScript and embedded audio worklet in the built single-file player. The Linux app retains process diagnostics on failure and reports invalid download sizes more clearly. SwiftPM discovers ALSA and zlib only on Linux hosts.

Savage Mod Player 1.6.62 separates Linux dialogs and the note-rain window from the main window. On macOS, playlist scans share one request controller and the WAV export owns its own dialog state. The desktop controls and file formats are unchanged.

Savage Mod Player 1.6.61 applies Linux desktop commands in input order. Closing the command input preserves the final accepted setting and discards pending scans. A new selection can still replace a pending scan. macOS regression tests cover delayed file drops and returning to the playlist after queued tracks.

Savage Mod Player 1.6.60 improves Linux desktop media-key integration. MPRIS uses a stable player name, reports available transport actions when the first track loads, and checks registration failures. Play/Pause, Play, Pause, Stop and next/previous track use the existing playback coordinator; independent instances remain separately controllable.

Savage Mod Player 1.6.59 preserves playback of selected Linux search results when an older folder or archive scan finishes later. The Linux GUI CI explicitly installs the QtTest QML module and checks delayed scan completion against a new playback selection.

Savage Mod Player 1.6.58 adds signed GitHub updates to the Linux desktop app. Daily background checks can be disabled; Help and Settings offer a manual check. Confirmed updates verify Ed25519 signatures, archive size and SHA-256, test the new GUI/engine, and activate a versioned user installation atomically. Playback continues until the next start. Older Linux installations need a one-time manual installation of this release. The Linux GUI archive is now a required release asset. Also fixes Linux note-rain video export with FFmpeg 6.1.1 by preserving the requested frame timestamps. Includes the 60 FPS visualizers and 15 FPS power-saving mode from 1.6.57.

Savage Mod Player 1.6.57 defaults to 60 FPS visualizers on macOS and Linux and labels 15 FPS as the power-saving mode. Compact windows disable waveform/peak capture in the audio callback and discard the display buffers. Linux transfers visualizer frames separately from transport state and stops visualizer traffic while hidden or minimized. Note rain follows the selected frame rate. Existing frame-rate choices are retained; audio output is unchanged.

Savage Mod Player 1.6.56 fixes Linux desktop playback and inspection. Zoomed sample waveforms scroll correctly, saved playlists rebuild their metadata index after restart, and playing filtered results starts the first selected track. Note rain refreshes after seek/tempo/clock changes even while paused. Audio device failures stop playback and report the cause.

Savage Mod Player 1.6.55 adds a Linux desktop app with a Qt 6 interface following the macOS layout, colours and controls. It shares the Swift playback coordinator, tracker formatting, parsers, sequencer and renderer. The desktop app includes library filters, favorites, saved playlists, queue, note rain, song markers and A/B playback, sleep timer, track sound settings, inspectors, WAV/stem/batch/sample export, note-rain video and collection exchange. Linux uses ALSA, MPRIS and native file dialogs. Apple-only CloudKit, Quick Look and Sparkle are documented platform boundaries; system fonts and window decorations differ. The CLI and its AppImage remain separate.

Savage Mod Player 1.6.54 fixes the Linux menu launch without a music file. The terminal asks for a file or folder instead of briefly showing usage and closing. Invalid paths and playback errors allow another attempt. Opening a file through the desktop keeps direct playback. The installer and AppImage include the launcher; audio processing is unchanged.

Savage Mod Player 1.6.53 reduces repeated object accesses in the shared sample renderer. Sample position and loop direction are calculated locally; voice gain and panning are refreshed at tracker ticks, block starts, seeks and A/B restarts. This keeps Swift’s safety checks, loop formulas and the strict 64-channel/256-voice real-time limit unchanged. The stress test also compares every PCM sample between the live and offline paths. Regression checks verify volume and panning changes at their exact tracker frames across different callback sizes.

Savage Mod Player 1.6.52 adds explicit CloudKit build configuration for Mac and iPhone. Opt-in builds validate the provisioning profile, app identifier, container, environment, expiry and local signing key before enabling the provider. Default builds keep cloud access disabled. Development and production remain separate; iOS builds use existing profiles without creating signing assets automatically. The real development round trip Mac → iPhone → Mac passes for playlists, favorites, song markers and sound overrides, including stable IDs and a Mac restart. The reviewed CloudKit schema is deployed to production, and the notarized configured Mac build passes native checks without an iCloud account, including retry, protected local storage, file exchange and song markers after restart. The real production round trip and explicit two-device conflicts with marker deletion pass; a Mac restart preserves the resolved state. An additional production check transfers a 6.4 MB asset containing 20,000 synthetic track descriptions and rejects an actual stale conditional write; the temporary validation zone is removed and the app snapshot remains unchanged. Actual network disconnection, account switching, service throttling and large two-device UI collections remain outside these checks. First-time setup now recognizes an absent private zone; only explicit confirmation creates it, while an established checkpoint still fails closed when cloud state is missing. Strict performance gates pass on controlled macOS and Linux hosts. Shared CI runners can exceed the 64-channel/256-voice render and 20,000-track setup timing limits; those thresholds remain unchanged and the runner discrepancy is tracked separately.

Savage Mod Player 1.6.51 adds the local app integration for metadata synchronization on Mac and iPhone/iPad: setup, status, track mapping, explicit conflict decisions and retry. A durable observed state preserves accepted choices across interrupted publication and restarts; playlists, markers, sound overrides, sync state and selected preferences share one recovery transaction. Missing stores or lost preference keys cannot become cloud deletions. Global track IDs, account generations and conditional writes protect local edits and late results. The actual CloudKit provider remains disabled pending verified container configuration, entitlements, profiles and a real two-device service test. Manual collection transfer remains available. Local song markers retain subsecond timestamps while keeping older files readable.

Savage Mod Player 1.6.50 adds native note-rain video export on macOS. A paused preview uses the same renderer as the final MOV. Choose resolution up to Full HD, 24/25/30/60 fps, high or compact H.264 compression, appearance, lookahead and a duration limit. The title and sound options are captured when opening the dialog; rendering runs in the background with progress and cancellation. Existing destinations are protected, and a finished video can be shown in Finder. Fixes a crash when opening the video preview in standalone app bundles. Export dialog buttons remain readable at the largest text size.

Savage Mod Player 1.6.49 adds the offline note-rain video renderer to the macOS core. H.264 video and lossless stereo Float32 audio share an integer sample clock; the final image is trimmed to the exact audio end. Rendering uses bounded audio, pixel and note buffers, preserves sound options and logical IT channel ownership, supports cancellation, and publishes a new MOV file only after successful completion. The native export interface follows separately.

Savage Mod Player 1.6.48 adds native collection export and import on macOS and iPhone/iPad. A preview shows playlists, favorites, song markers and sound settings; users review local track matches, map or skip missing tracks and decide conflicts before importing. The versioned `.savagecollection` file carries metadata without music or local URLs. A recovery journal protects the collection and its preferences across interrupted imports. Volume, running timers and the playback queue stay local. Manual queue advancement also preserves the next entry if playback cannot start at sleep-timer expiry. Multi-line Mac mapping rows keep path hints and match status readable.

Savage Mod Player 1.6.47 adds the shared portable collection format for playlists, favorites, song markers and global/per-track sound settings. Versioned JSON carries file-relative hints and optional content fingerprints, with bounded reads and validated references. Import previews require track mapping and explicit conflict decisions, preserve local data and reject stale previews. The format contains no audio or local source URLs; native import/export controls are a separate upcoming step.

Savage Mod Player 1.6.46 adds per-track sound settings to the macOS and iPhone/iPad apps. Explicit overrides for MOD clock, stereo separation, interpolation and the LED output filter each replace only their matching global default. Stable source IDs preserve settings across track changes and restarts; resetting affects only the selected track. Clock controls are hidden for XM, S3M and IT, where they do not apply. Damaged settings files are preserved while safe global defaults remain in use.

Savage Mod Player 1.6.45 adds a sleep timer to the macOS and iPhone/iPad apps. The last ten seconds fade out independently of interface updates. Cancellation and extension restore the desired volume smoothly; expiry stops playback and prevents automatic interruption resume or late loading from restarting it. The countdown continues across pauses, tracks and A/B playback. The volume setting is preserved, and an active timer is not restored after restarting the app.

Savage Mod Player 1.6.44 adds batch WAV export on macOS. Select tracks from the current playlist or search results, choose stereo mixes or channel stems, and reuse saved audio settings. Existing destinations can be skipped or retained under a new name. Progress, cancellation and a batch report with per-track results keep completed outputs visible; files are rendered sequentially with bounded audio buffers.

Savage Mod Player 1.6.43 adds export of played stereo channel stems on macOS. IT background voices remain assigned to their logical channel. Float32 WAV stems and the reference mix share their start, length and gain. A manifest records audio options and master processing limits: stems are captured before the tanh limiter; mixer volume and the external LED output filter are excluded. Two streaming render passes keep memory bounded. The interface provides progress and cancellation while preserving existing destination folders.

Savage Mod Player 1.6.42 adds native A/B playback from the song-marker view.
A bounded background render reconstructs the actual route to A, including
running samples, effect memory and IT background voices. Every repeat restores
that state and includes all ticks and delays of B. Cancellation, unreachable
boundaries, pause and settings changes have explicit states. The Mac note rain
uses the same snapshot and frame interval. The LED output filter continues to
process the resulting stream; its output history is outside the replay snapshot.
The sample and module inspectors receive their captured module when opening,
preventing an empty sheet on the first invocation.

Savage Mod Player 1.6.41 fixes playlist and queue transitions. Queued Mac
tracks preserve the original list; interrupted iOS loads preserve pending
entries and the resume anchor. Tracks added during a failed load keep their
priority. Saved playlists can reopen more than 128 independent archives while
sharing extraction size limits; safety limits are reported separately from
missing sources. Native drop and queue regression checks cover these cases.

Savage Mod Player 1.6.40 adds named song markers on Mac, iPhone and iPad.
Position and row survive restarts for each original source, including repeated
patterns. Targets can be edited, deleted and opened using the existing row jump.
A separate visual section selection highlights the Mac tracker and note-rain
position strip. Missing targets and damaged storage files are preserved; music
files are not changed. The selected playback loop mode remains independent.

Savage Mod Player 1.6.39 adds a module/instrument inspector on Mac, iPhone
and iPad. It shows structure, explicit source metadata, envelopes with loop,
sustain and carry, and existing IT compatibility diagnostics. The effect guide
distinguishes formats and columns, preserves zero parameters and explains
recognized ignored commands. Static counts do not represent playback events.
Both inspectors are available in the player’s info menu on iPhone/iPad.

Savage Mod Player 1.6.38 adds a sample inspector on Mac, iPhone and iPad.
It shows zoomable waveforms, both stereo channels, normal/sustain loops and
their direction. All instrument samples and the global IT sample pool remain
accessible; stored XM/IT keyboard mappings show transposition and unassigned
keys. Inspection reads existing data and preserves the instrument preview.
Dialog keys operate the sheet instead of the transport.

Savage Mod Player 1.6.37 adds metadata search, sorting and saved filters on Mac,
iPhone and iPad. Search finds internal titles and instrument names as well as
filenames and folders. Format, channel count, favorites, unheard tracks and recent
additions can be combined. Playback keeps the explicitly selected display order;
changing the display does not replace that selection. Actual playback records a
stable heard status, while loading or restoring a paused track does not. Collection
hints distinguish matching filenames from identical content and show indexing errors.

Savage Mod Player 1.6.36 adds a shared background metadata index for upcoming
library search and sorting. It records module titles, formats, channel and
instrument/sample counts, names and bounded playback durations. Unchanged files
reuse a versioned cache; missing, invalid and oversized files have individual
states. Cancellation keeps partial progress. Cache/file limits and nonblocking
regular-file checks protect indexing from oversized data and named pipes.

Savage Mod Player 1.6.35 brings saved playlists and a session queue to iPhone
and iPad. Playlists support creation, renaming, deletion and track reordering;
relative library references survive changes to the app container. Missing tracks
remain recorded. Track context menus add to playlists or play next; the queue
resumes the previous selection and preserves stopped playback. Search results
can explicitly become the playback selection. New controls are localized in
German and English.

Savage Mod Player 1.6.34 adds named playlists to the macOS sidebar. Lists retain
their order and original file/archive sources across restarts; missing sources
remain recorded. Track menus add to saved lists or to a session queue, which
can be reordered and resumes the previous list after queued tracks. Search
results can explicitly become the playback selection. Favorites now use source
IDs; migration keeps unseen legacy names pending and leaves ambiguous names unassigned.

Savage Mod Player 1.6.33 introduces a versioned store for named playlists and
source-based track references. References survive temporary copies and nested
archive extraction; same-named files in different folders stay distinct.
Missing sources remain recorded, and invalid playlist data is rejected without
replacing the saved collection. The macOS interface follows in the next update.

Savage Mod Player 1.6.32 adds Sparkle updates to the macOS app, with a manual
check in the app menu and automatic checks controlled in Settings. Installation
requires confirmation; update archives and the feed are signed. Existing versions
need one manual DMG installation. The release workflow prepares the signed feed
for GitHub Pages; its initial setup is documented in `docs/sparkle-release.md`.

Savage Mod Player 1.6.31 cancels pending file imports when system Play or Pause
is used. The browser player also offers Stop during its first folder import,
before a module has finished loading.

Savage Mod Player 1.6.30 keeps browser transport controls connected to the active
audio graph when URL loads overlap initial audio setup. The note window routes
Play/Pause and Stop through the main transport, cancelling pending file imports.
Stereo and interpolation changes retain the note preview without recalculating
it. Linux release uploads now find the AppImage and checksum at the builder's
default path. An unreachable ALSA self-stop branch was removed.

Savage Mod Player 1.6.29 also drains the final macOS audio buffer when a valid
HAL timestamp is already in the past. The deadline starts no earlier than the
finished rendering of the buffer, while future presentation times and explicit Stop
keep their behavior. A deterministic regression covers stale, future and missing
timestamps; GitHub CI exposed the stale-timestamp case.

iOS watchdog tests now separate deterministic timeout/cancellation decisions
from asynchronous worker start and stop, avoiding unobserved scheduling assumptions.

Savage Mod Player 1.6.28 fixes issues found in a full source review:
concurrent audio sink start/stop, delayed notes, IT combined portamento and
modern tempo changes, short explicit sample loops, corrupt S3M PCM headers,
and oversized numeric IT extensions. macOS media commands safely reach the
main actor, and sample export keeps the selected song across playlist changes.
Nested playlist archives share extraction limits; hidden archive music is
included. Library deletion reports failures and preserves the remaining index.
Browser VU meters clear on Stop. Release and smoke-test scripts now
protect their destination, tags, processes and saved preferences.

Savage Mod Player 1.6.27 adds a Linux x86_64 AppImage built with pinned
appimagetool 1.9.1 and a verified runtime. It packages the terminal player
with its Swift runtime, icon, documentation and licenses.
Explicit CLI help now succeeds with exit code 0.

Savage Mod Player 1.6.26 adds MPRIS2 media controls to Linux CLI playback,
using libdbus-1. Desktop controls can pause/resume, stop/restart, change tracks
and volume, and read the title and position. No Linux GUI is added.

Savage Mod Player 1.6.25 follows the original Impulse Tracker 2.14 ping-pong
loop endpoints, including fractional sample steps. Two synthetic reference
renders exposed a longer loop period in the previous renderer.

Savage Mod Player 1.6.24 prepares the ProTracker vibrato/tremolo table when
creating playback channels, keeping its first initialization off the audio thread
in debug builds. Table values and audio output are unchanged.

Savage Mod Player 1.6.23 lets macOS CLI playback drain its final audio buffer
before reporting the natural end. An explicit Stop still interrupts playback.
The renderer and audio samples are unchanged.

Savage Mod Player 1.6.22 narrows the falling-note window when **Tonumfang** is
selected, keeping keys and note bars exactly as wide as in the full keyboard.
**Klaviatur** restores the previous window width, including a custom size.
The controls move below the title in narrow windows.

Savage Mod Player 1.6.21 defaults the falling-note window to an 88-key keyboard
from A0 to C8, extending it automatically for tracker notes outside that range.
Choose **Tonumfang** to zoom to the song or **Klaviatur** to return to the full
keyboard; the selection is remembered. Keys retain slender proportions when
zoomed, bars are narrower and key highlights are softer. Note names appear
horizontally or rotated inside bars when space permits; hovering still shows
the note, channel and duration.

Savage Mod Player 1.6.20 adds a separate macOS piano-roll window. Open **View
(Darstellung) → Notenregen öffnen** or press **Shift–Command–N**: upcoming tracker
notes fall towards a keyboard, labelled with their note names and coloured by
channel. Choose a two-, four-, or eight-second lookahead. Keys light up while
voices sound; mute and solo are respected. Pause, seek, tempo changes, pattern
loops and overlapping IT voices follow the same sequencer as audio playback.
The preview runs in the background only while its window is open.

Bars show triggered tracker notes and sounding voice durations. Sample contents
are not transcribed into notes, and pitch slides/vibrato do not move the bars.
After a manual seek or tempo change, the preview briefly recalculates.
The app packager now asks Swift for its binary directory, so builds with the
new Swift build system also package the freshly compiled executable.

Savage Mod Player 1.6.19 keeps forward Bxx/Dxx jumps within the current MOD order
playing until the actual song end. Delayed desktop and browser drops respect Stop
and newer selections. Browser Worklet messages carry their playback identity, so
late end events cannot restart playback or skip the newly selected track.

Savage Mod Player 1.6.18 fixes malformed IT resource exhaustion, unsafe library
symlink destinations, ping-pong playback, IT order jumps and stereo sample export.
Pending loads respect pause and newer selections; favorite queues update immediately.
The desktop tracker refreshes when changing modules. The web player resets voices
between tracks, preserves finite pattern loops and uses the selected file for playlist
navigation. Quick Look refreshes cached audio after upgrades. Linux desktop entries
use the installed executable path, and DMG cleanup only detaches its own mount.
The DMG builder reads the actual mount location and waits for Finder before setting
the installation layout. The window leaves room for Finder’s tab and path bars.

The reference comparison retains stereo energy and rejects misleading lag matches
with only two overlapping envelope values.

Savage Mod Player 1.6.17 shows up to eight channel scopes per row on wide iPads. Scope height uses the actual playback column width.

Savage Mod Player 1.6.16 uses the available height of the iPad playback column
for the master and channel oscilloscopes. iPhone sizing stays unchanged;
modules with many channels remain scrollable. The DMG builder also verifies
that Finder retains the intended window size and places icons above the
background labels.

Savage Mod Player 1.6.15 is a correctness release. It preserves rapid tempo
changes, reports incomplete library scans and imports honestly, and rejects
special files before the CLI can block on them.

## Playback

- BPM and speed changes now travel through independent atomic requests. A
  later change can no longer carry a stale value for the other control, and
  the UI keeps each requested value until the audio callback has published its
  acknowledgement. A late acknowledgement from an older audio block also
  cannot revive a tempo request that a seek has already superseded.
- The visualizer consumes each audio-block peak once. Faster UI polling keeps
  the latest waveform visible without applying the same VU attack repeatedly.

## Files and command line

- A failed file-type lookup makes a library scan incomplete instead of
  silently removing a known, still existing track. Recursive imports report
  the affected relative path instead of dropping the child without a trace.
  A module that cannot be read for fingerprinting likewise makes the scan
  explicitly incomplete instead of hiding a stale index entry behind success.
- A cancellation raised while a coordinated iCloud or File Provider read is
  hashing or copying data is reported as cancellation when that step returns.
- Direct CLI inputs are opened non-blocking and checked with `fstat` before
  reading. A named pipe such as `stream.mod` now fails immediately in analysis
  and live-playback modes instead of waiting forever for a writer.

## Build and verification

- The visualizer CPU measurement distinguishes a missing preferences domain
  from a failed backup. It aborts before changing preferences when backup
  fails, preserves a backup when restore fails, and only stops the process it
  started itself.
- The Linux static build handles rootless and user-namespace Docker modes
  explicitly, no longer hides ownership failures, and verifies every `.build`
  artifact from the host after the container exits.
- Automated regression coverage now includes playback, library, import, iOS,
  CLI, build-script, Linux-build logic, and browser paths.
