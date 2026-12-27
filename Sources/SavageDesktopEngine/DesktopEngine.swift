import Foundation
import SavageModPlayerCore
#if os(Windows)
import ucrt
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif

@main
struct DesktopMain {
    static func main() async {
        guard let output = DesktopPipe() else { exit(2) }
        let engine = DesktopEngine(output: output)
        await engine.start()
        await DesktopPipe.receive { request in await engine.handle(request) }
        await engine.shutdown()
    }
}

@MainActor
private final class DesktopEngine {
    let player = ModPlayerCoordinator()
    private let output: DesktopPipe
    private let directory: URL
    private let temporary: URL
    private var entries: [PlaylistScanner.Entry] = []
    private var knownEntries: [String: PlaylistScanner.Entry] = [:]
    private var saved = SavedPlaylistDocument()
    private var committedSaved = SavedPlaylistDocument()
    private var overrides = TrackPlaybackSettingsDocument()
    private var markerDocument = SongMarkerDocument()
    private var markerStore: SongMarkerStore
    private var markerRevision: UInt64 = 0
    private var markerWritesInFlight = 0
    private var preferences: [String: Any] = [:]
    private var metadata: [String: ModuleMetadataRecord] = [:]
    private var inspectionModule: Mod?
    private var sampleExport: (token: UUID, mod: Mod, index: Int)?
    private var metadataIndex: ModuleMetadataIndex?
    private var indexTask: Task<Void, Never>?
    private var query = LibraryQuery()
    private var queue = TrackQueue()
    private var selection: [String]?
    private var resumeSource: String?
    private var currentID: String?
    private var recent: [PlaylistTrackReference] = []
    private var played = Set<String>()
    private var loadGeneration = UUID()
    private var loadTasks: [UUID: Task<Void, Never>] = [:]
    private var scanGeneration = UUID()
    private var scanTasks: [UUID: Task<Void, Never>] = [:]
    private var startupSuperseded = false
    private var isScanning = false
    private var moduleRevision = UUID()
    private var rowTimes: [RenderEngine.RowTime] = []
    private var endPulse = 0
    private var lastPlaybackError: String?
    private var lastPattern = -1
    private var lastPosition = -1
    private var lastVisualizerRevision: UUID?
    private var visualizerWasAnimating = false
    private var nextStateUpdate = ContinuousClock.now
    private var ticker: Task<Void, Never>?
    private lazy var exports = DesktopExports(player: player, temporary: temporary) { [weak self] event, fields in
        self?.emit(event, fields)
    }
    private let notePreview = DesktopNotePreview()
    private var writable = true
    private var libraryPreferences: LibraryPreferencesStore
    private var libraryDocument = LibraryPreferencesDocument()
    private var exchangeDocument: CollectionExchangeDocument?
    private var exchangeMapping: [UUID: PlaylistTrackReference] = [:]
    private var exchangeSkipped = Set<UUID>()
    private var exchangeResolutions: [CollectionExchangeConflictID: CollectionExchangeResolution] = [:]
    private var exchangeConflictIDs: [String: CollectionExchangeConflictID] = [:]
    private var exchangePreview: CollectionExchangeImportPreview?
    private var pendingCollections: [String] = []
    private var pendingAudio: (paths: [String], autoPlay: Bool)?

    private nonisolated static func fileURL(_ path: String, isDirectory: Bool = false) -> URL {
        #if os(Windows)
        WindowsFileOperations.url(filePath: path, isDirectory: isDirectory)
        #else
        URL(fileURLWithPath: path, isDirectory: isDirectory)
        #endif
    }

    init(output: DesktopPipe) {
        self.output = output
        #if os(Windows)
        let environment = ProcessInfo.processInfo.environment
        let base = environment["SAVAGE_DESKTOP_DATA"]
            ?? ((environment["LOCALAPPDATA"] ?? FileManager.default.homeDirectoryForCurrentUser.path)
                + "/SavageModPlayer")
        #else
        let base = ProcessInfo.processInfo.environment["SAVAGE_DESKTOP_DATA"]
            ?? ((ProcessInfo.processInfo.environment["XDG_DATA_HOME"]
                 ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share").path)
                + "/savage-mod-player")
        #endif
        directory = Self.fileURL(base, isDirectory: true)
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("savage-desktop-\(UUID())", isDirectory: true)
        markerStore = SongMarkerStore(fileURL: directory.appendingPathComponent("song-markers.json"))
        libraryPreferences = LibraryPreferencesStore(fileURL: directory.appendingPathComponent("library-preferences.json"))
    }

    func start() async {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            _ = try persistence().recover { before, after in try self.replacePreferences(before, after) }
            saved = try SavedPlaylistStore(fileURL: directory.appendingPathComponent("playlists.json")).load()
            committedSaved = saved
            overrides = try TrackPlaybackSettingsStore(fileURL: directory.appendingPathComponent("track-settings.json")).load()
            let snapshot = try await markerStore.snapshot()
            markerDocument = snapshot.document; markerRevision = snapshot.revision
            libraryDocument = try await libraryPreferences.snapshot().document
            played = libraryDocument.heardIDs
            let file = directory.appendingPathComponent("preferences.json")
            if FileManager.default.fileExists(atPath: file.path) {
                guard let loaded = try JSONSerialization.jsonObject(with: BoundedFileReader.read(file, maximumBytes: 1_048_576)) as? [String: Any] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                preferences = loaded
                if let data = loaded["recent"] {
                    recent = try JSONDecoder().decode([PlaylistTrackReference].self, from: JSONSerialization.data(withJSONObject: data))
                }
            }
            metadataIndex = ModuleMetadataIndex(cacheURL: directory.appendingPathComponent("metadata.json"))
            if let data = preferences["query"] as? [String: Any] {
                query = try JSONDecoder().decode(LibraryQuery.self, from: JSONSerialization.data(withJSONObject: data))
            }
            player.setVolume(Float(number("volume", default: 0.6)))
            player.visualizerFrameRate = number("visualizerHz", default: 60)
            applySound()
        } catch { writable = false; emit(.error, ["message": PresentationLanguage.current.text("Gespeicherte Daten sind geschützt: \(error.localizedDescription)", "Saved data is protected: \(error.localizedDescription)")]) }
        var ready: [String: Any] = ["preferences": preferences, "writable": writable, "protocolVersion": 2]
        #if os(Windows)
        ready["version"] = String(windowsBuildID.dropFirst("SavageModPlayer-Swift-".count).dropLast("-end".count))
        ready["capabilities"] = ["wasapi", "zip", "7z", "video"]
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.environment["SAVAGE_DESKTOP_TEST_SCAN_GATE"] != nil { ready["testScanGate"] = true }
        if ProcessInfo.processInfo.environment["SAVAGE_DESKTOP_TEST_LOAD_GATE"] != nil { ready["testLoadGate"] = true }
        #endif
        emit(.ready, ready)
        sendLibrary()
        ticker = Task { [weak self] in
            let clock = ContinuousClock()
            var deadline = clock.now
            while !Task.isCancelled {
                guard let self else { return }
                tick()
                let animated = player.isPlaying && !player.isPaused
                    && (player.visualizersVisible || notePreview.visible)
                let rate = min(60, max(1, player.visualizerFrameRate))
                let interval = animated ? 1 / rate : 0.2
                deadline += .seconds(interval)
                if deadline < clock.now { deadline = clock.now + .seconds(interval) }
                do { try await clock.sleep(until: deadline) } catch { return }
            }
        }
        if let folder = preferences["autoplayFolder"] as? String, !folder.isEmpty {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !startupSuperseded else { return }
                await open([folder], autoPlay: true, restoreLast: true)
            }
        }
    }

    func shutdown() async {
        startupSuperseded = true
        cancelPendingLoads()
        scanGeneration = UUID()
        ticker?.cancel()
        notePreview.cancel()
        indexTask?.cancel()
        exports.cancel()
        let pendingWork = Array(scanTasks.values) + Array(loadTasks.values)
        for task in pendingWork { task.cancel() }
        player.stop()
        for task in pendingWork { await task.value }
        await exports.finish()
        try? FileManager.default.removeItem(at: temporary)
    }

    func handle(_ request: DesktopRequest) async {
        let v = request
        let command = request.command
        defer {
            // Auch bei abgelehnten Aufträgen den vorgemerkten GUI-Zustand auflösen.
            if [.export, .batchExport, .videoExport, .videoPreview, .prepareExport].contains(command),
               !exports.isRunning { exports.reportState() }
        }
        let index = v[.index]?.integer ?? 0
        let value = v[.value]?.number ?? 0
        let text = v[.text]?.string ?? ""
        do {
            switch command {
            case .open: startupSuperseded = true; await open(v[.paths]?.strings ?? [], autoPlay: v[.autoPlay]?.bool ?? true)
            case .load: cancelPendingLoads(); try beginLoad(id: text, play: true, command: request.commandName)
            case .recentLoad:
                cancelPendingLoads()
                guard let reference = recent.first(where: { $0.id == text }) else { return }
                if knownEntries[text] != nil {
                    try beginLoad(id: text, play: true, command: request.commandName)
                } else {
                    startScan { generation, folder in
                        let result = await Self.runOnWorker {
                            SavedPlaylistResolver.resolve([reference], tempDir: folder) { Task.isCancelled }
                        }
                        guard self.scanGeneration == generation else { return false }
                        self.finishScanning()
                        self.remember(result.entries)
                        do { try self.beginLoad(id: text, play: true, command: request.commandName) }
                        catch { self.emitLoadError(error, command: request.commandName) }
                        return !result.entries.isEmpty
                    }
                }
            case .play:
                cancelPendingLoads()
                player.sleepTimer.prepareForManualPlayback()
                if player.isPaused { player.resume() }
                else if player.isPlaying { player.pause() }
                else { player.play() }
                await markHeardIfPlaying(); sendLibrary()
            case .stop: cancelPendingLoads(); player.sleepTimer.cancel(); player.stop(); player.seek(toPosition: 0)
            case .resume:
                cancelPendingLoads()
                player.sleepTimer.prepareForManualPlayback()
                if player.isPaused { player.resume() } else if !player.isPlaying { player.play() }
                await markHeardIfPlaying(); sendLibrary()
            case .pause: cancelPendingLoads(); if player.isPlaying && !player.isPaused { player.pause() }
            case .next, .previous:
                cancelPendingLoads()
                try adjacent(backwards: command == .previous, command: request.commandName)
            case .seek:
                if let row = v[.row]?.integer { player.seek(toPosition: index, row: row) }
                else { player.seek(toPosition: index) }
            case .seekTime:
                guard v[.revision]?.string == moduleRevision.uuidString,
                      let target = rowTimes.last(where: { $0.seconds <= max(0, value) }) else { return }
                player.seek(to: target)
            case .seekSeconds: player.seek(bySeconds: value)
            case .bpm: player.bpm = max(32, min(300, index))
            case .speed: player.speed = max(1, min(31, index))
            case .mute: player.toggleMute(channelIndex: index)
            case .solo: player.toggleSolo(channelIndex: index)
            case .volume: preferences["volume"] = min(1, max(0, value)); player.setVolume(Float(value)); try savePreferences(); emit(.preferences, preferences)
            case .defaultOption:
                guard ["palClock", "stereoSeparation", "useInterpolation", "ledFilterActive"].contains(text) else { return }
                try requireWritable(); preferences[text] = v[.setting]?.foundationValue
                applySound(); try savePreferences(); emit(.preferences, preferences)
            case .option:
                guard ["theme", "loop", "shuffle", "palClock", "stereoSeparation", "useInterpolation", "ledFilterActive", "visualizerHz", "autoplayFolder", "zoom", "sidebarWidth", "recentHeight", "sleepTimerMinutes", "noteRainHorizon", "noteRainZoomToSong"].contains(text) else { return }
                if ["palClock", "stereoSeparation", "useInterpolation", "ledFilterActive"].contains(text),
                   let currentID, var settings = overrides.tracks[currentID],
                   let encoded = desktopJSONObject(settings) as? [String: Any], encoded[text] != nil {
                    var changed = encoded; changed[text] = v[.setting]?.foundationValue
                    settings = try JSONDecoder().decode(TrackPlaybackOverrides.self, from: JSONSerialization.data(withJSONObject: changed))
                    var next = overrides; next.tracks[currentID] = settings
                    try requireWritable()
                    try TrackPlaybackSettingsStore(fileURL: directory.appendingPathComponent("track-settings.json")).save(next)
                    overrides = next; sendDetails()
                } else { preferences[text] = v[.setting]?.foundationValue }
                player.visualizerFrameRate = number("visualizerHz", default: 60)
                applySound(); try savePreferences()
                emit(.preferences, preferences)
            case .compact:
                player.visualizersVisible = !(v[.enabled]?.bool ?? false)
                if !player.visualizersVisible { emit(DesktopVisualizerEvent()) }
            case .indexCancel: indexTask?.cancel()
            case .indexRefresh: refreshIndex(generation: scanGeneration)
            case .favorite:
                try requireWritable()
                if saved.favoriteIDs.contains(text) { saved.favoriteIDs.remove(text) } else { saved.favoriteIDs.insert(text) }
                try savePlaylists(); sendLibrary()
            case .markUnheard:
                try requireWritable()
                libraryDocument = try await libraryPreferences.markHeard(text, heard: false).document
                played.remove(text); sendLibrary()
            case .query:
                query = try v.decode(LibraryQuery.self, field: .query)
                preferences["query"] = desktopJSONObject(query); try savePreferences(); sendLibrary()
            case .selection:
                selection = v[.ids]?.strings; sendLibrary()
                if let first = selection?.first {
                    cancelPendingLoads()
                    try beginLoad(id: first, play: true, command: request.commandName)
                }
            case .clear: cancelPendingLoads(); player.stop(); entries = []; selection = nil; resumeSource = nil; sendLibrary()
            case .demo:
                cancelPendingLoads()
                let demo = ModParser.generateDemoMod()
                let timeline = RenderEngine.timeline(of: demo)
                rowTimes = timeline.rows
                player.sleepTimer.prepareForManualPlayback()
                player.setMod(demo, precomputedDuration: timeline.duration)
                currentID = nil; moduleRevision = UUID(); lastPattern = -1; lastPosition = -1
                applySound(); player.play(); sendDetails(); sendLibrary()
            case .enqueue:
                if let entry = entries.first(where: { $0.source.id == text }) { queue.enqueue(entry.reference, next: v[.next]?.bool ?? false) }
                sendLibrary()
            case .queueRemove: if let id = UUID(uuidString: text) { queue.remove(id: id) }; sendLibrary()
            case .queueMove: if let id = UUID(uuidString: text) { queue.move(id: id, by: index) }; sendLibrary()
            case .queueClear: queue.removeAll(); sendLibrary()
            case .playlistSave:
                try requireWritable()
                let ids = v[.ids]?.strings ?? visibleIDs()
                let tracks = ids.compactMap { id in entries.first { $0.source.id == id }?.reference }
                saved.playlists.append(SavedPlaylist(name: text, tracks: tracks)); try savePlaylists(); sendLibrary()
            case .playlistRename:
                try requireWritable()
                if let id = v[.playlist]?.string, let i = saved.playlists.firstIndex(where: { $0.id.uuidString == id }) {
                    saved.playlists[i].name = text; try savePlaylists(); sendLibrary()
                }
            case .playlistDelete:
                try requireWritable(); saved.playlists.removeAll { $0.id.uuidString == text }; try savePlaylists(); sendLibrary()
            case .playlistMove:
                try requireWritable()
                if let i = saved.playlists.firstIndex(where: { $0.id.uuidString == text }), saved.playlists.indices.contains(i + index) {
                    saved.playlists.swapAt(i, i + index); try savePlaylists(); sendLibrary()
                }
            case .playlistTrackRemove, .playlistTrackMove:
                try requireWritable()
                if let id = v[.playlist]?.string, let i = saved.playlists.firstIndex(where: { $0.id.uuidString == id }),
                   let j = saved.playlists[i].tracks.firstIndex(where: { $0.id == text }) {
                    if command == .playlistTrackRemove { saved.playlists[i].tracks.remove(at: j) }
                    else if saved.playlists[i].tracks.indices.contains(j + index) { saved.playlists[i].tracks.swapAt(j, j + index) }
                    try savePlaylists(); sendLibrary()
                }
            case .playlistAdd:
                try requireWritable()
                if let id = v[.playlist]?.string, let i = saved.playlists.firstIndex(where: { $0.id.uuidString == id }),
                   let entry = entries.first(where: { $0.source.id == text }) {
                    if !saved.playlists[i].tracks.contains(where: { $0.id == entry.source.id }) { saved.playlists[i].tracks.append(entry.reference) }
                    try savePlaylists(); sendLibrary()
                }
            case .playlistOpen:
                cancelPendingLoads()
                if let playlist = saved.playlists.first(where: { $0.id.uuidString == text }) {
                    startScan { generation, folder in
                        let result = await Self.runOnWorker {
                            SavedPlaylistResolver.resolve(playlist.tracks, tempDir: folder) { Task.isCancelled }
                        }
                        guard self.scanGeneration == generation else { return false }
                        self.finishScanning()
                        self.entries = result.entries
                        self.selection = nil
                        self.remember(result.entries)
                        self.sendLibrary()
                        self.refreshIndex(generation: generation)
                        if !result.missing.isEmpty || !result.limited.isEmpty {
                            self.emit(.notice, ["message": PresentationLanguage.current.text("\(result.missing.count) fehlende und \(result.limited.count) begrenzte Quellen.", "\(result.missing.count) missing sources and \(result.limited.count) sources blocked by limits.")])
                        }
                        return !result.entries.isEmpty
                    }
                }
            case .preview:
                player.sleepTimer.prepareForManualPlayback()
                if v[.snapshot]?.bool == true, let mod = inspectionModule { player.previewInstrument(mod: mod, index: index) }
                else { player.previewInstrument(index: index) }
            case .stopPreview: player.stopPreview()
            case .inspect: inspectionModule = player.activeMod; try sendInspection()
            case .instrument: sendInstrument(index)
            case .sample: try sendSample(id: text, zoom: max(1, index), position: value, focus: v[.focus]?.string)
            case .prepareSampleExport:
                guard let mod = player.activeMod, v[.revision]?.string == moduleRevision.uuidString,
                      let selection = mod.previewSelection(instrumentIndex: index) else { throw CocoaError(.fileReadNoSuchFile) }
                let token = UUID(); sampleExport = (token, mod, index)
                emit(.sampleExportPrepared, ["token": token.uuidString, "name": selection.sample.name.isEmpty ? "sample_\(index)" : selection.sample.name])
            case .sampleExportCancel: sampleExport = nil
            case .sampleExport:
                if let path = v[.path]?.string {
                    let captured: (Mod, Int)
                    if let token = v[.token]?.string {
                        guard let snapshot = sampleExport, snapshot.token.uuidString == token else { throw CocoaError(.fileReadNoSuchFile) }
                        captured = (snapshot.mod, snapshot.index)
                    } else if let mod = player.activeMod { captured = (mod, index) }
                    else { return }
                    defer { sampleExport = nil }
                    let destination = Self.fileURL(path)
                    let expected = try DesktopExports.wavStamp(destination, overwrite: v[.overwrite]?.bool ?? false)
                    let staging = destination.deletingLastPathComponent().appendingPathComponent(".savage-sample-\(UUID()).wav")
                    #if os(Windows)
                    defer { try? WindowsFileOperations.removeFile(at: staging) }
                    #else
                    defer { try? FileManager.default.removeItem(at: staging) }
                    #endif
                    try player.exportInstrumentToWav(mod: captured.0, index: captured.1, destinationURL: staging)
                    try DesktopExports.publishWAV(staging, to: destination, replacing: expected)
                    emit(.complete, ["path": path])
                }
            case .timer:
                if index > 0 {
                    if player.sleepTimer.start(minutes: index), writable {
                        preferences["sleepTimerMinutes"] = index
                        try savePreferences(); emit(.preferences, preferences)
                    }
                } else { player.sleepTimer.cancel() }
            case .timerExtend: player.sleepTimer.extend()
            case .markerAdd, .markerRename, .markerDelete: try await editMarker(v)
            case .section:
                if let a = v[.start]?.object, let b = v[.end]?.object {
                    let start = SongAddress(position: a["position"]?.integer ?? 0, row: a["row"]?.integer ?? 0)
                    let end = SongAddress(position: b["position"]?.integer ?? 0, row: b["row"]?.integer ?? 0)
                    if let section = SongSection(start: start, end: end) {
                        player.sleepTimer.prepareForManualPlayback(); player.startSectionLoop(section)
                    }
                }
            case .sectionCancel: player.cancelSectionLoop()
            case .trackSettings:
                try requireWritable()
                if let currentID {
                    let settings = try v.decode(TrackPlaybackOverrides.self, field: .settings)
                    var next = overrides
                    next.tracks[currentID] = settings.isEmpty ? nil : settings
                    try TrackPlaybackSettingsStore(fileURL: directory.appendingPathComponent("track-settings.json")).save(next)
                    overrides = next
                    applySound(); sendDetails()
                }
            case .notes: notePreview.visible = v[.enabled]?.bool ?? false
            case .prepareExport:
                exports.capturePlayback()
                if v[.video]?.bool == true { exports.beginVideo(.init(.videoPreview), preview: true, light: lightTheme) }
            case .export:
                exports.beginWAV(v)
            case .videoExport:
                exports.beginVideo(v, light: lightTheme)
            case .videoPreview:
                exports.beginVideo(v, preview: true, light: lightTheme)
            case .batchExport:
                beginBatchExport(v)
            case .collectionExport:
                if let path = v[.path]?.string {
                    let snapshot = collectionSnapshot()
                    let sources = try collectionSources(snapshot)
                    let document = try CollectionExchangeExporter.makeDocument(from: snapshot, sources: sources)
                    let encoded = try CollectionExchangeCodec.encode(document)
                    #if os(Windows)
                    try WindowsFileOperations.createExclusive(encoded, at: Self.fileURL(path))
                    #else
                    try encoded.write(to: Self.fileURL(path), options: .withoutOverwriting)
                    #endif
                    emit(.complete, ["path": path])
                }
            case .collectionImport:
                if let path = v[.path]?.string {
                    if exchangeDocument != nil { pendingCollections.append(path); return }
                    exchangeDocument = try CollectionExchangeCodec.load(from: Self.fileURL(path))
                    exchangeMapping = [:]; exchangeSkipped = []; exchangeResolutions = [:]
                    if let document = exchangeDocument {
                        let sources = try collectionSources(collectionSnapshot())
                        for (id, match) in try CollectionExchangeMatcher.match(document, against: sources) {
                            if case .matched(let sourceID) = match { exchangeMapping[id] = sources.first { $0.reference.id == sourceID }?.reference }
                        }
                    }
                    try sendExchangePreview()
                }
            case .collectionMap:
                if let id = (v[.track]?.string).flatMap(UUID.init(uuidString:)) {
                    exchangeMapping[id] = entries.first { $0.source.id == text }?.reference
                    if text == "__skip__" { exchangeSkipped.insert(id) } else { exchangeSkipped.remove(id) }
                    try sendExchangePreview()
                }
            case .collectionResolve:
                if let id = exchangeConflictIDs[text], let choice = v[.choice]?.string,
                   let resolution = CollectionExchangeResolution(rawValue: choice) {
                    exchangeResolutions[id] = resolution; try sendExchangePreview()
                }
            case .collectionApply: try await applyExchange(); await advancePendingCollection()
            case .collectionCancel: exchangeDocument = nil; exchangePreview = nil; await advancePendingCollection()
            case .filterSave:
                try requireWritable()
                let current = query
                let snapshot = try await libraryPreferences.update { document in
                    document.savedFilters.append(SavedLibraryFilter(name: text, query: current))
                }
                libraryDocument = snapshot.document; sendLibrary()
            case .filterDelete:
                try requireWritable()
                let snapshot = try await libraryPreferences.update { $0.savedFilters.removeAll { $0.id.uuidString == text } }
                libraryDocument = snapshot.document; sendLibrary()
            case .filterOpen:
                if let filter = libraryDocument.savedFilters.first(where: { $0.id.uuidString == text }) {
                    query = filter.query; preferences["query"] = desktopJSONObject(query); try savePreferences(); sendLibrary()
                }
            case .exportCancel: exports.cancel()
            case .checkRestart: emit(.restartStatus, ["allowed": !exports.isRunning])
            case .quit: await shutdown(); exit(0)
            case nil: emit(.error, ["message": PresentationLanguage.current.text("Unbekannter Desktop-Auftrag: \(request.commandName)", "Unknown desktop command: \(request.commandName)")])
            }
        } catch { emit(.error, ["message": error.localizedDescription, "command": request.commandName]) }
    }

    private func number(_ key: String, default value: Double) -> Double { preferences[key] as? Double ?? value }
    private func flag(_ key: String, default value: Bool) -> Bool { preferences[key] as? Bool ?? value }
    private func requireWritable() throws { if !writable { throw CocoaError(.fileWriteNoPermission) } }
    private func savePreferences() throws {
        try requireWritable()
        let data = try JSONSerialization.data(withJSONObject: preferences, options: [.sortedKeys])
        try data.write(to: directory.appendingPathComponent("preferences.json"), options: .atomic)
    }
    private func savePlaylists() throws {
        do {
            try SavedPlaylistStore(fileURL: directory.appendingPathComponent("playlists.json")).save(saved)
            committedSaved = saved
        } catch { saved = committedSaved; throw error }
    }
    private func cancelTrackLoad() {
        loadTasks[loadGeneration]?.cancel()
        loadGeneration = UUID()
    }

    private func cancelPendingLoads() {
        cancelTrackLoad()
        if isScanning {
            scanTasks[scanGeneration]?.cancel()
            scanGeneration = UUID()
            finishScanning()
        }
    }

    private func startScan(_ operation: @escaping @MainActor (UUID, URL) async -> Bool) {
        scanTasks[scanGeneration]?.cancel()
        let generation = UUID()
        let folder = temporary.appendingPathComponent(generation.uuidString, isDirectory: true)
        scanGeneration = generation
        isScanning = true
        emit(.loading, ["active": true])
        scanTasks[generation] = Task {
            defer { scanTasks[generation] = nil }
            guard await operation(generation, folder) else {
                try? FileManager.default.removeItem(at: folder)
                return
            }
        }
    }

    private nonisolated static func runOnWorker<Result: Sendable>(
        _ operation: @escaping @Sendable () async -> Result
    ) async -> Result {
        let worker = Task.detached(operation: operation)
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
    private func finishScanning() {
        isScanning = false
        emit(.loading, ["active": false])
    }
    private var defaults: PlaybackOptions {
        .init(palClock: flag("palClock", default: true), stereoSeparation: number("stereoSeparation", default: 0.8),
              useInterpolation: flag("useInterpolation", default: true), ledFilterActive: flag("ledFilterActive", default: false))
    }
    private func applySound() {
        let options = (currentID.flatMap { overrides.tracks[$0] } ?? .init()).resolved(defaults: defaults, format: player.activeMod?.format)
        if player.palClock != options.palClock { player.palClock = options.palClock }
        if player.stereoSeparation != Float(options.stereoSeparation) { player.stereoSeparation = Float(options.stereoSeparation) }
        if player.useInterpolation != options.useInterpolation { player.useInterpolation = options.useInterpolation }
        if player.ledFilterActive != options.ledFilterActive { player.ledFilterActive = options.ledFilterActive }
    }
    private func open(_ paths: [String], autoPlay: Bool, restoreLast: Bool = false) async {
        let collections = paths.filter { Self.fileURL($0).pathExtension.lowercased() == "savagecollection" }
        pendingCollections += collections
        let audioPaths = paths.filter { !collections.contains($0) }
        if exchangeDocument != nil {
            if !audioPaths.isEmpty { pendingAudio = (audioPaths, autoPlay) }
            return
        }
        if audioPaths.isEmpty { await advancePendingCollection(); return }
        indexTask?.cancel()
        cancelTrackLoad()
        let urls = audioPaths.map { Self.fileURL(($0 as NSString).expandingTildeInPath) }
        startScan { generation, folder in
            await self.completeOpen(urls, generation: generation, folder: folder, autoPlay: autoPlay, restoreLast: restoreLast)
        }
    }
    private func completeOpen(_ urls: [URL], generation: UUID, folder: URL, autoPlay: Bool, restoreLast: Bool) async -> Bool {
        guard scanGeneration == generation else { return false }
        #if DEBUG
        let gate = ProcessInfo.processInfo.environment["SAVAGE_DESKTOP_TEST_SCAN_GATE"].map { URL(fileURLWithPath: $0) }
            .flatMap { urls == [$0.appendingPathComponent("source.mod")] ? $0 : nil }
        defer { if gate != nil { emit(.testScanReturned, [:]) } }
        #endif
        let found = await Self.runOnWorker {
            let result = PlaylistScanner.collectEntries(from: urls, tempDir: folder) { Task.isCancelled }
            #if DEBUG
            // Das fertige Ergebnis im Worker halten, bis die Prozessprüfung es freigibt.
            if let gate, !Task.isCancelled {
                await self.emit(.testScanWaiting, ["folder": folder.path])
                await Self.waitForTestGate(gate)
            }
            #endif
            return result
        }
        guard !Task.isCancelled, scanGeneration == generation else { return false }
        entries = found; remember(found); selection = nil; sendLibrary()
        if writable {
            do { libraryDocument = try await libraryPreferences.registerSources(Dictionary(found.map { ($0.source.id, Date()) }, uniquingKeysWith: { first, _ in first })).document }
            catch { emit(.error, ["message": error.localizedDescription]) }
        }
        guard scanGeneration == generation else { return !found.isEmpty }
        finishScanning()
        let initial = restoreLast ? found.first { $0.source.id == preferences["lastPlayedSourceID"] as? String } ?? found.first : found.first
        if let first = initial {
            do { try beginLoad(id: first.source.id, play: autoPlay) }
            catch { emitLoadError(error, command: nil) }
        } else { emit(.notice, ["message": PresentationLanguage.current.text("Keine unterstützten Tracker-Dateien gefunden.", "No supported tracker files found.")]) }
        refreshIndex(generation: generation)
        await advancePendingCollection()
        return !found.isEmpty
    }
    private func advancePendingCollection() async {
        guard exchangeDocument == nil else { return }
        if let pending = pendingAudio {
            pendingAudio = nil
            await open(pending.paths, autoPlay: pending.autoPlay)
            return
        }
        while exchangeDocument == nil, !pendingCollections.isEmpty {
            let path = pendingCollections.removeFirst()
            await handle(DesktopRequest(.collectionImport, [.path: .string(path)]))
        }
    }
    private func refreshIndex(generation: UUID) {
        indexTask?.cancel()
        if let metadataIndex {
            let inputs = entries.map { ModuleMetadataInput(id: $0.source.id, url: $0.url) }
            emit(.indexing, ["active": true, "completed": 0, "total": inputs.count])
            let owner = self
            indexTask = Task { [weak self] in
                let result = await metadataIndex.refresh(inputs, progress: { progress in
                    guard progress.completed.isMultiple(of: 16) || progress.completed == progress.total else { return }
                    Task { @MainActor in
                        guard owner.scanGeneration == generation else { return }
                        owner.emit(.indexing, ["active": true, "completed": progress.completed, "total": progress.total])
                    }
                })
                guard let self, scanGeneration == generation else { return }
                metadata = result.records
                emit(.indexing, ["active": false, "completed": result.records.count, "total": inputs.count, "cancelled": result.wasCancelled, "warnings": result.warnings.map(\.rawValue)])
                indexTask = nil; sendLibrary()
            }
        }
    }
    private func beginLoad(id: String, play: Bool, paused: Bool = false, manual: Bool = true,
                      command: String? = nil, onLoad: (@MainActor () -> Void)? = nil) throws {
        guard let entry = knownEntries[id] ?? entries.first(where: { $0.source.id == id }) else { throw CocoaError(.fileReadNoSuchFile) }
        cancelTrackLoad()
        let generation = loadGeneration
        #if DEBUG
        let gate = ProcessInfo.processInfo.environment["SAVAGE_DESKTOP_TEST_LOAD_GATE"].map { URL(fileURLWithPath: $0) }
            .flatMap { entry.source.location == $0.appendingPathComponent("load.mod") ? $0 : nil }
        #endif
        // Die FIFO-Schleife registriert den Auftrag synchron und bleibt beim Parsen frei.
        loadTasks[generation] = Task {
            defer { loadTasks[generation] = nil }
            #if DEBUG
            defer { if gate != nil { emit(.testLoadReturned, [:]) } }
            #endif
            let result: Result<(mod: Mod, timeline: (duration: Double, rows: [RenderEngine.RowTime])), Error> = await Self.runOnWorker {
                let parsed = Result {
                    try Task.checkCancellation()
                    let mod = try ModuleLoader.parse(data: BoundedFileReader.read(entry.url, maximumBytes: ModuleMetadataIndex.maximumFileBytes))
                    try Task.checkCancellation()
                    return (mod: mod, timeline: RenderEngine.timeline(of: mod))
                }
                #if DEBUG
                if let gate, !Task.isCancelled {
                    await self.emit(.testLoadWaiting, [:])
                    await Self.waitForTestGate(gate)
                }
                #endif
                return parsed
            }
            guard loadGeneration == generation, !Task.isCancelled else { return }
            switch result {
            case .success(let loaded):
                onLoad?()
                await applyLoadedTrack(loaded, id: id, entry: entry, play: play, paused: paused, manual: manual)
            case .failure(let error):
                emitLoadError(error, command: command)
            }
        }
    }

    private func emitLoadError(_ error: Error, command: String?) {
        var fields = ["message": error.localizedDescription]
        if let command { fields["command"] = command }
        emit(.error, fields)
    }

    #if DEBUG
    private nonisolated static func waitForTestGate(_ gate: URL) async {
        let deadline = ContinuousClock.now + .seconds(15)
        while !FileManager.default.fileExists(atPath: gate.appendingPathComponent("release").path),
              ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { break }
        }
    }
    #endif

    private func applyLoadedTrack(_ loaded: (mod: Mod, timeline: (duration: Double, rows: [RenderEngine.RowTime])), id: String, entry: PlaylistScanner.Entry,
                                  play: Bool, paused: Bool, manual: Bool) async {
        rowTimes = loaded.timeline.rows
        player.setMod(loaded.mod, fallbackName: entry.displayName, precomputedDuration: loaded.timeline.duration)
        moduleRevision = UUID()
        endPulse = player.songEndPulse
        currentID = id; applySound()
        recent.removeAll { $0.id == id }; recent.insert(entry.reference, at: 0)
        recent = Array(recent.prefix(20))
        if writable {
            do {
                preferences["recent"] = desktopJSONObject(recent)
                preferences["lastPlayedSourceID"] = id
                try savePreferences()
            } catch { emit(.notice, ["message": PresentationLanguage.current.text("Der Titel wurde geladen; sein Verlauf konnte nicht gespeichert werden: \(error.localizedDescription)", "The track was loaded, but its history could not be saved: \(error.localizedDescription)")]) }
        }
        if play {
            if manual { player.sleepTimer.prepareForManualPlayback() }
            if player.sleepTimer.allowsPlayback() { player.play(); if paused { player.pause() } }
        }
        lastPosition = -1; lastPattern = -1
        sendDetails()
        await markHeardIfPlaying()
        sendLibrary()
    }
    private func markHeardIfPlaying() async {
        guard player.isPlaying, !player.isPaused, let id = currentID, !played.contains(id) else { return }
        played.insert(id)
        if writable {
            do { libraryDocument = try await libraryPreferences.markHeard(id).document }
            catch { played.remove(id); emit(.notice, ["message": PresentationLanguage.current.text("Der Hörstatus konnte nicht gespeichert werden.", "Could not save the listening status.")]) }
        }
    }
    private func adjacent(backwards: Bool, automatic: Bool = false, command: String? = nil) throws {
        if automatic && (!player.sleepTimer.allowsPlayback() || loadTasks[loadGeneration] != nil || isScanning) { return }
        let shouldPlay = player.isPlaying
        let wasPaused = player.isPaused
        if !backwards, let next = queue.items.first {
            let origin = currentID
            try beginLoad(id: next.track.id, play: shouldPlay, paused: wasPaused, manual: !automatic, command: command) {
                if self.resumeSource == nil { self.resumeSource = origin }
                self.queue.remove(id: next.id)
            }
            return
        }
        let indices = Dictionary(entries.enumerated().map { ($0.element.source.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let eligible = selection?.compactMap { indices[$0] } ?? Array(entries.indices)
        if backwards, let anchor = resumeSource, knownEntries[anchor] != nil {
            try beginLoad(id: anchor, play: shouldPlay, paused: wasPaused, manual: !automatic, command: command) {
                self.resumeSource = nil
            }
            return
        }
        let anchor = resumeSource ?? currentID
        let current = entries.firstIndex { $0.source.id == anchor } ?? -1
        if let next = PlaylistNavigation.adjacentIndex(current: current, eligible: eligible, backwards: backwards,
                    wrap: (preferences["loop"] as? String ?? "playlist") == "playlist", shuffle: flag("shuffle", default: false)) {
            try beginLoad(id: entries[next].source.id, play: shouldPlay, paused: wasPaused, manual: !automatic, command: command) {
                self.resumeSource = nil
            }
        } else { player.stop() }
    }
    private func remember(_ values: [PlaylistScanner.Entry]) {
        for entry in values { knownEntries[entry.source.id] = entry }
    }
    private func visibleIDs() -> [String] {
        let items = entries.map { entry in
            LibraryQueryItem(id: entry.source.id, displayName: entry.displayName,
                folderPath: entry.folderPath.joined(separator: "/"), metadata: metadata[entry.source.id]?.metadata,
                addedAt: libraryDocument.firstSeenAt[entry.source.id],
                isFavorite: saved.favoriteIDs.contains(entry.source.id), wasPlayed: played.contains(entry.source.id))
        }
        return (try? query.selectIDs(from: items)) ?? []
    }
    private func sendLibrary() {
        let visible = visibleIDs()
        emit(DesktopLibraryEvents.Begin(currentID: currentID ?? "", selection: selection ?? [],
            playlists: saved.playlists, recent: recent.map { .init(id: $0.id, name: $0.displayName) },
            query: query, savedFilters: libraryDocument.savedFilters, queue: queue.items.map {
                .init(id: $0.id.uuidString, sourceID: $0.track.id, name: $0.track.displayName)
            }))
        for first in stride(from: 0, to: entries.count, by: 128) {
            let batch = entries[first..<min(entries.count, first + 128)].map { entry in
                let id = entry.source.id
                return DesktopLibraryEvents.Track(id: id, name: entry.displayName, folders: entry.folderPath,
                    favorite: saved.favoriteIDs.contains(id), heard: played.contains(id), metadata: metadata[id])
            }
            emit(DesktopLibraryEvents.Tracks(tracks: batch))
        }
        for first in stride(from: 0, to: visible.count, by: 128) {
            emit(DesktopLibraryEvents.Visible(ids: Array(visible[first..<min(visible.count, first + 128)])))
        }
        emit(DesktopLibraryEvents.End())
    }
    private func sendDetails() {
        guard let mod = player.activeMod else { return }
        emit(.module, ["title": player.trackName, "format": mod.format.rawValue,
            "sourceID": currentID ?? "", "revision": moduleRevision.uuidString,
            "fileURL": currentID.flatMap { knownEntries[$0]?.source.location.absoluteString } ?? "",
            "channels": mod.channelCount, "usedChannels": mod.usedChannelCount, "displayChannels": mod.displayChannelIndices,
            "songKeyRange": songKeyRange(mod), "rowCounts": SongPositionLayout(module: mod).rowCounts,
            "orders": Array(mod.patternTable.prefix(mod.length)), "patterns": mod.patterns.count,
            "instruments": mod.instruments.enumerated().compactMap { i, instrument -> [String: Any]? in
                guard i > 0, let instrument else { return nil }
                let sample = mod.previewSelection(instrumentIndex: i)?.sample
                return ["index": i, "name": instrument.name, "samples": instrument.samples.count,
                    "playable": mod.playableInstrumentIndices.contains(i), "frames": sample?.pcm.count ?? 0,
                    "volume": sample?.volume ?? 0, "finetune": sample?.finetune ?? 0, "looped": sample?.isLooped ?? false]
            }, "warnings": mod.compatibilityWarnings, "amigaClock": PlaybackOptions.supportsAmigaClock(mod.format),
            "trackSettings": desktopJSONObject(currentID.flatMap { overrides.tracks[$0] } ?? TrackPlaybackOverrides()),
            "markers": desktopJSONObject(markerDocument.markers.filter { $0.sourceID == currentID })])
    }
    private func tick() {
        if let error = player.playbackError, error != lastPlaybackError {
            emit(.error, ["message": PresentationLanguage.current.text("Die Audioausgabe konnte nicht gestartet werden: \(error)", "Could not start audio output: \(error)")])
        }
        lastPlaybackError = player.playbackError
        if player.songEndPulse != endPulse {
            endPulse = player.songEndPulse
            if player.isPlaying && !player.isPaused && player.sleepTimer.allowsPlayback() {
                let loop = preferences["loop"] as? String ?? "playlist"
                if loop == "track" { player.resetElapsedToLoopStart() }
                else if loop == "none" { player.stop() }
                else { try? adjacent(backwards: false, automatic: true) }
            }
        }
        let visualizer = player.visualizerState
        let animating = player.isPlaying && !player.isPaused
        if player.visualizersVisible && (animating || visualizerWasAnimating || lastVisualizerRevision != moduleRevision) {
            emit(DesktopVisualizerEvent(vu: visualizer.vuLevels,
                waves: visualizer.channelWaveforms, master: visualizer.masterSamples))
            lastVisualizerRevision = moduleRevision
        }
        visualizerWasAnimating = animating && player.visualizersVisible
        // Tracker/Transport brauchen keine 60 vollständigen Zustandsmeldungen
        // pro Sekunde. Die Bilddaten invalidieren nur ihre eigenen QML-Views.
        if ContinuousClock.now >= nextStateUpdate {
            nextStateUpdate = .now + .milliseconds(50)
            emit(DesktopPlaybackEvent(player, markerSaving: markerWritesInFlight > 0))
        }
        if let mod = player.activeMod, mod.patternTable.indices.contains(player.currentPosition) {
            let pattern = mod.patternTable[player.currentPosition]
            if pattern != lastPattern || player.currentPosition != lastPosition, mod.patterns.indices.contains(pattern) {
                lastPattern = pattern; lastPosition = player.currentPosition
                emit(.pattern, ["index": pattern, "position": player.currentPosition,
                    "rows": mod.patterns[pattern].rows.map { row in row.notes.map { note in
                        let text = TrackerNoteText(note)
                        return ["noteText": text.note, "instrumentText": text.instrument, "volumeText": text.volume, "effectText": text.effect, "key": note.key, "period": note.period, "instrument": note.instrument,
                         "effect": note.effectId, "hasEffect": note.hasEffect, "data": note.effectData, "volume": note.volume, "volCmd": note.volCmd] as [String: Any]
                    } }])
            }
        }
        if notePreview.visible {
            let trackLoop = (preferences["loop"] as? String) == "track"
            emit(notePreview.update(source: player.notePreviewSource, loopingTrack: trackLoop))
        }
    }
    private func songKeyRange(_ mod: Mod) -> [Int] {
        var low = 120, high = -1
        func include(_ key: Int) { if (0..<120).contains(key) { low = min(low, key); high = max(high, key) } }
        for index in Set(mod.patternTable) where mod.patterns.indices.contains(index) {
            for row in mod.patterns[index].rows {
                for note in row.notes {
                    let key = note.period > 0 ? Int((36 + 12 * log2(428.0 / Double(note.period))).rounded()) : note.key
                    include(key)
                    if mod.format == .it, mod.instruments.indices.contains(note.instrument),
                       let mapping = mod.instruments[note.instrument]?.noteSampleMapping,
                       let entry = mapping.entry(forSourceNote: key), entry.sampleID > 0 { include(entry.targetNote) }
                }
            }
        }
        return high >= low ? [low, high] : []
    }
    private func editMarker(_ v: DesktopRequest) async throws {
        try requireWritable()
        guard let currentID, let mod = player.activeMod else { return }
        let layout = SongPositionLayout(module: mod)
        guard !layout.rowCounts.isEmpty else { return }
        let position = min(layout.rowCounts.count - 1, max(0, player.currentPosition))
        let row = min(max(0, layout.rowCounts[position] - 1), max(0, player.currentRow))
        let address = SongAddress(position: position, row: row)
        let command = v.command
        let name = v[.text]?.string ?? "Songstelle"
        let id = (v[.id]?.string).flatMap(UUID.init(uuidString:))
        let editedAddress: SongAddress? = (v[.position]?.integer).flatMap { position in
            guard let row = v[.row]?.integer else { return nil }
            let address = SongAddress(position: position, row: row)
            return layout.contains(address) ? address : nil
        }
        if v[.position] != nil, editedAddress == nil {
            throw NSError(domain: "SavageDesktop", code: 1, userInfo: [NSLocalizedDescriptionKey: PresentationLanguage.current.text("Die gewählte Songadresse ist ungültig.", "The selected song position is invalid.")])
        }
        markerWritesInFlight += 1
        defer { markerWritesInFlight -= 1 }
        let snapshot = try await markerStore.update { document in
            if command == .markerAdd {
                document.markers.append(SongMarker(sourceID: currentID, name: name, address: editedAddress ?? address))
            } else if let id {
                if command == .markerDelete { document.markers.removeAll { $0.id == id && $0.sourceID == currentID } }
                else if let index = document.markers.firstIndex(where: { $0.id == id && $0.sourceID == currentID }) {
                    document.markers[index].name = name
                    if let editedAddress { document.markers[index].address = editedAddress }
                }
            }
        }
        if snapshot.revision >= markerRevision {
            markerDocument = snapshot.document; markerRevision = snapshot.revision; sendDetails()
        }
    }
    private func beginBatchExport(_ v: DesktopRequest) {
        guard !exports.isRunning, let path = v[.path]?.string else { return }
        let ids = v[.ids]?.strings ?? visibleIDs()
        let items = ids.compactMap { id in knownEntries[id] }.map {
            BatchWAVExportItem(source: $0.url, displayName: $0.displayName, sourceDescription: $0.folderPath.joined(separator: "/"))
        }
        let settings = BatchWAVExportSettings(output: v[.stems]?.bool == true ? .channelStems : .stereoMix,
            conflictPolicy: v[.rename]?.bool == true ? .keepBoth : .skipExisting,
            audio: .init(maximumSeconds: v[.seconds]?.number ?? 300, stereoSeparation: Float(v[.separation]?.number ?? 0.8),
                         useInterpolation: v[.interpolation]?.bool ?? true, palClock: v[.pal]?.bool ?? true))
        preferences["batchSettings"] = ["stems": v[.stems]?.bool ?? false, "rename": v[.rename]?.bool ?? false,
            "seconds": settings.audio.maximumSeconds, "separation": settings.audio.stereoSeparation,
            "interpolation": settings.audio.useInterpolation, "pal": settings.audio.palClock]
        do { try savePreferences(); emit(.preferences, preferences) }
        catch { emit(.notice, ["message": PresentationLanguage.current.text("Die Exporteinstellungen konnten nicht gespeichert werden.", "Could not save export settings.")]) }
        exports.beginBatch(items: items, path: path, settings: settings)
    }
    private var lightTheme: Bool { preferences["theme"] as? String == "Light" }
    private func collectionSnapshot() -> CollectionExchangeSnapshot {
        .init(playlists: saved, markers: markerDocument, trackSettings: overrides, playbackDefaults: defaults)
    }
    private func collectionSources(_ snapshot: CollectionExchangeSnapshot) throws -> [CollectionExchangeLocalTrack] {
        try CollectionExchangeSources.make(snapshot: snapshot,
            available: entries.map { .init(reference: $0.reference, url: $0.url) })
    }
    private func persistence() throws -> CollectionExchangePersistence {
        try .init(playlistsURL: directory.appendingPathComponent("playlists.json"),
            markersURL: directory.appendingPathComponent("song-markers.json"),
            trackSettingsURL: directory.appendingPathComponent("track-settings.json"),
            journalURL: directory.appendingPathComponent("collection-journal", isDirectory: true))
    }
    private func preferenceBytes() throws -> Data {
        let file = directory.appendingPathComponent("preferences.json")
        return FileManager.default.fileExists(atPath: file.path) ? try BoundedFileReader.read(file, maximumBytes: 1_048_576) : Data()
    }
    private func replacePreferences(_ before: Data, _ after: Data) throws {
        guard try preferenceBytes() == before else { throw CollectionExchangePersistenceError.staleState }
        let file = directory.appendingPathComponent("preferences.json")
        if after.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else { try after.write(to: file, options: .atomic) }
    }
    private func conflictKey(_ id: CollectionExchangeConflictID) -> String {
        switch id {
        case .playlist(let id): "playlist:" + id.uuidString
        case .playlistName(let id): "name:" + id.uuidString
        case .marker(let id): "marker:" + id.uuidString
        case .trackSettings(let id): "settings:" + id
        case .playbackDefaults: "defaults"
        }
    }
    private func sendExchangePreview() throws {
        guard let document = exchangeDocument else { return }
        let preview = try CollectionExchangeImporter.preview(document, into: collectionSnapshot(), mapping: exchangeMapping,
            skippedTrackIDs: exchangeSkipped, resolutions: exchangeResolutions)
        exchangePreview = preview
        exchangeConflictIDs = Dictionary(uniqueKeysWithValues: preview.conflicts.map { (conflictKey($0.id), $0.id) })
        emit(.collectionPreview, ["ready": preview.isReady,
            "tracks": document.tracks.map { track in
                ["id": track.id.uuidString, "name": track.descriptor.fileName,
                 "relativePath": track.descriptor.relativePath ?? "",
                 "mapped": exchangeSkipped.contains(track.id) ? "__skip__" : (exchangeMapping[track.id]?.id ?? "")]
            },
            "conflicts": preview.conflicts.map { conflict in
                ["key": conflictKey(conflict.id), "name": conflict.name,
                 "allowed": conflict.allowedResolutions.map(\.rawValue), "selected": exchangeResolutions[conflict.id]?.rawValue ?? ""] as [String: Any]
            }, "playlists": document.playlists.count, "markers": document.markers.count])
    }
    private func applyExchange() async throws {
        try requireWritable()
        guard markerWritesInFlight == 0 else { throw CollectionExchangePersistenceError.busy }
        guard let preview = exchangePreview, preview.isReady else { throw CollectionExchangeError.invalidDecision }
        let next = try preview.result(ifUnchanged: collectionSnapshot())
        let persistence = try persistence(), disk = try persistence.snapshot()
        let before = try preferenceBytes()
        var nextPreferences = preferences
        if let defaults = next.playbackDefaults {
            nextPreferences["palClock"] = defaults.palClock; nextPreferences["stereoSeparation"] = defaults.stereoSeparation
            nextPreferences["useInterpolation"] = defaults.useInterpolation; nextPreferences["ledFilterActive"] = defaults.ledFilterActive
        }
        let after = try JSONSerialization.data(withJSONObject: nextPreferences, options: .sortedKeys)
        _ = try persistence.commit(.init(playlists: next.playlists, markers: next.markers, trackSettings: next.trackSettings),
            replacing: disk, auxiliaryBefore: before, auxiliaryAfter: after) { before, after in try self.replacePreferences(before, after) }
        preferences = nextPreferences; saved = next.playlists; committedSaved = saved; overrides = next.trackSettings
        markerStore = SongMarkerStore(fileURL: directory.appendingPathComponent("song-markers.json"))
        let markers = try await markerStore.snapshot(); markerDocument = markers.document; markerRevision = markers.revision
        exchangeDocument = nil; exchangePreview = nil
        applySound(); sendLibrary(); sendDetails(); emit(.preferences, preferences); emit(.collectionApplied, [:])
    }
    private func sendInspection() throws {
        guard let mod = inspectionModule else { return }
        let inspection = try ModuleInspection(module: mod)
        emit(.inspection, ["title": mod.name, "format": mod.format.displayName,
            "channels": mod.channelCount, "usedChannels": mod.usedChannelCount, "patternCount": mod.patterns.count,
            "sampleCount": inspection.sampleCount, "instrumentCount": inspection.instrumentIndices.count,
            "initialTempo": mod.initialTempo, "initialSpeed": mod.initialSpeed, "initialVolume": mod.initialGlobalVolume,
            "linearFrequency": mod.linearFrequency, "formatCode": mod.format.rawValue, "volumeScale": mod.globalVolumeScale.rawValue,
            "origin": mod.itProperties.map { ["Erstellerversion (cwtv)": String(format: "0x%04X", $0.createdWithVersion),
                "Benötigte IT-Version (cmwt)": String(format: "0x%04X", $0.compatibleWithVersion),
                "IT-Modus": $0.usesInstruments ? "Instrumente" : "Samples",
                "Zuletzt mit OpenMPT gespeichert": $0.openMPTExtensions?.lastSavedWithVersion?.displayName ?? "—"] } ?? [:],
            "findings": desktopJSONObject(inspection.compatibilityFindings),
            "patternRows": mod.patterns.indices.map { ["index": $0, "rows": mod.patterns[$0].rows.count, "uses": inspection.patternUseCounts[$0] ?? 0] },
            "orders": inspection.orders.map { ["position": $0.position, "pattern": $0.pattern, "rows": $0.rowCount ?? 0] },
            "tracker": inspection.tracker ?? "", "artist": inspection.artist ?? "", "warnings": inspection.compatibilityWarnings,
            "effects": inspection.effects.map { ["code": $0.code, "name": $0.title.value(languageCode: PresentationLanguage.current.rawValue), "detail": $0.detail.value(languageCode: PresentationLanguage.current.rawValue), "count": $0.count,
                                                 "parameters": $0.parameters, "implemented": $0.implemented, "volumeColumn": $0.isVolumeColumn] },
            "instruments": SampleInspection(module: mod).instruments.map { item in
                ["index": item.id, "name": item.name, "samples": item.sampleIDs.count, "sampleIDs": item.sampleIDs,
                 "keyZones": item.keyZones.map { ["start": $0.sourceNotes.lowerBound, "end": $0.sourceNotes.upperBound,
                    "targetStart": $0.targetNotes.lowerBound, "targetEnd": $0.targetNotes.upperBound, "sample": $0.sampleNumber.map(String.init) ?? "Unbelegt"] }] as [String: Any]
            },
            "samples": SampleInspection(module: mod).samples.map { ["id": $0.id, "number": $0.number,
                "instrument": $0.instrumentIndex ?? 0, "name": $0.sample?.name ?? "", "frames": $0.sample?.pcm.count ?? 0] }])
    }
    private func sendInstrument(_ index: Int) {
        guard let mod = inspectionModule, mod.instruments.indices.contains(index), let instrument = mod.instruments[index] else { return }
        let mapping = SampleInspection(module: mod).instruments.first { $0.id == index }
        emit(.instrument, ["index": index, "name": instrument.name, "fadeout": instrument.fadeout,
            "autoVibrato": desktopJSONObject(instrument.autoVibrato), "itProperties": desktopJSONObject(instrument.itProperties),
            "volumeEnvelope": desktopJSONObject(instrument.volumeEnvelope), "panningEnvelope": desktopJSONObject(instrument.panningEnvelope),
            "pitchEnvelope": desktopJSONObject(instrument.pitchEnvelope),
            "sampleIDs": mapping?.sampleIDs ?? [],
            "keyZones": mapping?.keyZones.map { ["start": $0.sourceNotes.lowerBound, "end": $0.sourceNotes.upperBound,
                "targetStart": $0.targetNotes.lowerBound, "targetEnd": $0.targetNotes.upperBound, "sample": $0.sampleID ?? ""] } ?? []])
    }
    private func sendSample(id: String, zoom: Int, position: Double, focus: String? = nil) throws {
        guard let mod = inspectionModule,
              let entry = SampleInspection(module: mod).samples.first(where: { $0.id == id }) else { return }
        guard let sample = entry.sample else { emit(.sample, ["id": id, "empty": true]); return }
        var range = SampleFrameRange(frameCount: sample.pcm.count, zoom: zoom, position: position)
        if focus == "loop", sample.isLooped { range = .init(frameCount: sample.pcm.count, start: sample.loopStart, length: sample.loopLength) }
        if focus == "sustain", let sustain = sample.sustainLoop, sustain.type != .none {
            range = .init(frameCount: sample.pcm.count, start: sustain.start, length: sustain.length)
        }
        if focus != nil, position > 0 { range = .init(frameCount: sample.pcm.count, start: Int((Double(sample.pcm.count - range.count) * position).rounded()), length: range.count) }
        let waveform = try SampleWaveform.make(sample: sample, range: range)
        emit(.sample, ["id": id, "name": sample.name, "frames": sample.pcm.count, "volume": sample.volume,
            "loopStart": sample.loopStart, "loopLength": sample.loopLength,
            "loopType": sample.loopType.rawValue, "sustainLoop": desktopJSONObject(sample.sustainLoop), "itProperties": desktopJSONObject(sample.itProperties),
            "finetune": sample.finetune, "relativeNote": sample.relativeNote, "panning": sample.panning, "c2spd": sample.c2spd,
            "left": waveform.left.map { [$0.minimum, $0.maximum] }, "right": waveform.right?.map { [$0.minimum, $0.maximum] } ?? [],
            "start": waveform.range.lowerBound, "end": waveform.range.upperBound])
    }
    private func emit<Payload: Encodable>(_ event: Payload) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(event) else { return }
        writeEvent(data)
    }

    private func emit(_ event: DesktopEvent, _ fields: [String: Any]) {
        var message = fields
        message["event"] = event.rawValue
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]) else { return }
        writeEvent(data)
    }

    private func writeEvent(_ json: Data) {
        var line = json
        line.append(10)
        output.send(line)
    }
}
