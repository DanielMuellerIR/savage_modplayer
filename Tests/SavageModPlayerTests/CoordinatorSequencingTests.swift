import XCTest
@testable import SavageModPlayerCore

/// Regressionstests fuer die Song-Sequenzierung im Render-/Probe-Pfad des
/// `ModPlayerCoordinator` (Pattern-Break, Wrap, Loop).
final class CoordinatorSequencingTests: XCTestCase {

    /// Baut ein minimal gueltiges 2-Positionen-M.K.-MOD. In Pattern 0, Row 0,
    /// Kanal 0 steht eine Note plus ein per Parameter waehlbarer Effekt.
    private func makeMod(effectId: UInt8, effectData: UInt8) -> Data {
        var data = Data(repeating: 0, count: 1084 + 1024 + 8)

        // Instrument 1: Laenge 2 Words? Wir setzen Laenge = 4 Bytes (Word 2),
        // Volume 64, kein Loop.
        data[20 + 22] = 0x00 // length hi
        data[20 + 23] = 0x02 // length lo (2 words = 4 bytes)
        data[20 + 25] = 64   // volume

        // Songlaenge 2, Pattern-Table [0, 0].
        data[950] = 2
        data[952] = 0
        data[953] = 0

        // Signatur M.K.
        data.replaceSubrange(1080..<1084, with: Data("M.K.".utf8))

        // Pattern 0, Row 0, Kanal 0: Instrument 1, Period 428 (C-3), + Effekt.
        // Byte-Layout: b0=Period-Hi(+SampleHi), b1=Period-Lo, b2=SampleLo<<4|EffId, b3=EffData
        let period = 428
        let b0 = UInt8((period >> 8) & 0x0F)            // SampleHi=0
        let b1 = UInt8(period & 0xFF)
        let b2 = UInt8((1 << 4) | (Int(effectId) & 0x0F)) // SampleLo=1
        let b3 = effectData
        let noteOffset = 1084
        data[noteOffset + 0] = b0
        data[noteOffset + 1] = b1
        data[noteOffset + 2] = b2
        data[noteOffset + 3] = b3

        return data
    }

    // Ein rein synthetischer Ablauf, der alle fuer IT-003 verpflichtenden
    // Sequencer-Zweige wirklich erreicht: Tempo/Speed/Global Volume, Pattern-
    // Loop, Pattern-Delay sowie kombinierten Position-Jump + Pattern-Break.
    private func makeTraceMod() -> Mod {
        let empty = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        func effect(_ id: Int, _ data: Int) -> Note {
            Note(instrument: 0, period: 0, effectId: id, effectData: data)
        }
        func emptyRow() -> Row { Row(notes: [Note](repeating: empty, count: 4)) }

        let pattern0 = Pattern(rows: [
            Row(notes: [
                effect(0x0F, 3),
                effect(0x0F, 150),
                effect(ModuleEffect.globalVolume, 32),
                effect(0xE6, 0)
            ]),
            Row(notes: [empty, empty, empty, effect(0xE6, 1)]),
            Row(notes: [effect(0xEE, 2), empty, empty, empty]),
            Row(notes: [effect(0x0B, 1), effect(0x0D, 5), empty, empty])
        ])
        let pattern1 = Pattern(rows: (0..<8).map { _ in emptyRow() })
        return Mod(
            name: "sequencer-trace",
            length: 2,
            patternTable: [0, 1],
            instruments: [nil],
            patterns: [pattern0, pattern1],
            channelCount: 4
        )
    }

    // Treibt denselben Block wie App, WAV-Export und Quick Look ohne Engine oder
    // Audiogeraet. Der erste Aufruf rendert Frame 0; danach folgen 256 Frames,
    // sodass die Zustandsgrenzen exakt der bestehenden Probe-Abtastung entsprechen.
    private func renderBlockTraces(
        mod: Mod,
        durationSeconds: Double,
        sampleRate: Double = 44100.0
    ) throws -> [SequencerTraceSnapshot] {
        let channels = RenderEngine.makeRenderChannels(for: mod)
        let state = RenderEngine.makeRenderState(for: mod, sampleRate: sampleRate)
        state.stereoSeparation = 0.8
        state.useInterpolation = true
        state.palClock = true

        let channelCount = channels.count
        let peaks = UnsafeMutablePointer<Float>.allocate(capacity: channelCount)
        defer { peaks.deallocate() }
        peaks.initialize(repeating: 0, count: channelCount)
        let waves = UnsafeMutablePointer<Float>.allocate(capacity: channelCount * 32)
        defer { waves.deallocate() }
        waves.initialize(repeating: 0, count: channelCount * 32)
        let masterWaves = UnsafeMutablePointer<Float>.allocate(capacity: 128)
        defer { masterWaves.deallocate() }
        masterWaves.initialize(repeating: 0, count: 128)

        let block = RenderEngine.createRenderBlock(
            state: state,
            vuBuffer: RealtimeVUBuffer(pointer: peaks),
            waveBuffer: RealtimeWaveBuffer(channelWaves: waves, masterWaves: masterWaves),
            dspChannels: channels,
            mod: mod,
            sampleRate: sampleRate
        )
        let buffer = StereoRenderBuffer(capacity: 256)
        let totalFrames = Int(sampleRate * durationSeconds)
        var renderedFrames = 0
        var traces: [SequencerTraceSnapshot] = []

        for frame in stride(from: 0, to: totalFrames, by: 256) {
            let frameCount = frame + 1 - renderedFrames
            block(UInt32(frameCount), buffer.left, buffer.right)
            renderedFrames += frameCount
            traces.append(SequencerTraceSnapshot(frame: frame, state: state, mod: mod))
        }
        return traces
    }

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Pause haelt die Engine an, ohne den Zustand zu verwerfen; resume() setzt
    /// fort; stop() raeumt beide Flags auf. Braucht ein echtes Audio-Geraet —
    /// ohne (z.B. CI) startet play() nicht und der Test wird uebersprungen.
    @MainActor
    func testPauseAndResumeKeepPlaybackState() async throws {
        let coordinator = ModPlayerCoordinator()
        coordinator.setMod(ModParser.generateDemoMod())
        coordinator.play()
        guard coordinator.isPlaying else { return }

        try await Task.sleep(nanoseconds: 200_000_000)
        coordinator.pause()
        XCTAssertTrue(coordinator.isPaused)
        XCTAssertTrue(coordinator.isPlaying, "Pause darf die Engine nicht abbauen")
        let pausedPosition = coordinator.currentPosition

        try await Task.sleep(nanoseconds: 200_000_000)
        coordinator.resume()
        XCTAssertFalse(coordinator.isPaused)
        XCTAssertTrue(coordinator.isPlaying)
        // Nach dem Fortsetzen laeuft es an derselben Stelle weiter (die
        // Position kann nur >= der Pausen-Position sein, nie zurueckspringen).
        XCTAssertGreaterThanOrEqual(coordinator.currentPosition, pausedPosition)

        coordinator.stop()
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isPaused)
    }
#endif

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Seek im gestoppten Zustand merkt die Position vor; play() startet dort.
    @MainActor
    func testSeekWhileStoppedStartsPlaybackAtPosition() async throws {
        // makeMod liefert einen 2-Positionen-Song.
        let mod = try ModParser.parse(data: makeMod(effectId: 0x00, effectData: 0x00))
        let coordinator = ModPlayerCoordinator()
        coordinator.setMod(mod)

        coordinator.seek(toPosition: 1)
        XCTAssertEqual(coordinator.currentPosition, 1, "Slider-Position muss auch gestoppt sichtbar sein")

        coordinator.play()
        guard coordinator.isPlaying else { return } // kein Audio-Geraet -> skip
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(coordinator.currentPosition, 1, "Wiedergabe muss an der vorgemerkten Position starten")
        coordinator.stop()
    }
#endif

    @MainActor
    func testAbsoluteSeekFollowsTempoChangesAndKeepsStoppedTime() async throws {
        var data = makeMod(effectId: 15, effectData: 125)
        data[1084 + 16 + 2] = 15
        data[1084 + 16 + 3] = 250
        let mod = try ModuleLoader.parse(data: data)
        let timeline = RenderEngine.timeline(of: mod)
        XCTAssertEqual(timeline.duration, RenderEngine.sequencedDuration(of: mod))
        let target = try XCTUnwrap(timeline.rows.last(where: { $0.seconds <= 0.25 }))
        XCTAssertEqual(target.row, 3)
        XCTAssertEqual(target.seconds, 0.24, accuracy: 0.0001)
        let player = ModPlayerCoordinator()
        player.setMod(mod)
        player.seek(to: target)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentRow, 3)
        XCTAssertEqual(player.bpm, 250)
        XCTAssertEqual(player.visualizerState.elapsedTime, 0.24, accuracy: 0.0001)
    }

    @MainActor
    func testAbsoluteSeekRestoresTheSelectedPatternLoopOccurrence() async throws {
        var data = makeMod(effectId: 0, effectData: 0)
        data.replaceSubrange((1084 + 4 * 16 + 2)..<(1084 + 4 * 16 + 4), with: [0x0E, 0x60])
        data.replaceSubrange((1084 + 8 * 16 + 2)..<(1084 + 8 * 16 + 4), with: [0x0E, 0x61])
        let mod = try ModuleLoader.parse(data: data)
        let rows = RenderEngine.timeline(of: mod).rows
        let occurrences = rows.indices.filter { rows[$0].position == 0 && rows[$0].row == 8 }
        XCTAssertEqual(occurrences.count, 2)
        for index in occurrences {
            let expected = rows[index + 1]
            let target = rows[index]
            let sampleRate = 44_100.0
            let frames = Int(((expected.seconds - target.seconds) * sampleRate).rounded()) + 1
            for stopped in [false, true] {
                let (block, state, hold) = makeBlockAndState(mod: mod)
                let player = ModPlayerCoordinator()
                if stopped {
                    player.setMod(mod)
                    player.seek(to: target)
                    player.applyPendingTimelineStart(to: state, channels: hold.compactMap { $0 as? DSPChannel },
                                                     sampleRate: sampleRate)
                } else {
                    player.requestSeek(state: state, mod: mod, position: target.position, row: target.row,
                                       speed: target.speed, bpm: target.bpm, globalVolume: target.globalVolume,
                                       elapsedSeconds: target.seconds, loops: target.loops)
                }
                let buffer = StereoRenderBuffer(capacity: frames)
                block(UInt32(frames), buffer.left, buffer.right)
                XCTAssertEqual(state.position, expected.position)
                XCTAssertEqual(state.rowIndex, expected.row)
                withExtendedLifetime(hold) {}
            }
        }
        XCTAssertEqual(rows[try XCTUnwrap(occurrences.last) + 1].row, 9)
    }

    @MainActor
    func testAbsoluteSeekAppliesITDelayAndFineVolumeOnlyOnce() async throws {
        let empty = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        let delay = Note(instrument: 0, period: 0, effectId: ModuleEffect.impulseTrackerCommandBase + 19, effectData: 0x63)
        let volumeUp = Note(instrument: 0, period: 0, effectId: ModuleEffect.impulseTrackerCommandBase + 23, effectData: 0x1F)
        let mod = Mod(name: "IT seek", length: 1, patternTable: [0], instruments: [nil], patterns: [
            Pattern(rows: [Row(notes: [delay, empty]), Row(notes: [delay, volumeUp]), Row(notes: [empty, empty])])
        ], channelCount: 2, format: .it, initialSpeed: 6, initialGlobalVolume: 64)
        let rows = RenderEngine.timeline(of: mod).rows
        let target = try XCTUnwrap(rows.first { $0.row == 1 })
        let next = try XCTUnwrap(rows.first { $0.row == 2 })
        let sampleRate = 44_100.0
        let frames = Int(((next.seconds - target.seconds) * sampleRate).rounded())
        XCTAssertEqual(frames, 9 * 882)
        for stopped in [false, true] {
            let (block, state, hold) = makeBlockAndState(mod: mod)
            let player = ModPlayerCoordinator()
            if stopped {
                player.setMod(mod)
                player.seek(to: target)
                player.applyPendingTimelineStart(to: state, channels: hold.compactMap { $0 as? DSPChannel },
                                                 sampleRate: sampleRate)
            } else {
                player.requestSeek(state: state, mod: mod, position: target.position, row: target.row,
                                   speed: target.speed, bpm: target.bpm, globalVolume: target.globalVolume,
                                   elapsedSeconds: target.seconds, loops: target.loops)
            }
            let buffer = StereoRenderBuffer(capacity: frames)
            block(UInt32(frames), buffer.left, buffer.right)
            XCTAssertEqual(state.rowIndex, 1)
            XCTAssertEqual(state.ticksPerRow, 9)
            XCTAssertEqual(state.globalVolume, 65)
            block(1, buffer.left, buffer.right)
            XCTAssertEqual(state.rowIndex, 2)
            XCTAssertEqual(state.ticksPerRow, 6)
            XCTAssertEqual(state.globalVolume, 65)
            withExtendedLifetime(hold) {}
        }
    }

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Relativer Zeitsprung (+30s) rechnet Sekunden in Zeilen um und springt
    /// zeilengenau; das Ziel wird ans Songende geklemmt.
    @MainActor
    func testSeekBySecondsJumpsForward() async throws {
        let mod = try ModParser.parse(data: makeMod(effectId: 0x00, effectData: 0x00))
        let coordinator = ModPlayerCoordinator()
        coordinator.setMod(mod)
        coordinator.play()
        guard coordinator.isPlaying else { return }

        try await Task.sleep(nanoseconds: 200_000_000)
        // Bei 125 BPM / Speed 6 dauert eine Zeile 0,12s -> +10s = ~83 Zeilen,
        // also mitten in Position 1 (weit genug vor dem Songende, damit der
        // Song waehrend der Pruef-Wartezeit nicht auf Position 0 wrappt).
        coordinator.seek(bySeconds: 10)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(coordinator.currentPosition, 1)
        coordinator.stop()
    }
#endif

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Vor dem Fix: ein Dxx mit BCD-Wert > 63 (z.B. D99 = 99) setzte rowIndex
    /// auf 99; der Wrap-Test `== 64` traf nie, also kletterte die Zeile endlos
    /// und der Song hing stumm fest. Jetzt muss rowIndex immer 0..63 bleiben.
    @MainActor
    func testOutOfRangePatternBreakDoesNotHang() throws {
        // Effekt 0x0D (Pattern Break), Daten 0x99 -> BCD 9*10+9 = 99 (> 63).
        let mod = try ModParser.parse(data: makeMod(effectId: 0x0D, effectData: 0x99))
        let coordinator = ModPlayerCoordinator()
        let samples = coordinator.renderProbe(mod: mod, durationSeconds: 3.0)

        XCTAssertFalse(samples.isEmpty, "Probe sollte Samples liefern")
        let maxRow = samples.map { $0.row }.max() ?? -1
        XCTAssertLessThanOrEqual(maxRow, 63, "rowIndex darf nie ueber 63 klettern (kein Hang)")
        XCTAssertGreaterThanOrEqual(samples.map { $0.row }.min() ?? -1, 0)
    }
#endif

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Hardware-freier Render-Smoke-Test: Das eingebaute Demo-Mod muss ueber
    /// renderProbe hoerbares Audio erzeugen. Laeuft OHNE audio/-Ordner und OHNE
    /// Audio-Geraet (reine Berechnung) — die DSP-Regression skippt also nie still,
    /// auch auf CI / frischem Checkout.
    @MainActor
    func testDemoModRenderProducesAudio() {
        let mod = ModParser.generateDemoMod()
        let coordinator = ModPlayerCoordinator()
        let samples = coordinator.renderProbe(mod: mod, durationSeconds: 2.0)
        XCTAssertFalse(samples.isEmpty)
        let peak = samples.flatMap { $0.channelOutputs }.map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.001, "Demo-Mod muss hoerbares Audio rendern")
    }
#endif

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Regressionstest fuer die toten BPM-/Speed-Stepper: vor dem Fix hatten
    /// `coordinator.bpm`/`coordinator.speed` keinen `didSet`, der den Wert an den
    /// Echtzeit-Zustand durchreichte. Eine Stepper-Aenderung wurde deshalb nie
    /// wirksam und ausserdem beim naechsten VU-Poll wieder vom Render-Zustand
    /// ueberschrieben. Nach dem Fix muss eine gesetzte BPM/Speed bestehen bleiben,
    /// auch nachdem der VU-Poller mehrfach gelaufen ist.
    @MainActor
    func testTempoSteppersPersistThroughVUPoll() async throws {
        let mod = try ModParser.parse(data: makeMod(effectId: 0, effectData: 0))
        let coordinator = ModPlayerCoordinator()
        coordinator.setMod(mod)
        coordinator.play()
        XCTAssertTrue(coordinator.isPlaying)

        // Vom Default (125 BPM / Speed 6) bewusst weg auf eindeutige Testwerte.
        coordinator.bpm = 140
        coordinator.speed = 4

        // Laenger warten als ein VU-Poll-Intervall (0,02 s), damit der Poller
        // mehrfach gelaufen ist und einen alten Render-Zustand wieder
        // zurueckschreiben koennte — was er nach dem Fix nicht mehr tut.
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(coordinator.bpm, 140, "Stepper-BPM darf nicht vom VU-Poll ueberschrieben werden")
        XCTAssertEqual(coordinator.speed, 4, "Stepper-Speed darf nicht vom VU-Poll ueberschrieben werden")

        coordinator.seek(toPosition: 1)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(coordinator.bpm, 140,
                       "Positionsslider darf die manuelle BPM-Aenderung nicht verwerfen")
        XCTAssertEqual(coordinator.speed, 4,
                       "Positionsslider darf die manuelle Speed-Aenderung nicht verwerfen")

        coordinator.stop()
    }

    /// Die Bedienelemente schreiben vom MainActor, waehrend CoreAudio den
    /// Renderblock ausfuehrt. Der Test ist vor allem fuer Thread Sanitizer
    /// gedacht: Einstellungen und Mute/Solo muessen ueber lockfreie
    /// Uebergaben laufen, nie ueber gemeinsam gelesene Swift-Variablen.
    @MainActor
    func testRealtimeControlsCanChangeDuringPlayback() async throws {
        let mod = try ModParser.parse(data: makeMod(effectId: 0, effectData: 0))
        let coordinator = ModPlayerCoordinator()
        coordinator.setMod(mod)
        coordinator.play()
        XCTAssertTrue(coordinator.isPlaying)
        try await Task.sleep(nanoseconds: 50_000_000)

        for value in 0..<500 {
            coordinator.stereoSeparation = Float(value % 101) / 100
            coordinator.useInterpolation.toggle()
            coordinator.palClock.toggle()
            coordinator.toggleMute(channelIndex: value % 4)
            coordinator.toggleSolo(channelIndex: (value + 1) % 4)
            if value % 25 == 0 { await Task.yield() }
        }

        try await Task.sleep(nanoseconds: 100_000_000)
        coordinator.stop()
    }
#endif

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Ein wohlgeformtes Break (D32 = Zeile 32) muss exakt diese Zielzeile
    /// erreichen und NICHT umgelenkt werden.
    @MainActor
    func testInRangePatternBreakReachesTargetRow() throws {
        let mod = try ModParser.parse(data: makeMod(effectId: 0x0D, effectData: 0x32))
        let coordinator = ModPlayerCoordinator()
        let samples = coordinator.renderProbe(mod: mod, durationSeconds: 3.0)
        // Nach dem Break auf Position 0 Row 0 springt der Song auf Position 1,
        // Row 32 — diese Zeile muss in den Proben auftauchen.
        let reached = samples.contains { $0.position == 1 && $0.row == 32 }
        XCTAssertTrue(reached, "D32 muss Position 1 / Row 32 erreichen")
    }
#endif

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Friert die heutige doppelte Sequencer-Implementierung vor dem Refactor
    /// zustandsgenau ein. Coverage-Marker verhindern, dass zwei wirkungslose
    /// Pfade durch lauter identische Defaultwerte versehentlich bestehen.
    @MainActor
    func testRenderBlockAndProbeProduceIdenticalSequencerTrace() throws {
        let mod = makeTraceMod()
        let duration = 0.6
        let coordinator = ModPlayerCoordinator()
        let probe = coordinator.renderProbe(mod: mod, durationSeconds: duration)
        let blockTraces = try renderBlockTraces(mod: mod, durationSeconds: duration)
        let probeTraces = probe.map(\.trace)

        XCTAssertEqual(probe.map(\.frame), Array(stride(from: 0, to: Int(44100 * duration), by: 256)),
                       "Die bestehende 256-Frame-Abtastung darf sich nicht aendern")
        XCTAssertEqual(blockTraces, probeTraces,
                       "Live-/Offline-Block und Probe muessen elementweise gleich bleiben")

        XCTAssertTrue(probeTraces.contains { $0.speed == 3 }, "F03/Speed nicht erreicht")
        XCTAssertTrue(probeTraces.contains { $0.tempo == 150 }, "F96/Tempo nicht erreicht")
        XCTAssertTrue(probeTraces.contains { $0.globalVolume == 32 }, "Global Volume nicht erreicht")
        XCTAssertTrue(probeTraces.contains { $0.patternLoopRow == 0 }, "E61-Loopziel nicht erreicht")
        XCTAssertTrue(probeTraces.contains { $0.patternDelay == 2 }, "EE2-Delay nicht erreicht")
        XCTAssertTrue(probeTraces.contains { $0.patternDelayCounter > 0 }, "EE2-Counter nicht aktiv")
        XCTAssertTrue(probeTraces.contains { $0.positionJump == 1 }, "B01-Jump nicht vorgemerkt")
        XCTAssertTrue(probeTraces.contains { $0.patternBreak == 5 }, "D05-Break nicht vorgemerkt")
        XCTAssertTrue(probeTraces.contains { $0.position == 1 && $0.pattern == 1 && $0.row == 5 },
                      "B01 und D05 muessen gemeinsam Position 1 / Pattern 1 / Row 5 erreichen")

        // E61 muss den vorgemerkten Wert auch wirklich verbrauchen: Zwischen
        // zwei benachbarten Snapshots geht Position 0 von Row 1 zur Loop-Row 0.
        let adjacentSnapshots = Array(zip(probeTraces, probeTraces.dropFirst()))
        XCTAssertTrue(adjacentSnapshots.contains { before, after in
            before.position == 0 && before.row == 1
                && after.position == 0 && after.row == 0
        }, "E61 muss innerhalb Position 0 tatsaechlich von Row 1 zu Row 0 springen")

        // EE2 erzeugt im heutigen Sequencer exakt drei zusaetzliche Tick-Wraps
        // von 2 auf 0, waehrend Position und Row unveraendert auf 0/2 bleiben.
        // Mit 735 Frames pro Tick liegt zwischen zwei 256-Frame-Snapshots nie
        // mehr als eine Tick-Grenze, daher kann die Abtastung keinen Wrap missen.
        let delayWrapCounters = adjacentSnapshots.compactMap { before, after -> Int? in
            guard before.position == 0, before.row == 2, before.tick == 2,
                  after.position == 0, after.row == 2, after.tick == 0 else { return nil }
            return after.patternDelayCounter
        }
        XCTAssertEqual(delayWrapCounters, [2, 1, 0],
                       "EE2 muss die heutigen drei Row-2-Wiederholungen exakt bewahren")
    }
#endif

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    /// Der Track-Loop setzt die Anzeige-Uhr zurueck. Die veroeffentlichte
    /// Spielzeit muss SOFORT mitziehen: Der Aufrufer aktualisiert direkt danach
    /// den Sperrbildschirm aus `visualizerState.elapsedTime` und zeigte dort
    /// sonst noch einmal die alte, zu lange Zeit. Braucht ein Audio-Geraet —
    /// ohne (z.B. CI) startet play() nicht und der Test endet still.
    @MainActor
    func testResetElapsedToLoopStartPublishesTheNewTimeImmediately() async throws {
        let coordinator = ModPlayerCoordinator()
        coordinator.setMod(ModParser.generateDemoMod())
        coordinator.play()
        guard coordinator.isPlaying else { return }
        defer { coordinator.stop() }

        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertGreaterThan(coordinator.visualizerState.elapsedTime, 0.1,
                             "die Uhr muss vor dem Reset schon gelaufen sein")

        coordinator.resetElapsedToLoopStart()

        // Das Demo-Mod hat den Neustartpunkt 0, die Uhr steht danach also
        // wieder am Songanfang — und zwar ohne auf den naechsten VU-Takt oder
        // Audio-Callback zu warten.
        XCTAssertLessThan(coordinator.visualizerState.elapsedTime, 0.05,
                          "die veroeffentlichte Spielzeit muss sofort am Loop-Punkt stehen")
    }
#endif

    /// XM Hxy senkt (bzw. hebt) die globale Lautstärke auf jedem Folgetick der
    /// Zeile; H00 nutzt das Kanal-Memory. Läuft über den echten Render-Block,
    /// damit der SequencerCore-Pfad (Row-Reset + Per-Tick-Anwendung) geprüft ist.
    func testXMGlobalVolumeSlidePerTickWithMemory() throws {
        let empty = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        func effect(_ id: Int, _ data: Int) -> Note {
            Note(instrument: 0, period: 0, effectId: id, effectData: data)
        }
        func emptyRow() -> Row { Row(notes: [Note](repeating: empty, count: 4)) }
        var rows: [Row] = [
            Row(notes: [effect(ModuleEffect.globalVolumeSlide, 0x04), empty, empty, empty]),
            Row(notes: [effect(ModuleEffect.globalVolumeSlide, 0x00), empty, empty, empty])
        ]
        rows += (0..<6).map { _ in emptyRow() }
        let mod = Mod(
            name: "hxy",
            length: 1,
            patternTable: [0],
            instruments: [nil],
            patterns: [Pattern(rows: rows)],
            channelCount: 4,
            format: .xm,
            linearFrequency: true
        )
        let traces = try renderBlockTraces(mod: mod, durationSeconds: 0.5)
        let afterRow0 = try XCTUnwrap(traces.first { $0.row == 1 })
        XCTAssertEqual(afterRow0.globalVolume, 44,
                       "H04 muss auf den fünf Folgeticks von Row 0 je 4 abziehen")
        let afterRow1 = try XCTUnwrap(traces.first { $0.row == 2 })
        XCTAssertEqual(afterRow1.globalVolume, 24,
                       "H00 muss den gemerkten 04-Parameter weiterverwenden")
        XCTAssertEqual(try XCTUnwrap(traces.last).globalVolume, 24,
                       "ohne weiteren H-Befehl bleibt die globale Lautstärke stehen")
    }

    // MARK: - Anzeige-Uhr im Track-Loop

    /// Baut einen Renderblock samt Zustand fuer die Uhr-Tests. Kein Audiogeraet,
    /// keine Engine — derselbe Block wie App, WAV-Export und Quick Look.
    private func makeBlockAndState(
        mod: Mod,
        sampleRate: Double = 44100.0,
        existingState: RealtimePlaybackState? = nil
    ) -> (block: ModuleRenderBlock, state: RealtimePlaybackState, hold: [AnyObject]) {
        let channels = RenderEngine.makeRenderChannels(for: mod)
        let state = existingState
            ?? RenderEngine.makeRenderState(for: mod, sampleRate: sampleRate)
        let channelCount = channels.count
        let peaks = UnsafeMutablePointer<Float>.allocate(capacity: channelCount)
        peaks.initialize(repeating: 0, count: channelCount)
        let waves = UnsafeMutablePointer<Float>.allocate(capacity: channelCount * 32)
        waves.initialize(repeating: 0, count: channelCount * 32)
        let masterWaves = UnsafeMutablePointer<Float>.allocate(capacity: 128)
        masterWaves.initialize(repeating: 0, count: 128)
        let vu = RealtimeVUBuffer(pointer: peaks)
        let wave = RealtimeWaveBuffer(channelWaves: waves, masterWaves: masterWaves)
        let block = RenderEngine.createRenderBlock(
            state: state, vuBuffer: vu, waveBuffer: wave,
            dspChannels: channels, mod: mod, sampleRate: sampleRate)
        // Puffer und Kanaele muessen den Block ueberleben; der Aufrufer haelt sie.
        return (block, state, [vu, wave] + channels)
    }

#if canImport(AVFoundation) && canImport(Combine)
    /// Ein altes Songende darf den Seek nicht ueber den MainActor-Poller
    /// ueberholen. Bis zum Audioblock bleibt der Ziel-Snapshot sichtbar; danach
    /// uebernimmt der Poller genau den atomar veroeffentlichten Renderstand.
    @MainActor
    func testPendingSeekKeepsTargetAndDiscardsOldEndTransition() {
        let mod = makeTraceMod()
        let state = RenderEngine.makeRenderState(for: mod, sampleRate: 44_100)
        let coordinator = ModPlayerCoordinator()
        state.publishEndTransition(frame: 1_000, position: 0, row: 3)

        coordinator.requestSeek(
            state: state,
            mod: mod,
            position: 1,
            row: 4,
            speed: 8,
            bpm: 150,
            globalVolume: 32)
        coordinator.synchronizePlaybackState(state)

        XCTAssertEqual(coordinator.songEndPulse, 0)
        XCTAssertEqual(coordinator.currentPosition, 1)
        XCTAssertEqual(coordinator.currentRow, 4)
        let pending = coordinator.seekTransport(for: state)
        XCTAssertEqual(pending.position, 1)
        XCTAssertEqual(pending.row, 4)
        XCTAssertEqual(pending.ticksPerRow, 8)
        XCTAssertEqual(pending.bpm, 150)

        let (block, _, hold) = makeBlockAndState(
            mod: mod, existingState: state)
        let buffer = StereoRenderBuffer(capacity: 64)
        block(64, buffer.left, buffer.right)
        coordinator.synchronizePlaybackState(state)

        XCTAssertEqual(coordinator.songEndPulse, 0)
        XCTAssertEqual(coordinator.currentPosition, 1)
        XCTAssertEqual(coordinator.currentRow, 4)
        XCTAssertEqual(coordinator.speed, 8)
        XCTAssertEqual(coordinator.bpm, 150)
        XCTAssertFalse(state.endReached)
        withExtendedLifetime(hold) {}
    }
#endif

    /// Der Hauptthread darf `elapsedFrames` nicht selbst schreiben — der
    /// Renderblock erhoeht denselben Zaehler pro Frame, und ein direkter
    /// Schreibzugriff koennte zwischen dessen Lesen und Zurueckschreiben
    /// verlorengehen. Stattdessen legt er einen Auftrag ab, den der Block genau
    /// einmal uebernimmt.
    func testRenderBlockAppliesPendingElapsedFramesExactlyOnce() {
        let mod = ModParser.generateDemoMod()
        let (block, state, hold) = makeBlockAndState(mod: mod)
        let buffer = StereoRenderBuffer(capacity: 256)

        block(64, buffer.left, buffer.right)
        XCTAssertEqual(state.elapsedFrames, 64)

        state.pendingElapsedFrames = 5_000
        block(10, buffer.left, buffer.right)
        XCTAssertEqual(state.elapsedFrames, 5_010, "der Auftrag muss am Frame-Anfang greifen")
        XCTAssertEqual(state.pendingElapsedFrames, .max, "der Auftrag gilt genau einmal")

        block(10, buffer.left, buffer.right)
        XCTAssertEqual(state.elapsedFrames, 5_020, "danach zaehlt der Block normal weiter")
        withExtendedLifetime(hold) {}
    }

    /// UI-Tempo und Sequencer-Zustand gehoeren verschiedenen Threads. Der
    /// MainActor legt deshalb nur einen vollstaendigen Auftrag ab; erst der
    /// Renderblock uebernimmt beide Werte und berechnet die Ticklaenge neu.
    func testTempoRequestMutatesStateOnlyInsideRenderBlock() {
        let mod = ModParser.generateDemoMod()
        let sampleRate = 48_000.0
        let (block, state, hold) = makeBlockAndState(
            mod: mod,
            sampleRate: sampleRate)
        let buffer = StereoRenderBuffer(capacity: 1)
        let oldOutputsPerTick = state.outputsPerTick

        state.requestTempo(ticksPerRow: 4, bpm: 150)

        XCTAssertEqual(state.ticksPerRow, 6, "der Producer legt nur einen Auftrag ab")
        XCTAssertEqual(state.bpm, 125, "der Producer darf den Sequencer nicht selbst aendern")
        XCTAssertEqual(state.outputsPerTick, oldOutputsPerTick)

        block(1, buffer.left, buffer.right)

        XCTAssertEqual(state.ticksPerRow, 4)
        XCTAssertEqual(state.bpm, 150)
        XCTAssertEqual(
            state.outputsPerTick,
            SequencerCore.outputsPerTick(
                tempoMode: state.tempoMode,
                bpm: 150,
                ticksPerRow: 4,
                rowsPerBeat: state.rowsPerBeat,
                sampleRate: sampleRate),
            accuracy: 0.000_001)
        XCTAssertNil(state.takePendingTempo(), "der Auftrag gilt genau einmal")
        withExtendedLifetime(hold) {}
    }

    /// Zwei schnell aufeinanderfolgende Stepper-Aenderungen duerfen nur ihr
    /// eigenes Feld tragen. Insbesondere darf ein BPM-Auftrag, den der
    /// Audiothread schon abgeholt hat, nicht durch einen danach geschriebenen
    /// Speed-Auftrag mit einem alten UI-BPM wiederholt werden.
    func testTempoFieldsRemainIndependentAcrossAudioAcknowledgement() throws {
        let state = RealtimePlaybackState()

        let bpmSequence = state.requestBPM(140)
        let bpmRequest = try XCTUnwrap(state.takePendingTempo())
        XCTAssertEqual(bpmRequest.bpm, 140)
        XCTAssertNil(bpmRequest.ticksPerRow)

        let speedSequence = state.requestTicksPerRow(4)
        state.markTempoApplied(bpmRequest)

        XCTAssertTrue(state.isBPMRequestApplied(bpmSequence))
        XCTAssertFalse(state.isTicksPerRowRequestApplied(speedSequence))
        let speedRequest = try XCTUnwrap(state.takePendingTempo())
        XCTAssertEqual(speedRequest.ticksPerRow, 4)
        XCTAssertNil(speedRequest.bpm,
                     "Speed darf keinen inzwischen bestaetigten BPM-Wert wiederholen")
    }

    func testRenderOptionsMutateStateOnlyInsideRenderBlock() {
        let mod = ModParser.generateDemoMod()
        let (block, state, hold) = makeBlockAndState(mod: mod)
        let buffer = StereoRenderBuffer(capacity: 1)

        state.requestRenderOptions(
            stereoSeparation: 0,
            useInterpolation: false,
            palClock: false)

        XCTAssertEqual(state.stereoSeparation, 0.8)
        XCTAssertTrue(state.useInterpolation)
        XCTAssertTrue(state.palClock)

        block(1, buffer.left, buffer.right)

        XCTAssertEqual(state.stereoSeparation, 0)
        XCTAssertFalse(state.useInterpolation)
        XCTAssertFalse(state.palClock)
        XCTAssertNil(state.takePendingRenderOptions(), "der Auftrag gilt genau einmal")
        withExtendedLifetime(hold) {}
    }

    func testSeekSupersedesOlderTempoRequest() throws {
        let state = RealtimePlaybackState()
        state.requestTempo(ticksPerRow: 4, bpm: 140)

        state.requestSeek(
            position: 1,
            row: 3,
            ticksPerRow: 8,
            bpm: 150,
            globalVolume: 32,
            elapsedFrames: 9_000)

        XCTAssertNil(state.takePendingTempo())
        let seek = try XCTUnwrap(state.takePendingSeek())
        XCTAssertEqual(seek.ticksPerRow, 8)
        XCTAssertEqual(seek.bpm, 150)

        state.requestTempo(ticksPerRow: 7, bpm: 180)
        let newerTempo = try XCTUnwrap(state.takePendingTempo())
        XCTAssertEqual(newerTempo.ticksPerRow, 7)
        XCTAssertEqual(newerTempo.bpm, 180)
    }

    /// Ein Seek invalidiert auch einen Tempoauftrag, waehrend der Audiothread
    /// noch einen aelteren Auftrag aus demselben Kanal verarbeitet. Dessen
    /// spaete Bestaetigung darf die Seek-Grenze nicht wieder zuruecksetzen.
    func testLateTempoAcknowledgementCannotReviveRequestInvalidatedBySeek() throws {
        let state = RealtimePlaybackState()
        state.requestBPM(140)
        let inFlight = try XCTUnwrap(state.takePendingTempo())
        let invalidatedSequence = state.requestBPM(150)

        state.requestSeek(
            position: 1,
            row: 3,
            ticksPerRow: 8,
            bpm: 160,
            globalVolume: 32,
            elapsedFrames: 9_000)
        state.markTempoApplied(inFlight)

        XCTAssertTrue(state.isBPMRequestApplied(invalidatedSequence))
        XCTAssertNil(state.takePendingTempo(),
                     "spaete Alt-Bestaetigung darf keinen Vor-Seek-Auftrag wiederbeleben")
    }

    func testSeekMutatesSequencerAndChannelsOnlyInsideRenderBlock() {
        let mod = makeTraceMod()
        let channels = RenderEngine.makeRenderChannels(for: mod)
        let state = RenderEngine.makeRenderState(for: mod, sampleRate: 44_100)
        state.outputsUntilNextTick = 100
        state.positionJump = 7
        state.patternBreak = 12
        channels[0].playing = true

        let channelCount = channels.count
        let peaks = UnsafeMutablePointer<Float>.allocate(capacity: channelCount)
        defer { peaks.deallocate() }
        peaks.initialize(repeating: 0, count: channelCount)
        let waves = UnsafeMutablePointer<Float>.allocate(capacity: channelCount * 32)
        defer { waves.deallocate() }
        waves.initialize(repeating: 0, count: channelCount * 32)
        let master = UnsafeMutablePointer<Float>.allocate(capacity: 128)
        defer { master.deallocate() }
        master.initialize(repeating: 0, count: 128)
        let block = RenderEngine.createRenderBlock(
            state: state,
            vuBuffer: RealtimeVUBuffer(pointer: peaks),
            waveBuffer: RealtimeWaveBuffer(channelWaves: waves, masterWaves: master),
            dspChannels: channels,
            mod: mod,
            sampleRate: 44_100)
        let buffer = StereoRenderBuffer(capacity: 1)

        state.requestSeek(
            position: 1,
            row: 3,
            ticksPerRow: 8,
            bpm: 150,
            globalVolume: 32,
            elapsedFrames: 9_000)

        XCTAssertEqual(state.position, 0, "der Producer legt nur einen Auftrag ab")
        XCTAssertTrue(channels[0].playing, "Kanaele gehoeren bis zum Callback dem Audiothread")

        block(1, buffer.left, buffer.right)

        XCTAssertEqual(state.position, 1)
        XCTAssertEqual(state.rowIndex, 3, "der erste Frame muss die Zielzeile laden")
        XCTAssertEqual(state.tick, 0)
        XCTAssertEqual(state.ticksPerRow, 8)
        XCTAssertEqual(state.bpm, 150)
        XCTAssertEqual(state.globalVolume, 32)
        XCTAssertEqual(state.positionJump, -1)
        XCTAssertEqual(state.patternBreak, -1)
        XCTAssertFalse(channels[0].playing)
        XCTAssertEqual(state.elapsedFrames, 9_001)
        XCTAssertEqual(state.publishedElapsedFrames, 9_001)
    }

    func testConsumedEndTransitionNeutralizesFallbackMetadata() throws {
        let state = RealtimePlaybackState()
        state.publishEndTransition(frame: 12_345, position: 7, row: 11)

        let transition = try XCTUnwrap(state.consumeEndTransition())

        XCTAssertEqual(transition.frame, 12_345)
        XCTAssertEqual(transition.position, 7)
        XCTAssertEqual(transition.row, 11)
        XCTAssertEqual(state.endReachedFrame, .max)
        XCTAssertEqual(state.endReachedPosition, -1)
        XCTAssertEqual(state.endReachedRow, 0)
    }

    func testSeekSnapshotClampsToItsPublishedFieldWidths() throws {
        let state = RealtimePlaybackState()
        state.requestSeek(
            position: 70_000,
            row: 40_000,
            ticksPerRow: 300,
            bpm: 70_000,
            globalVolume: 300,
            elapsedFrames: 123)

        let request = try XCTUnwrap(state.takePendingSeek())

        XCTAssertEqual(request.position, Int(UInt16.max))
        XCTAssertEqual(request.row, Int(Int16.max))
        XCTAssertEqual(request.ticksPerRow, Int(UInt8.max))
        XCTAssertEqual(request.bpm, Int(UInt16.max))
        XCTAssertEqual(request.globalVolume, Int(UInt8.max))
        XCTAssertEqual(request.elapsedFrames, 123)
    }

    func testSeekSnapshotStressNeverMixesTwoRequests() {
        let state = RealtimePlaybackState()
        let lastValue = 20_000
        let mismatch = LockFreeAtomicUInt64(.max)
        let producerDone = LockFreeAtomicUInt64(0)
        let producer = expectation(description: "seek producer")
        let consumer = expectation(description: "seek consumer")

        DispatchQueue.global(qos: .userInitiated).async {
            for value in 1...lastValue {
                var loops = RowLoopState()
                loops[63] = (value % 1_000, value % 16)
                state.requestSeek(
                    position: value,
                    row: value % 1_000,
                    ticksPerRow: value % 200 + 1,
                    bpm: value % 400 + 32,
                    globalVolume: value % 129,
                    elapsedFrames: UInt64(value * 7),
                    loops: loops)
            }
            producerDone.storeRelease(1)
            producer.fulfill()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                if let request = state.takePendingSeek() {
                    let value = request.position
                    if request.row != value % 1_000
                        || request.ticksPerRow != value % 200 + 1
                        || request.bpm != value % 400 + 32
                        || request.globalVolume != value % 129
                        || request.elapsedFrames != UInt64(value * 7)
                        || request.loops[63].row != value % 1_000
                        || request.loops[63].count != value % 16 {
                        mismatch.storeRelaxed(UInt64(value))
                        break
                    }
                    if value == lastValue { break }
                } else if producerDone.loadAcquire() != 0 {
                    // Nach Producer-Ende genau einen letzten Versuch machen.
                    // Bleibt er leer, muss der letzte konsistente Snapshot
                    // bereits konsumiert worden sein.
                    guard let finalRequest = state.takePendingSeek() else { break }
                    if finalRequest.position != lastValue {
                        mismatch.storeRelaxed(UInt64(finalRequest.position))
                    }
                    break
                }
            }
            consumer.fulfill()
        }

        wait(for: [producer, consumer], timeout: 10)
        XCTAssertEqual(mismatch.loadRelaxed(), .max)
    }

    /// Echte Producer-/Consumer-Konkurrenz: Jeder Uhr-Auftrag muss genau
    /// einmal und in Reihenfolge aus dem atomaren Sentinel kommen. Der Test
    /// laeuft auch unter TSan; die fruehere normale Swift-Variable meldete dort
    /// einen Zugriffskonflikt beziehungsweise verlor Auftraege.
    func testPendingElapsedFramesAtomicStressConsumesEveryRequestExactlyOnce() {
        let state = RealtimePlaybackState()
        let count: UInt64 = 20_000
        let mismatch = LockFreeAtomicUInt64(.max)
        let producerDone = expectation(description: "producer")
        let consumerDone = expectation(description: "consumer")

        DispatchQueue.global(qos: .userInitiated).async {
            for value in 0..<count {
                while state.pendingElapsedFrames != .max {}
                state.pendingElapsedFrames = value
            }
            producerDone.fulfill()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var expected: UInt64 = 0
            while expected < count {
                let value = state.takePendingElapsedFrames()
                guard value != .max else { continue }
                if value != expected {
                    mismatch.storeRelaxed(value)
                    break
                }
                expected += 1
            }
            consumerDone.fulfill()
        }

        wait(for: [producerDone, consumerDone], timeout: 10)
        XCTAssertEqual(mismatch.loadRelaxed(), .max)
        XCTAssertEqual(state.pendingElapsedFrames, .max)
    }

    /// Der Producer rotiert schneller durch die drei Slots als die UI lesen
    /// kann. Jeder beanspruchte Snapshot muss trotzdem aus genau einem
    /// vollstaendig veroeffentlichten Audioblock stammen.
    func testVisualizationExchangeStressNeverMixesPublishedBlocks() {
        let channelCount = 4
        let exchange = RealtimeVisualizationExchange(
            channelCapacity: channelCount)
        let vu = exchange.makeVUBuffer()
        let wave = exchange.makeWaveBuffer()
        let lastValue = 10_000
        let mismatch = LockFreeAtomicUInt64(.max)
        let producerDone = LockFreeAtomicUInt64(0)
        let producer = expectation(description: "visualization producer")
        let consumer = expectation(description: "visualization consumer")

        DispatchQueue.global(qos: .userInitiated).async {
            for value in 1...lastValue {
                let marker = Float(value)
                exchange.beginRenderBlock(channelCount: channelCount)
                for channel in 0..<channelCount {
                    vu.pointer[channel] = marker
                }
                for sample in 0..<(channelCount * 32) {
                    wave.channelWavesPointer[sample] = marker
                }
                for sample in 0..<128 {
                    wave.masterWavesPointer[sample] = marker
                }
                exchange.publish(channelCount: channelCount)
            }
            producerDone.storeRelease(1)
            producer.fulfill()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            repeat {
                exchange.withLatestSnapshot(channelCount: channelCount) {
                    peaks, waves, master in
                    let marker = peaks[0]
                    guard marker != 0 else { return }
                    for channel in 0..<channelCount where peaks[channel] != marker {
                        mismatch.storeRelaxed(UInt64(marker))
                        return
                    }
                    for sample in 0..<(channelCount * 32) where waves[sample] != marker {
                        mismatch.storeRelaxed(UInt64(marker))
                        return
                    }
                    for sample in 0..<128 where master[sample] != marker {
                        mismatch.storeRelaxed(UInt64(marker))
                        return
                    }
                }
            } while producerDone.loadAcquire() == 0
                && mismatch.loadRelaxed() == .max
            consumer.fulfill()
        }

        wait(for: [producer, consumer], timeout: 10)
        XCTAssertEqual(mismatch.loadRelaxed(), .max)
    }

    /// Peaks gehoeren genau zu einem Audioblock. Ein schneller UI-Poller darf
    /// denselben veroeffentlichten Slot zwar fuer stehende Wellenformen erneut
    /// lesen, muss ihn aber als bereits konsumiert erkennen.
    func testVisualizationSnapshotIsFreshExactlyOncePerPublishedBlock() {
        let exchange = RealtimeVisualizationExchange(channelCapacity: 1)
        let vu = exchange.makeVUBuffer()
        let wave = exchange.makeWaveBuffer()
        vu.pointer[0] = 0.75
        wave.channelWavesPointer[0] = 0.25
        wave.masterWavesPointer[0] = -0.5
        exchange.publish(channelCount: 1)

        var observedPeak: Float = 0
        XCTAssertTrue(exchange.withLatestSnapshot(channelCount: 1) {
            peaks, _, _ in observedPeak = peaks[0]
        })
        XCTAssertEqual(observedPeak, 0.75)

        var repeatedWave: Float = 0
        XCTAssertFalse(exchange.withLatestSnapshot(channelCount: 1) {
            _, waves, _ in repeatedWave = waves[0]
        })
        XCTAssertEqual(repeatedWave, 0.25,
                       "stehende Scope-Daten bleiben weiterhin lesbar")

        exchange.beginRenderBlock(channelCount: 1)
        vu.pointer[0] = 0.5
        exchange.publish(channelCount: 1)
        XCTAssertTrue(exchange.withLatestSnapshot(channelCount: 1) { _, _, _ in })
    }

    /// Der Endtransition-Snapshot wird komplett geschrieben, bevor das
    /// atomare Signal sichtbar wird. Der Leser nimmt Frame/Position/Zeile vor
    /// dem Freigeben des Slots auf; dadurch kann kein gemischtes Wertepaar aus
    /// zwei aufeinanderfolgenden Transitionen entstehen.
    func testEndTransitionSnapshotReleaseAcquireStressStaysConsistent() {
        let state = RealtimePlaybackState()
        let count: UInt64 = 10_000
        let mismatch = LockFreeAtomicUInt64(.max)
        let producerDone = expectation(description: "snapshot producer")
        let consumerDone = expectation(description: "snapshot consumer")

        DispatchQueue.global(qos: .userInitiated).async {
            for value in 0..<count {
                while state.endReached {}
                state.publishEndTransition(
                    frame: value,
                    position: Int(value),
                    row: Int(value * 2))
            }
            producerDone.fulfill()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var expected: UInt64 = 0
            while expected < count {
                guard let snapshot = state.consumeEndTransition() else { continue }
                if snapshot.frame != expected
                    || snapshot.position != Int(expected)
                    || snapshot.row != Int(expected * 2) {
                    mismatch.storeRelaxed(snapshot.frame)
                    break
                }
                expected += 1
            }
            consumerDone.fulfill()
        }

        wait(for: [producerDone, consumerDone], timeout: 10)
        XCTAssertEqual(mismatch.loadRelaxed(), .max)
        XCTAssertFalse(state.endReached)
    }

    /// B00+D02 aus Zeile 0 ist vorwärts innerhalb derselben Order, kein Songende.
    func testPositionJumpToCurrentOrderKeepsTheCombinedBreakRow() throws {
        let empty = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        let emptyRow = Row(notes: [Note](repeating: empty, count: 4))
        var rows = [Row](repeating: emptyRow, count: 64)
        rows[0] = Row(notes: [Note(instrument: 0, period: 0, effectId: 0x0B, effectData: 0),
                             Note(instrument: 0, period: 0, effectId: 0x0D, effectData: 2), empty, empty])
        let mod = Mod(name: "same-order", length: 2, patternTable: [0, 1],
                      instruments: [nil], patterns: [Pattern(rows: rows),
                          Pattern(rows: [Row](repeating: emptyRow, count: 64))], channelCount: 4)
        let (block, state, hold) = makeBlockAndState(mod: mod, sampleRate: 8_000)
        let buffer = StereoRenderBuffer(capacity: 961)
        block(961, buffer.left, buffer.right)
        XCTAssertEqual(state.position, 0)
        XCTAssertEqual(state.rowIndex, 2)
        XCTAssertFalse(state.endReached)
        let wav = try ModuleRenderer.renderWavData(mod: mod, sampleRate: 8_000,
            maxDurationSeconds: 20, normalize: false)
        XCTAssertEqual((wav.count - 44) / 4, 121_920, "127 Zeilen bis zum natürlichen Songende")
        withExtendedLifetime(hold) {}
    }

    func testBackwardPositionJumpRecordsItsOwnTargetAsLoopPoint() {
        let empty = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        func effect(_ id: Int, _ data: Int) -> Note {
            Note(instrument: 0, period: 0, effectId: id, effectData: data)
        }
        func emptyRow() -> Row { Row(notes: [Note](repeating: empty, count: 4)) }

        // Position 0: vier leere Zeilen. Position 1, Zeile 0: B00 (zurueck auf
        // Position 0) zusammen mit D02 (dort Zeile 2).
        let pattern0 = Pattern(rows: (0..<4).map { _ in emptyRow() })
        let pattern1 = Pattern(rows: [
            Row(notes: [effect(0x0B, 0), effect(0x0D, 2), empty, empty]),
            emptyRow(), emptyRow(), emptyRow()
        ])
        let mod = Mod(
            name: "bxx-loop",
            length: 2,
            patternTable: [0, 1],
            instruments: [nil],
            patterns: [pattern0, pattern1],
            channelCount: 4
        )

        let (block, state, hold) = makeBlockAndState(mod: mod)
        // Bewusst ein anderer Neustartpunkt: Nur so zeigt der Test, dass die Uhr
        // wirklich das Sprungziel nimmt und nicht `restartPosition`.
        state.restartPosition = 1
        let buffer = StereoRenderBuffer(capacity: 256)
        for _ in 0..<200 { block(256, buffer.left, buffer.right) }   // ~1,2 s

        XCTAssertTrue(state.endReached || state.endReachedFrame != .max,
                      "der rueckwaerts gerichtete Bxx-Sprung muss als Songende gelten")
        XCTAssertEqual(state.endReachedPosition, 0, "Ziel des Bxx-Sprungs, nicht restartPosition")
        XCTAssertEqual(state.endReachedRow, 2, "Dxx setzt die Zielzeile des Sprungs")
        withExtendedLifetime(hold) {}
    }

    func testLoopElapsedTimeIncludesFramesRenderedSinceTransition() {
        XCTAssertEqual(
            RenderEngine.elapsedFramesAfterLoopTransition(
                loopStartFrames: 4_000,
                transitionFrame: 100_000,
                renderedFrame: 101_470),
            5_470)
    }

    func testMuteSoloAtomicStressAllowsConcurrentRenderReads() {
        let voice = DSPChannel(index: 1)
        let pattern = ITPatternChannelState(channelVolume: 64)
        let readerReady = LockFreeAtomicUInt64(0)
        let producerDone = LockFreeAtomicUInt64(0)
        let observed = LockFreeAtomicUInt64(.max)
        let producer = expectation(description: "mute writer")
        let consumer = expectation(description: "mute reader")

        DispatchQueue.global(qos: .userInitiated).async {
            while readerReady.loadAcquire() == 0 {}
            for value in 0..<20_000 {
                let muted = value.isMultiple(of: 2)
                let soloed = value.isMultiple(of: 3)
                voice.isMuted = muted
                voice.isSoloed = soloed
                pattern.isMuted = muted
                pattern.isSoloed = soloed
            }
            producerDone.storeRelease(1)
            producer.fulfill()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            readerReady.storeRelease(1)
            repeat {
                let bits = (voice.isMuted ? UInt64(1) : 0)
                    | (voice.isSoloed ? UInt64(2) : 0)
                    | (pattern.isMuted ? UInt64(4) : 0)
                    | (pattern.isSoloed ? UInt64(8) : 0)
                observed.storeRelaxed(bits)
            } while producerDone.loadAcquire() == 0
            consumer.fulfill()
        }

        wait(for: [producer, consumer], timeout: 10)
        XCTAssertNotEqual(observed.loadRelaxed(), .max)
        XCTAssertFalse(voice.isMuted)
        XCTAssertFalse(voice.isSoloed)
        XCTAssertFalse(pattern.isMuted)
        XCTAssertFalse(pattern.isSoloed)
    }

    // Mute und Solo liegen bei IT am logischen Pattern-Kanal, bei allen anderen
    // Formaten an der Stimme. Setzen und Lesen muessen denselben Traeger
    // treffen — sonst schaltet die Oberflaeche den einen stumm und liest den
    // anderen aus, und der M/S-Schalter zeigt etwas anderes an, als zu hoeren
    // ist. Die Auswahl lag frueher in vier Funktionen getrennt vor.
#if canImport(AVFoundation) && canImport(Combine)
    @MainActor
    func testMuteAndSoloReadBackWhatWasSet() throws {
        let coordinator = ModPlayerCoordinator()
        coordinator.setMod(try ModParser.parse(data: makeMod(effectId: 0, effectData: 0)))

        XCTAssertFalse(coordinator.isMuted(channelIndex: 0))
        XCTAssertFalse(coordinator.isSoloed(channelIndex: 0))

        coordinator.toggleMute(channelIndex: 0)
        XCTAssertTrue(coordinator.isMuted(channelIndex: 0))
        XCTAssertFalse(coordinator.isMuted(channelIndex: 1), "nur der gewaehlte Kanal")
        XCTAssertFalse(coordinator.isSoloed(channelIndex: 0), "Mute darf Solo nicht mitsetzen")

        coordinator.toggleSolo(channelIndex: 2)
        XCTAssertTrue(coordinator.isSoloed(channelIndex: 2))
        XCTAssertFalse(coordinator.isMuted(channelIndex: 2), "Solo darf Mute nicht mitsetzen")

        coordinator.toggleMute(channelIndex: 0)
        XCTAssertFalse(coordinator.isMuted(channelIndex: 0))

        // Indizes ausserhalb des Kanalbereichs bleiben wirkungslos statt zu
        // beenden.
        coordinator.toggleMute(channelIndex: -1)
        coordinator.toggleMute(channelIndex: 999)
        XCTAssertFalse(coordinator.isMuted(channelIndex: -1))
        XCTAssertFalse(coordinator.isSoloed(channelIndex: 999))
    }

    /// Eine vorab ermittelte Spieldauer wird uebernommen statt neu berechnet.
    ///
    /// Hintergrund (2026-08-23): Die Dauerprobe taktet den Sequencer einmal
    /// komplett durch und ist bei einem grossen Modul der teuerste Teil des
    /// Ladens. `setMod` laeuft auf dem MainActor, also rechnet die iPhone-App
    /// sie im Hintergrund aus und reicht sie herein. Dieser Test haelt beide
    /// Haelften des Vertrags fest: ohne Angabe wird gerechnet, mit Angabe wird
    /// der uebergebene Wert genommen.
    @MainActor
    func testPrecomputedDurationIsUsedAsGiven() {
        let mod = ModParser.generateDemoMod()
        let computed = RenderEngine.sequencedDuration(of: mod)
        XCTAssertGreaterThan(computed, 0, "Das Demomodul muss eine messbare Dauer haben")

        let withoutHint = ModPlayerCoordinator()
        withoutHint.setMod(mod)
        XCTAssertEqual(withoutHint.visualizerState.totalDuration, computed, accuracy: 0.0001)

        // Ein bewusst falscher Wert belegt, dass die Angabe wirklich gewinnt —
        // mit dem korrekten Wert waere der Test nicht unterscheidbar.
        let withHint = ModPlayerCoordinator()
        withHint.setMod(mod, precomputedDuration: computed + 42)
        XCTAssertEqual(withHint.visualizerState.totalDuration, computed + 42, accuracy: 0.0001)
    }

    /// Die Bildrate der Visualisierungen wird auf 1…60 Hz geklemmt.
    ///
    /// Hintergrund (2026-08-23): Die Bildrate ist seit 1.6.10 einstellbar. 0 Hz
    /// ergaebe ein Timer-Intervall von unendlich, ein sehr grosser Wert einen
    /// Timer, der den MainActor flutet — beides waere aus einer verstellten
    /// Voreinstellung heraus erreichbar.
    func testVisualizerIntervalIsClampedToASensibleRange() {
        let interval = ModPlayerCoordinator.visualizerUpdateInterval
        XCTAssertEqual(interval(60, true), 1.0 / 60, accuracy: 0.00001)
        XCTAssertEqual(interval(15, true), 1.0 / 15, accuracy: 0.00001)
        XCTAssertEqual(interval(.nan, true), 1.0 / 60, accuracy: 0.00001)
        XCTAssertEqual(interval(30, true), 1.0 / 30.0, accuracy: 0.00001)
        XCTAssertEqual(interval(10, true), 0.1, accuracy: 0.00001)
        XCTAssertEqual(interval(0, true), 1.0, accuracy: 0.00001, "0 Hz wird auf 1 Hz geklemmt")
        XCTAssertEqual(interval(-5, true), 1.0, accuracy: 0.00001)
        XCTAssertEqual(interval(1000, true), 1.0 / 60.0, accuracy: 0.00001, "Obergrenze 60 Hz")
        XCTAssertEqual(interval(30, false), 0.2, accuracy: 0.00001,
                       "Im Kompaktmodus bleibt es bei 5 Hz, unabhaengig von der Einstellung")
    }
#endif
}
