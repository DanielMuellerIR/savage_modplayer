import Foundation
import SavageModPlayerCore
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// ============================================================================
// Echtzeit-Wiedergabe von einem oder mehreren Modulen, mit Tastatursteuerung.
//
// Ein Titel und eine ganze Playlist laufen bewusst durch denselben Code: Eine
// Playlist ist hier nur eine Liste mit mehr als einem Eintrag. Damit gibt es
// keinen zweiten Wiedergabepfad, der auseinanderlaufen koennte.
//
// Tastatursteuerung braucht ein Terminal. Unter Linux kann zusätzlich MPRIS
// über den Sitzungsbus steuern; ohne beides läuft der Titel bis zum Ende.
// ============================================================================

/// Wie ein einzelner Titel geendet hat.
private enum TrackOutcome {
    /// Song zu Ende (oder Zeitlimit erreicht).
    case finished
    case nextRequested
    case previousRequested
    case restartRequested
    case quitRequested
    case failed(String)
}

enum RegularInputError: Error, LocalizedError {
    case openFailed(String)
    case inspectFailed(String)
    case readFailed(String)
    case oversized
    case notRegular
    case configureFailed(String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let detail):
            return PresentationLanguage.current.text("Datei liess sich nicht oeffnen: \(detail)", "Could not open file: \(detail)")
        case .inspectFailed(let detail):
            return PresentationLanguage.current.text("Dateityp liess sich nicht bestimmen: \(detail)", "Could not determine the file type: \(detail)")
        case .readFailed(let detail):
            return PresentationLanguage.current.text("Datei ließ sich nicht lesen: \(detail)", "Could not read the file: \(detail)")
        case .oversized:
            return PresentationLanguage.current.text("Die Moduldatei ist größer als 64 MiB.", "The module file exceeds 64 MiB.")
        case .notRegular:
            return PresentationLanguage.current.text("Quelle ist keine reguläre Datei.", "The input is not a regular file.")
        case .configureFailed(let detail):
            return PresentationLanguage.current.text("Dateizugriff liess sich nicht vorbereiten: \(detail)", "Could not prepare file access: \(detail)")
        }
    }
}

/// Prüft den geöffneten Dateityp, bevor Daten gelesen werden. Unter POSIX
/// verhindert O_NONBLOCK das Warten auf einen Schreiber, falls der Pfad eine FIFO ist.
func readRegularInput(at url: URL) throws -> Data {
    let limit = ModuleMetadataIndex.maximumFileBytes
    #if os(Windows)
    let path = Array(try WindowsFileOperations.fileSystemPath(url, extended: true).utf16) + [0]
    let handle = path.withUnsafeBufferPointer {
        CreateFileW($0.baseAddress, GENERIC_READ, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                    nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else {
        throw RegularInputError.openFailed("Win32 \(GetLastError())")
    }
    defer { _ = CloseHandle(handle) }

    // CreateFileW wartet nicht auf eine freie Named-Pipe-Instanz. Eine
    // geöffnete Pipe oder ein Zeichengerät wird vor dem ersten Lesen abgelehnt.
    let type = GetFileType(handle)
    guard type != DWORD(FILE_TYPE_UNKNOWN) else {
        throw RegularInputError.inspectFailed("Win32 \(GetLastError())")
    }
    guard type == DWORD(FILE_TYPE_DISK) else { throw RegularInputError.notRegular }

    var size = LARGE_INTEGER()
    guard GetFileSizeEx(handle, &size) else { throw RegularInputError.inspectFailed("Win32 \(GetLastError())") }
    guard size.QuadPart <= limit else { throw RegularInputError.oversized }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        if InterruptWatch.wasRequested { throw CancellationError() }
        var count: DWORD = 0
        try buffer.withUnsafeMutableBytes { bytes in
            guard ReadFile(handle, bytes.baseAddress, DWORD(bytes.count), &count, nil) else {
                let error = GetLastError()
                if error == DWORD(ERROR_HANDLE_EOF) { return }
                throw RegularInputError.readFailed("Win32 \(error)")
            }
            guard count <= limit - data.count else { throw RegularInputError.oversized }
            data.append(contentsOf: bytes.prefix(Int(count)))
        }
        if count == 0 { return data }
    }
    #else
    let descriptor = url.path.withCString { path in
        open(path, O_RDONLY | O_NONBLOCK)
    }
    guard descriptor >= 0 else {
        throw RegularInputError.openFailed(String(cString: strerror(errno)))
    }
    var descriptorNeedsClose = true
    defer {
        if descriptorNeedsClose { _ = close(descriptor) }
    }

    var info = stat()
    guard fstat(descriptor, &info) == 0 else {
        throw RegularInputError.inspectFailed(String(cString: strerror(errno)))
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else {
        throw RegularInputError.notRegular
    }

    let flags = fcntl(descriptor, F_GETFL)
    guard flags >= 0, fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
        throw RegularInputError.configureFailed(String(cString: strerror(errno)))
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    descriptorNeedsClose = false
    guard info.st_size <= limit else { throw RegularInputError.oversized }
    var data = Data()
    while true {
        if InterruptWatch.wasRequested { throw CancellationError() }
        guard let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { return data }
        guard chunk.count <= limit - data.count else { throw RegularInputError.oversized }
        data.append(chunk)
    }
    #endif
}

/// Sammelt alle spielbaren Module unterhalb eines Ordners, sortiert nach Pfad.
///
/// Bewusst direkt enumeriert statt ueber `PlaylistScanner.collectEntries`:
/// Dieser Weg packt nichts aus und legt kein Temp-Verzeichnis an — weder
/// `--list` noch die Wiedergabe sollen etwas auf die Platte schreiben.
func playableModules(in directory: URL) -> [URL]? {
    guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else {
        return nil
    }
    var found: [URL] = []
    while let fileURL = enumerator.nextObject() as? URL {
        // Die Endung allein reicht nicht: Ein Ordner `sammlung.mod` wurde
        // bislang aufgelistet, eine FIFO `stream.xm` bei --play sogar mit
        // Data(contentsOf:) geoeffnet und konnte dadurch unbegrenzt blockieren.
        // Symlinks sind ebenfalls keine regulaeren Dateien; Foundation meldet
        // sie ueber diesen Wert deshalb als false.
        let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
        if values?.isRegularFile == true, PlaylistScanner.isModFile(fileURL) {
            found.append(fileURL)
        }
    }
    return found.sorted { $0.path < $1.path }
}

/// Spielt die Module der Reihe nach ueber die Audio-Ausgabe der Plattform.
///
/// - Returns: Der Exit-Code des Prozesses: 0, wenn mindestens ein Titel lief,
///   sonst 1.
func runRealtimePlayback(
    modules: [URL],
    seconds: Double,
    useInterpolation: Bool,
    quiet: Bool
) -> Int32 {
    let format = PCMSinkFactory.preferredFormat(channels: 2)
    let frameLimit: UInt64?
    do {
        // Derselbe dokumentierte Vertrag wie im Offline-Pfad: 0 = ganzer Song,
        // aber hoechstens 600 s. Bei einer Playlist gilt er je Titel.
        frameLimit = try ModuleRenderer.liveFrameLimit(
            sampleRate: format.sampleRate,
            maxDurationSeconds: seconds > 0 ? seconds : 600.0
        )
    } catch {
        reportError(PresentationLanguage.current.text("Wiedergabe-Fehler: \(error.localizedDescription)", "Playback error: \(error.localizedDescription)"))
        return 1
    }

    // Ctrl-C und `kill` sollen die Audio-Ausgabe schliessen, statt den Prozess
    // mittendrin abzuschneiden — und sie sollen ueberhaupt wirken, auch ohne
    // Terminal (siehe InterruptWatch).
    InterruptWatch.install()

    let keyboard = TerminalKeyboard.makeIfInteractive()
    defer { keyboard?.restore() }
    if keyboard != nil && !quiet {
        reportError(PresentationLanguage.current.text("Tasten: [Leertaste/p] Pause  [n/→] nächster  [b/←] vorheriger  [q] Ende", "Keys: [Space/p] Pause  [n/→] Next  [b/←] Previous  [q] Quit"))
    }

    var index = 0
    var playedAnything = false
    var mode = PlaybackMode.playing
    let media = DesktopMediaControls.make(format: format)

    while index >= 0 && index < modules.count && !InterruptWatch.wasRequested {
        let url = modules[index]
        guard let mod = loadModule(at: url) else {
            index += 1
            continue
        }
        if InterruptWatch.wasRequested { break }
        let position = modules.count > 1 ? "[\(index + 1)/\(modules.count)] " : ""
        let title = mod.name.isEmpty ? url.lastPathComponent : mod.name
        media?.setTrack(title: title, url: url.absoluteString, index: index, count: modules.count)
        report(
            PresentationLanguage.current.text("\(position)Spiele '\(title)' (\(mod.format), \(mod.channelCount) ch) ", "\(position)Playing “\(title)” (\(mod.format), \(mod.channelCount) ch) ")
            + "@ \(Int(format.sampleRate)) Hz …",
            quiet: quiet
        )

        switch playSingleTrack(
            mod: mod, format: format, frameLimit: frameLimit,
            useInterpolation: useInterpolation, quiet: quiet, keyboard: keyboard,
            media: media, mode: &mode
        ) {
        case .finished:
            playedAnything = true
            index += 1
        case .nextRequested:
            playedAnything = true
            index += 1
        case .previousRequested:
            playedAnything = true
            // Am Anfang der Liste bleibt "zurueck" beim aktuellen Titel und
            // startet ihn neu — das ist das Verhalten jedes Players.
            index = max(0, index - 1)
        case .restartRequested:
            playedAnything = true
        case .quitRequested:
            report(PresentationLanguage.current.text("Wiedergabe beendet.", "Playback ended."), quiet: quiet)
            // Ein per Taste beendeter Lauf ist ein Erfolg; ein abgebrochener
            // meldet den ueblichen Signal-Exit-Code, damit Skripte den
            // Unterschied sehen.
            return InterruptWatch.wasRequested ? 130 : 0
        case .failed(let detail):
            reportError(PresentationLanguage.current.text("Wiedergabe abgebrochen: \(detail)", "Playback stopped: \(detail)"))
            return 1
        }
    }

    if InterruptWatch.wasRequested {
        report(PresentationLanguage.current.text("Wiedergabe beendet.", "Playback ended."), quiet: quiet)
        return 130
    }
    if !playedAnything {
        // Die einzelnen Gruende stehen schon oben; hier bleibt nur das Fazit,
        // damit der Exit-Code 1 nicht unerklaert dasteht.
        reportError(PresentationLanguage.current.text("Kein Modul konnte abgespielt werden.", "No modules could be played."))
        return 1
    }
    report(PresentationLanguage.current.text("Wiedergabe beendet.", "Playback ended."), quiet: quiet)
    return 0
}

// MARK: - Ein Titel

private func playSingleTrack(
    mod: Mod,
    format: PCMFormat,
    frameLimit: UInt64?,
    useInterpolation: Bool,
    quiet: Bool,
    keyboard: TerminalKeyboard?,
    media: DesktopMediaControls?,
    mode: inout PlaybackMode
) -> TrackOutcome {
    let source = ModulePCMSource(
        mod: mod, format: format, maxFrames: frameLimit, useInterpolation: useInterpolation
    )
    let sink = PCMSinkFactory.makeDefault(format: format)
    // Das Warten auf das Songende laeuft auf einem eigenen Thread, damit der
    // Haupt-Thread regelmaessig nach Tasten und nach Ctrl-C sehen kann. Der
    // Grund wird nicht weitergereicht: `waitUntilFinished()` liefert ihn laut
    // Vertrag bei jedem weiteren Aufruf erneut und blockiert dann nicht mehr.
    let finished = DispatchSemaphore(value: 0)
    var hasStarted = false
    func startPlayback() throws {
        let render = source.renderBlock()
        try sink.start(render: media?.meter(render, channels: format.channels) ?? render)
        Thread.detachNewThread {
            _ = sink.waitUntilFinished()
            finished.signal()
        }
    }
    if mode == .playing {
        do {
            try startPlayback()
            hasStarted = true
        } catch {
            return .failed(error.localizedDescription)
        }
    }
    media?.setStatus(mode)

    while true {
        // Ohne Tastatur wartet die Schleife hier kurz; mit Tastatur uebernimmt
        // das die Tastenabfrage weiter unten.
        let pollInterval: DispatchTime = keyboard == nil ? .now() + 0.1 : .now()
        let trackFinished = finished.wait(timeout: pollInterval) == .success
        if InterruptWatch.wasRequested {
            return stopAndReport(sink, as: .quitRequested)
        }
        if trackFinished { return outcome(for: sink.waitUntilFinished()) }
        var command = media?.poll()
        if command == nil, let key = keyboard?.waitForCommand(timeoutMilliseconds: 100) {
            switch key {
            case .togglePause: command = .togglePause
            case .nextTrack: command = .nextTrack
            case .previousTrack: command = .previousTrack
            case .quit: command = .quit
            }
        }
        if case .togglePause = command { command = mode == .playing ? .pause : .play }
        switch command {
        case .play:
            guard mode != .playing else { continue }
            do {
                if hasStarted { try sink.resume() }
                else { try startPlayback(); hasStarted = true }
                mode = .playing
            } catch { return stopAndReport(sink, as: .failed(error.localizedDescription)) }
            media?.setStatus(mode)
            report("Weiter.", quiet: quiet)
        case .pause:
            guard mode == .playing else { continue }
            do { try sink.pause() }
            catch { return stopAndReport(sink, as: .failed(error.localizedDescription)) }
            mode = .paused
            media?.setStatus(mode)
            report("Pause.", quiet: quiet)
        case .stop:
            guard mode != .stopped else { continue }
            mode = .stopped
            media?.setStatus(mode)
            return stopAndReport(sink, as: .restartRequested)
        case .nextTrack:
            return stopAndReport(sink, as: .nextRequested)
        case .previousTrack:
            return stopAndReport(sink, as: .previousRequested)
        case .quit:
            return stopAndReport(sink, as: .quitRequested)
        case .togglePause, nil:
            continue
        }
    }
}

/// Haelt die Ausgabe an und wartet ab, bis sie wirklich steht — sonst griffe
/// der naechste Titel auf ein Geraet zu, das noch der alte Sink haelt.
private func stopAndReport(_ sink: PCMSink, as outcome: TrackOutcome) -> TrackOutcome {
    sink.stop()
    _ = sink.waitUntilFinished()
    return outcome
}

private func outcome(for reason: PCMSinkFinishReason) -> TrackOutcome {
    switch reason {
    case .sourceFinished, .stopped, .outputClosed:
        return .finished
    case .failed(let detail):
        return .failed(detail)
    case .notStarted:
        return .failed(PresentationLanguage.current.text("Die Audio-Ausgabe startete nicht.", "Audio output did not start."))
    }
}

// MARK: - Laden und Ausgabe

/// Liest und parst ein Modul. Ein kaputter Titel ist kein Abbruchgrund: Er wird
/// gemeldet und uebersprungen. Bleibt am Ende kein einziger spielbarer Titel
/// uebrig, endet der Prozess mit 1 — die Meldung geht also nie verloren.
private func loadModule(at url: URL) -> Mod? {
    let data: Data
    do {
        data = try readRegularInput(at: url)
    } catch is CancellationError { return nil }
    catch {
        reportError(PresentationLanguage.current.text("Datei nicht lesbar: \(cliPath(url)): \(error.localizedDescription)", "Could not read file \(cliPath(url)): \(error.localizedDescription)"))
        return nil
    }
    do {
        return try ModuleLoader.parse(data: data)
    } catch {
        reportError(PresentationLanguage.current.text("Parse-Fehler bei '\(url.lastPathComponent)': \(error.localizedDescription)", "Could not parse “\(url.lastPathComponent)”: \(error.localizedDescription)"))
        return nil
    }
}

private func report(_ message: String, quiet: Bool) {
    guard !quiet else { return }
    reportError(message)
}

/// Alle Meldungen gehen nach stderr — stdout bleibt fuer Nutzdaten frei
/// (`--stdout`, `--list`).
private func reportError(_ message: String) {
    writeCLIText(message + "\n", to: .standardError)
}
