import Foundation
import SavageModPlayerCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

@MainActor
final class DesktopExports {
    private let player: ModPlayerCoordinator
    private let temporary: URL
    private let emit: @MainActor (DesktopEvent, [String: Any]) -> Void
    private var exportTask: Task<Void, Never>? {
        didSet { reportState() }
    }

    func reportState() { emit(.exportState, ["active": isRunning]) }
    private var exportModule: Mod?
    private var exportOptions = ChannelStemExportOptions()

    var isRunning: Bool { exportTask != nil }

    init(player: ModPlayerCoordinator, temporary: URL,
         emit: @escaping @MainActor (DesktopEvent, [String: Any]) -> Void) {
        self.player = player
        self.temporary = temporary
        self.emit = emit
    }

    func capturePlayback() {
        exportModule = player.activeMod
        exportOptions = .init(
            stereoSeparation: player.stereoSeparation, useInterpolation: player.useInterpolation, palClock: player.palClock,
            mutedChannels: (0..<player.channelCount).filter { player.isMuted(channelIndex: $0) },
            soloChannels: (0..<player.channelCount).filter { player.isSoloed(channelIndex: $0) })
        emit(.exportPrepared, ["title": player.trackName])
    }

    func cancel() { exportTask?.cancel() }
    func finish() async { await exportTask?.value }

    func beginWAV(_ v: DesktopRequest) {
        guard !isRunning, let mod = exportModule ?? player.activeMod, let basePath = v[.path]?.string else { return }
        let output: ChannelStemRenderer.Output = (v[.kind]?.string == "stems") ? .channelStems : .stereoMix
        let duration = v[.seconds]?.number ?? 180
        guard (0...600).contains(duration) else {
            emit(.error, ["message": PresentationLanguage.current.text("Die Exportdauer muss zwischen 0 und 600 Sekunden liegen.", "The export duration must be between 0 and 600 seconds.")])
            return
        }
        var options = exportOptions
        options.maximumSeconds = duration
        let capturedOptions = options
        let destination: URL
        let path: String
        let expected: WAVStamp?
        do {
            #if os(Windows)
            let base = WindowsFileOperations.url(filePath: basePath, isDirectory: output == .channelStems)
            #else
            let base = URL(fileURLWithPath: basePath, isDirectory: output == .channelStems)
            #endif
            if output == .channelStems {
                guard let name = v[.folderName]?.string, !name.isEmpty, name != ".", name != "..",
                      name == name.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.hasSuffix("."), name.utf16.count <= 255,
                      name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)) == nil,
                      name.range(of: #"(?i)^(con|prn|aux|nul|conin\$|conout\$|com[0-9¹²³]|lpt[0-9¹²³]) *(?:\.|$)"#,
                                 options: .regularExpression) == nil else { throw CocoaError(.fileWriteInvalidFileName) }
                destination = base.appendingPathComponent(name, isDirectory: true)
                #if os(Windows)
                guard try WindowsFileOperations.fileSystemPath(destination.deletingLastPathComponent()) ==
                          WindowsFileOperations.fileSystemPath(base) else { throw CocoaError(.fileWriteInvalidFileName) }
                path = try WindowsFileOperations.fileSystemPath(destination)
                #else
                guard destination.deletingLastPathComponent().standardizedFileURL.path == base.standardizedFileURL.path
                    else { throw CocoaError(.fileWriteInvalidFileName) }
                path = destination.path
                #endif
            } else {
                destination = base
                path = basePath
            }
            expected = try Self.wavStamp(destination, overwrite: output == .stereoMix && v[.overwrite]?.bool == true)
        } catch { emit(.error, ["message": error.localizedDescription]); return }
        let owner = self
        let coordinator = player
        exportTask = Task { [weak self] in
            let worker = Task.detached {
                if output == .stereoMix {
                    let staging = destination.deletingLastPathComponent().appendingPathComponent(".savage-mix-\(UUID()).wav")
                    #if os(Windows)
                    defer { try? WindowsFileOperations.removeFile(at: staging) }
                    #else
                    defer { try? FileManager.default.removeItem(at: staging) }
                    #endif
                    try coordinator.exportActiveModToWav(mod: mod, stereoSeparation: capturedOptions.stereoSeparation,
                        useInterpolation: capturedOptions.useInterpolation, palClock: capturedOptions.palClock,
                        destinationURL: staging, durationSeconds: capturedOptions.maximumSeconds)
                    try Self.publishWAV(staging, to: destination, replacing: expected)
                    return ["path": path] as [String: String]
                }
                _ = try ChannelStemRenderer.export(mod: mod, to: destination, options: capturedOptions, output: output) { progress in
                    Task { @MainActor in owner.emit(.progress, ["value": progress]) }
                }
                return ["path": path]
            }
            do {
                let report = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                self?.emit(.complete, ["path": path, "report": report])
            } catch is CancellationError { self?.emit(.cancelled, [:]) }
            catch { self?.emit(.error, ["message": error.localizedDescription]) }
            self?.exportTask = nil
        }
    }
    #if os(Windows)
    typealias WAVStamp = WindowsFileStamp
    #else
    struct WAVStamp: Sendable, Equatable {
        let inode: UInt64, size: UInt64
        let modified: Date
    }
    #endif
    nonisolated static func wavStamp(_ url: URL, overwrite: Bool) throws -> WAVStamp? {
        #if os(Windows)
        guard try WindowsFileOperations.entryExists(at: url) else { return nil }
        guard overwrite else { throw CocoaError(.fileWriteFileExists) }
        return try WindowsFileOperations.regularFileStamp(at: url)
        #else
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard overwrite else { throw CocoaError(.fileWriteFileExists) }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let inode = attributes[.systemFileNumber] as? NSNumber, let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { throw CocoaError(.fileWriteFileExists) }
        return WAVStamp(inode: inode.uint64Value, size: size.uint64Value, modified: modified)
        #endif
    }
    nonisolated static func publishWAV(_ source: URL, to destination: URL, replacing expected: WAVStamp?) throws {
        try Task.checkCancellation()
        if let expected {
            guard try wavStamp(destination, overwrite: true) == expected else {
                throw NSError(domain: "SavageDesktop", code: 2, userInfo: [NSLocalizedDescriptionKey: PresentationLanguage.current.text("Das Ziel wurde während des Exports geändert und bleibt erhalten.", "The destination changed during export and was preserved.")])
            }
        }
        #if os(Windows)
        if let expected { try WindowsFileOperations.publish(source, to: destination, matching: expected) }
        else { try WindowsFileOperations.publish(source, to: destination) }
        #else
        let manager = FileManager.default
        guard let expected else { return try manager.linkItem(at: source, to: destination) }
        let directory = destination.deletingLastPathComponent().appendingPathComponent(".savage-backup-\(UUID())")
        guard mkdir(directory.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = rmdir(directory.path) }
        let backup = directory.appendingPathComponent("original.wav")
        guard let rendered = try wavStamp(source, overwrite: true),
              link(source.path, backup.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            // Der Zielname verweist vor und nach dem atomaren Tausch auf
            // eine vollständige Datei, selbst wenn der Prozess dazwischen endet.
            try exchangeWAV(backup, destination)
        } catch {
            _ = unlink(backup.path)
            throw error
        }

        guard (try? wavStamp(backup, overwrite: true)) == expected else {
            // Wenn ein anderer Schreiber das neue Ziel bereits abgelöst hat,
            // beide Dateien erhalten und den Pfad zur verdrängten Kopie melden.
            if (try? wavStamp(destination, overwrite: true)) == rendered,
               (try? exchangeWAV(backup, destination)) != nil,
               (try? wavStamp(backup, overwrite: true)) == rendered,
               unlink(backup.path) == 0 {
                throw CocoaError(.fileWriteFileExists)
            }
            throw backupError(backup)
        }
        guard unlink(backup.path) == 0 else { throw backupError(backup) }
        #endif
    }
    #if !os(Windows)
    private nonisolated static func exchangeWAV(_ source: URL, _ destination: URL) throws {
        let result: Int32
        #if canImport(Glibc)
        typealias Rename = @convention(c) (Int32, UnsafePointer<CChar>, Int32, UnsafePointer<CChar>, UInt32) -> Int32
        guard let symbol = dlsym(nil, "renameat2") else { throw POSIXError(.ENOSYS) }
        let exchange = unsafeBitCast(symbol, to: Rename.self)
        let currentDirectory: Int32 = -100 // AT_FDCWD
        let swap: UInt32 = 2 // RENAME_EXCHANGE
        result = source.path.withCString { from in
            destination.path.withCString { to in exchange(currentDirectory, from, currentDirectory, to, swap) }
        }
        #elseif canImport(Darwin)
        result = renamex_np(source.path, destination.path, UInt32(RENAME_SWAP))
        #else
        throw POSIXError(.ENOSYS)
        #endif
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    #endif

    private nonisolated static func backupError(_ url: URL) -> NSError {
        let detail = PresentationLanguage.current.text("Konflikt beim Speichern. Sicherung unter", "Save conflict. Backup at")
        return NSError(domain: "SavageDesktop", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(detail) \(url.path)"])
    }

    func beginVideo(_ v: DesktopRequest, preview: Bool = false, light: Bool) {
        guard !isRunning, let mod = exportModule ?? player.activeMod else { return }
        let previewURL = temporary.appendingPathComponent("preview-\(UUID()).mov")
        #if os(Windows)
        guard let path = preview ? (try? WindowsFileOperations.fileSystemPath(previewURL)) : v[.path]?.string else { return }
        #else
        guard let path = preview ? previewURL.path : v[.path]?.string else { return }
        #endif
        var audio = exportOptions; audio.sampleRate = 48_000; audio.maximumSeconds = preview ? 5 : (v[.seconds]?.number ?? 600)
        let options = NoteRainVideoOptions(width: v[.width]?.integer ?? 1280, height: v[.height]?.integer ?? 720,
            framesPerSecond: v[.fps]?.integer ?? 30, lookaheadSeconds: v[.horizon]?.integer ?? 4,
            keyRange: 0...119, appearance: (v[.light]?.bool ?? light) ? .light : .dark,
            quality: v[.compact]?.bool == true ? .compact : .high, audio: audio)
        let owner = self
        #if os(Windows)
        let destination = WindowsFileOperations.url(filePath: path)
        #else
        let destination = URL(fileURLWithPath: path)
        #endif
        #if os(Linux) || os(Windows)
        guard let renderer = ProcessInfo.processInfo.environment["SAVAGE_VIDEO_RENDERER"] else {
            emit(.error, ["message": PresentationLanguage.current.text("Der Qt-Videoencoder ist nicht konfiguriert.", "The Qt video encoder is not configured.")])
            return
        }
        #if os(Windows)
        let rendererURL = WindowsFileOperations.url(filePath: renderer)
        #else
        let rendererURL = URL(fileURLWithPath: renderer)
        #endif
        #endif
        if preview { emit(.videoPreviewState, ["active": true]) }
        exportTask = Task { [weak self] in
            let worker = Task.detached {
                let progress: @Sendable (Double) -> Void = { value in
                    Task { @MainActor in owner.emit(.progress, ["value": value]) }
                }
                #if os(Linux) || os(Windows)
                return try LinuxNoteRainVideoRenderer.export(mod: mod, to: destination, options: options,
                    renderer: rendererURL, progress: progress)
                #else
                return try NoteRainVideoRenderer.export(mod: mod, to: destination, options: options, progress: progress)
                #endif
            }
            do {
                let report = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                self?.emit(preview ? .videoPreview : .complete, ["path": path, "report": desktopJSONObject(report)])
            } catch is CancellationError { self?.emit(.cancelled, [:]) }
            catch { self?.emit(.error, ["message": error.localizedDescription]) }
            if preview { self?.emit(.videoPreviewState, ["active": false]) }
            self?.exportTask = nil
        }
    }
    func beginBatch(items: [BatchWAVExportItem], path: String, settings: BatchWAVExportSettings) {
        guard !isRunning else { return }
        let owner = self
        exportTask = Task { [weak self] in
            let worker = Task.detached {
                #if os(Windows)
                let destination = WindowsFileOperations.url(filePath: path, isDirectory: true)
                #else
                let destination = URL(fileURLWithPath: path)
                #endif
                return try BatchWAVExporter.export(items: items, to: destination, settings: settings) { progress in
                    Task { @MainActor in owner.emit(.progress, ["value": progress.fraction, "title": progress.sourceName]) }
                }
            }
            do {
                let report = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                self?.emit(.complete, ["path": path, "report": desktopJSONObject(report)])
            } catch is CancellationError { self?.emit(.cancelled, [:]) }
            catch { self?.emit(.error, ["message": error.localizedDescription]) }
            self?.exportTask = nil
        }
    }
}
