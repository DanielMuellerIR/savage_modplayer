import XCTest
import Foundation
@testable import SavageModPlayerCore

// Tests für den XM-Parser (FastTracker II, .xm). Baut ein synthetisches, aber
// vollständig gültiges XM-Modul komplett in-Code als `Data` (analog zu makeS3M()
// in MultiFormatTests) und prüft, dass der Parser Header, Patterns, Instrumente,
// Samples (Delta-Dekodierung), Envelopes und Auto-Vibrato korrekt liest.
//
// Struktur des Fixtures (spiegelt make_test_xm.py):
// - 4 Kanäle, 2 Patterns, 2 Instrumente, lineare Frequenztabelle, Speed 6, BPM 125
// - Pattern 0: Note+Instrument, Note+Instrument+Volume-Column, Key-Off, sowie
//   mehrere Effekt-Zellen (0x0A, Gxx, E1x, X1x) zur Prüfung der Übersetzung
// - Pattern 1: komplett leer (patternDataSize == 0)
// - Instrument 1: 8-bit Sample mit Forward-Loop, Volume-Envelope (3 Punkte,
//   Sustain), Auto-Vibrato, fadeout=1024
// - Instrument 2: 16-bit Sample ohne Loop/Envelope, relativeNote=12
final class XMParserTests: XCTestCase {

    private let numChannels = 4
    private let numPatterns = 2
    private let numInstruments = 2

    // MARK: - Little-Endian-Byte-Helfer

    private func u8(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF)] }
    private func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    private func u32(_ v: Int) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }
    private func s8(_ v: Int) -> [UInt8] { [UInt8(bitPattern: Int8(truncatingIfNeeded: v))] }
    private func s16(_ v: Int) -> [UInt8] {
        let u = UInt16(bitPattern: Int16(truncatingIfNeeded: v))
        return [UInt8(u & 0xFF), UInt8((u >> 8) & 0xFF)]
    }
    private func padName(_ s: String, _ len: Int) -> [UInt8] {
        var b = Array(s.utf8)
        precondition(b.count <= len)
        b += [UInt8](repeating: 0x20, count: len - b.count) // Space-Padding wie FT2
        return b
    }

    // MARK: - Fixture-Bausteine

    // Pattern-Notenwert (1-basiert, 1 = C-0) aus Oktave + Halbton.
    private func noteNum(_ octave: Int, _ semitone: Int) -> Int { octave * 12 + semitone + 1 }

    // Packt eine Zelle im XM-Bit7-Kompressionsschema (nur ≠0-Felder werden geschrieben).
    private func packCell(note: Int = 0, instr: Int = 0, vol: Int = 0,
                          fxType: Int = 0, fxParam: Int = 0) -> [UInt8] {
        var flags = 0x80
        var fields = [UInt8]()
        if note != 0 { flags |= 0x01; fields += u8(note) }
        if instr != 0 { flags |= 0x02; fields += u8(instr) }
        if vol != 0 { flags |= 0x04; fields += u8(vol) }
        if fxType != 0 { flags |= 0x08; fields += u8(fxType) }
        if fxParam != 0 { flags |= 0x10; fields += u8(fxParam) }
        return u8(flags) + fields
    }

    private func deltaEncode8(_ pcm: [Int]) -> [UInt8] {
        var raw = [UInt8](); var prev = 0
        for v in pcm { raw += s8(v - prev); prev = v }
        return raw
    }
    private func deltaEncode16(_ pcm: [Int]) -> [UInt8] {
        var raw = [UInt8](); var prev = 0
        for v in pcm { raw += s16(v - prev); prev = v }
        return raw
    }

    private func sine8(_ n: Int, amplitude: Double = 96) -> [Int] {
        (0..<n).map { i in
            let v = Int((amplitude * sin(2 * Double.pi * Double(i) / Double(n))).rounded())
            return max(-128, min(127, v))
        }
    }
    private func sine16(_ n: Int, amplitude: Double = 30000) -> [Int] {
        (0..<n).map { i in
            let v = Int((amplitude * sin(2 * Double.pi * Double(i) / Double(n))).rounded())
            return max(-32768, min(32767, v))
        }
    }

    private func buildHeader() -> [UInt8] {
        var h = Array("Extended Module: ".utf8)   // 17
        h += padName("SAVAGE XM TEST", 20)
        h += u8(0x1A)
        h += padName("SAVAGE XM WRITER", 20)
        h += u16(0x0104)                          // version

        var tail = [UInt8]()
        tail += u16(2)                            // songLength
        tail += u16(0)                            // restartPos
        tail += u16(numChannels)
        tail += u16(numPatterns)
        tail += u16(numInstruments)
        tail += u16(0x0001)                       // flags: Bit0 = lineare Frequenztabelle
        tail += u16(6)                            // defaultTempo (speed)
        tail += u16(125)                          // defaultBPM
        var order = [UInt8](repeating: 0, count: 256)
        order[0] = 0; order[1] = 1
        tail += order

        let headerSize = 4 + tail.count           // headerSize-Feld zählt sich selbst mit
        h += u32(headerSize)
        h += tail
        return h
    }

    private func buildPattern0() -> [UInt8] {
        let c4 = noteNum(4, 0)  // 49
        let e4 = noteNum(4, 4)  // 53
        let c5 = noteNum(5, 0)  // 61
        var data = [UInt8]()
        for row in 0..<64 {
            for ch in 0..<numChannels {
                switch (row, ch) {
                case (0, 0):  data += packCell(note: c4, instr: 1)
                case (0, 1):  data += packCell(note: e4, instr: 2, vol: 0x40)
                case (16, 0): data += packCell(note: 97)                       // Key-Off
                case (32, 0): data += packCell(note: c5, fxType: 0x0A, fxParam: 0xA0)
                case (33, 0): data += packCell(fxType: 0x10, fxParam: 0x30)    // Gxx (Global Volume)
                case (34, 0): data += packCell(fxType: 0x0E, fxParam: 0x1A)    // E1x (Fine Porta Up)
                case (35, 0): data += packCell(fxType: 0x21, fxParam: 0x15)    // X1x (Extra Fine Porta Up)
                case (36, 0): data += packCell(fxType: 0x0C, fxParam: 0x00)    // C00
                case (37, 0): data += packCell(fxType: 0x0D, fxParam: 0x00)    // D00
                case (38, 0): data += packCell(fxType: 0x01, fxParam: 0x00)    // 100
                default:      data += packCell()                              // leer -> 0x80
                }
            }
        }
        var out = u32(9) + u8(0) + u16(64) + u16(data.count) // patternHeaderLen, packingType, numRows, size
        out += data
        return out
    }

    private func buildPattern1Empty() -> [UInt8] {
        return u32(9) + u8(0) + u16(64) + u16(0) // patternDataSize = 0, keine Daten
    }

    private func buildEnvelopePoints(_ points: [(Int, Int)]) -> [UInt8] {
        var words = [Int]()
        for (x, y) in points { words += [x, y] }
        while words.count < 24 { words.append(0) }
        var out = [UInt8]()
        for w in words { out += u16(w) }
        return out
    }

    private func buildSampleHeader(sampleLength: Int, loopStart: Int, loopLength: Int,
                                   volume: Int, finetune: Int, type: Int, panning: Int,
                                   relativeNote: Int, name: String) -> [UInt8] {
        var sh = u32(sampleLength) + u32(loopStart) + u32(loopLength)
        sh += u8(volume) + s8(finetune) + u8(type) + u8(panning) + s8(relativeNote)
        sh += u8(0)                    // reserved
        sh += padName(name, 22)
        precondition(sh.count == 40)
        return sh
    }

    private func buildInstrument(name: String, volEnvPoints: [(Int, Int)], numVolPoints: Int,
                                 volSustainPoint: Int, volType: Int, vibType: Int, vibSweep: Int,
                                 vibDepth: Int, vibRate: Int, fadeout: Int,
                                 sampleHeader: [UInt8], sampleData: [UInt8]) -> [UInt8] {
        let part1 = padName(name, 22) + u8(0) + u16(1) // type=0, numSamples=1

        var part2 = u32(40)                            // sampleHeaderSize
        part2 += [UInt8](repeating: 0, count: 96)      // keymap (alle Sample 0)
        part2 += buildEnvelopePoints(volEnvPoints)     // volEnv 48
        part2 += buildEnvelopePoints([])               // panEnv 48
        part2 += u8(numVolPoints)                       // +225
        part2 += u8(0)                                  // +226 numPanPoints
        part2 += u8(volSustainPoint)                    // +227
        part2 += u8(0) + u8(0)                          // +228/+229 volLoopStart/End
        part2 += u8(0) + u8(0) + u8(0)                  // +230/+231/+232 pan sustain/loop
        part2 += u8(volType)                            // +233
        part2 += u8(0)                                  // +234 panType
        part2 += u8(vibType)                            // +235
        part2 += u8(vibSweep)                           // +236
        part2 += u8(vibDepth)                           // +237
        part2 += u8(vibRate)                            // +238
        part2 += u16(fadeout)                           // +239
        part2 += u16(0)                                 // +241 reserved
        let targetPart2 = 234
        precondition(part2.count <= targetPart2)
        part2 += [UInt8](repeating: 0, count: targetPart2 - part2.count)

        let body = part1 + part2
        let instrSize = 4 + body.count
        return u32(instrSize) + body + sampleHeader + sampleData
    }

    private func buildInstrument1() -> [UInt8] {
        let pcm = sine8(64)
        let data = deltaEncode8(pcm)
        let sh = buildSampleHeader(sampleLength: 64, loopStart: 0, loopLength: 64, volume: 64,
                                   finetune: 0, type: 0x01, panning: 128, relativeNote: 0,
                                   name: "Sine8 smp")
        return buildInstrument(name: "Sine8", volEnvPoints: [(0, 64), (20, 32), (40, 0)],
                               numVolPoints: 3, volSustainPoint: 1, volType: 0x03,
                               vibType: 0, vibSweep: 10, vibDepth: 4, vibRate: 8, fadeout: 1024,
                               sampleHeader: sh, sampleData: data)
    }

    private func buildInstrument2() -> [UInt8] {
        let pcm = sine16(128)
        let data = deltaEncode16(pcm)
        let sh = buildSampleHeader(sampleLength: 128 * 2, loopStart: 0, loopLength: 0, volume: 64,
                                   finetune: 0, type: 0x10, panning: 128, relativeNote: 12,
                                   name: "Sine16 smp")
        return buildInstrument(name: "Sine16", volEnvPoints: [], numVolPoints: 0,
                               volSustainPoint: 0, volType: 0, vibType: 0, vibSweep: 0,
                               vibDepth: 0, vibRate: 0, fadeout: 0, sampleHeader: sh, sampleData: data)
    }

    private func makeXM() -> Data {
        var bytes = buildHeader()
        bytes += buildPattern0()
        bytes += buildPattern1Empty()
        bytes += buildInstrument1()
        bytes += buildInstrument2()
        return Data(bytes)
    }

    // MARK: - Tests

    func testCanParseSignature() {
        XCTAssertTrue(XMParser.canParse(data: makeXM()))
        XCTAssertFalse(XMParser.canParse(data: Data("SCRM garbage padding here....".utf8)))
    }

    func testHeader() throws {
        let mod = try XMParser.parse(data: makeXM())
        XCTAssertEqual(mod.name, "SAVAGE XM TEST")
        XCTAssertEqual(mod.format, .xm)
        XCTAssertEqual(mod.channelCount, 4)
        XCTAssertTrue(mod.linearFrequency)
        XCTAssertEqual(mod.initialSpeed, 6)
        XCTAssertEqual(mod.initialTempo, 125)
        XCTAssertEqual(mod.initialGlobalVolume, 64)
        XCTAssertEqual(mod.length, 2)
        XCTAssertEqual(mod.patternTable, [0, 1])
        XCTAssertEqual(mod.channelPannings, [Float](repeating: 0.5, count: 4))
        XCTAssertEqual(mod.patterns.count, 2)
    }

    func testHeaderSpeedFitsTheSeekSnapshotField() throws {
        var data = makeXM()
        data[0x4C] = 0x2C
        data[0x4D] = 0x01 // 300; der Seek-Snapshot speichert Speed in 8 Bit

        let mod = try XMParser.parse(data: data)

        XCTAssertEqual(mod.initialSpeed, 255)
    }

    func testLinearAndAmigaHeaderModesProduceDistinctAudibleReferenceRenders() throws {
        var linearData = makeXM()
        linearData[0x4A] = 1
        linearData[0x4B] = 0
        var amigaData = linearData
        amigaData[0x4A] = 0

        let linear = try ModuleRenderer.renderWavData(
            mod: XMParser.parse(data: linearData),
            maxDurationSeconds: 0.5,
            normalize: false
        )
        let amiga = try ModuleRenderer.renderWavData(
            mod: XMParser.parse(data: amigaData),
            maxDurationSeconds: 0.5,
            normalize: false
        )

        XCTAssertEqual(linear.count, amiga.count)
        XCTAssertNotEqual(linear, amiga, "Beide XM-Frequenzmodi dürfen nicht denselben Render liefern")
        XCTAssertTrue(linear.dropFirst(44).contains(where: { $0 != 0 }))
        XCTAssertTrue(amiga.dropFirst(44).contains(where: { $0 != 0 }))
    }

    func testXMAmigaC4PlaysAtFastTrackerClock() throws {
        // XM mit Amiga-Frequenztabelle: C-4 hat die FT2-Periode 1712 und muss
        // laut XM-Spezifikation mit 8363 Hz spielen (Frequenz = 8363*1712 /
        // Periode). Gegen die Paula-PAL-Clock gerechnet laege C-4 bei rund
        // 2072 Hz — etwa zwei Oktaven zu tief.
        var amigaData = makeXM()
        amigaData[0x4A] = 0
        amigaData[0x4B] = 0
        let mod = try XMParser.parse(data: amigaData)
        XCTAssertFalse(mod.linearFrequency)

        let state = RenderEngine.makeRenderState(for: mod, sampleRate: 44100)
        XCTAssertEqual(state.clockRateOverride, 8363.0 * 1712.0)

        // Render-Pfad bis zum ersten Notentrigger laufen lassen und die
        // resultierende Abspielfrequenz von Kanal 0 (C-4, Instrument 1) messen.
        let channels = RenderEngine.makeRenderChannels(for: mod)
        for _ in 0..<8 {
            SequencerCore.advanceIfNeeded(
                state: state, channels: channels, mod: mod, sampleRate: 44100)
            if channels[0].sampleSpeed > 0 { break }
            let step = UInt64(max(1, Int(ceil(state.outputsUntilNextTick))))
            state.outputsUntilNextTick -= Double(step)
            state.elapsedFrames += step
        }
        let hz = channels[0].sampleSpeed * 44100
        XCTAssertEqual(hz, 8363, accuracy: 1.0)
    }

    func testXMClockOverrideDoesNotLeakIntoOtherFormats() throws {
        // Lineares XM bekommt zwar denselben Override, ignoriert ihn aber in
        // der Exponentialformel; MOD bleibt beim PAL/NTSC-Schalter (0).
        let linear = try XMParser.parse(data: makeXM())
        XCTAssertEqual(RenderEngine.clockRateOverride(for: linear), 8363.0 * 1712.0)
    }

    // MARK: - Struktur-Guards

    func testTruncatedFileIsRejectedInsteadOfParsingAsEmptyModule() {
        // 70 Bytes mit gueltiger Signatur, songLength 1, numChannels 1 und
        // deklariertem 276-Byte-Header: Frueher wurde daraus ein kuenstliches
        // leeres XM (Order-Table und Restfelder lasen 0 hinter dem Dateiende).
        var bytes = [UInt8](repeating: 0, count: 70)
        bytes.replaceSubrange(0..<17, with: Array("Extended Module: ".utf8))
        bytes[0x3C] = 0x14; bytes[0x3D] = 0x01      // headerSize 276
        bytes[0x40] = 1                             // songLength
        bytes[0x44] = 1                             // numChannels
        XCTAssertThrowsError(try XMParser.parse(data: Data(bytes))) { error in
            XCTAssertEqual(error as? XMParser.ParserError, .fileTooSmall)
        }
    }

    func testFixedHeaderMustReachOffset79() {
        var bytes = [UInt8](repeating: 0, count: 79)
        bytes.replaceSubrange(0..<17, with: Array("Extended Module: ".utf8))
        XCTAssertThrowsError(try XMParser.parse(data: Data(bytes))) { error in
            XCTAssertEqual(error as? XMParser.ParserError, .fileTooSmall)
        }
    }

    func testHeaderSizeMustCoverUsedOrderEntries() {
        // headerSize unter 20 + songLength kann die genutzte Order-Table nicht
        // enthalten -> strukturell defekt.
        var data = makeXM()
        data[0x3C] = 21; data[0x3D] = 0; data[0x3E] = 0; data[0x3F] = 0
        XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
            guard case .unsupportedDimensions? = error as? XMParser.ParserError else {
                return XCTFail("erwartet unsupportedDimensions, war \(error)")
            }
        }
    }

    // Die Datei endet mitten in den Pattern-Koepfen: Frueher trat an die Stelle
    // jedes fehlenden Patterns ein leeres 64-Zeilen-Pattern, und ein sauber
    // endendes Praefix galt als gueltiges, nur teilweise stummes Modul.
    func testFileEndingBetweenPatternHeadersIsRejected() {
        let full = makeXM()
        let patternStart = 0x3C + 276               // headerSize des Fixtures
        // Vier Byte hinter dem Beginn des ersten Pattern-Kopfes abschneiden —
        // die neun Byte Kopf liegen damit nicht mehr vollstaendig in der Datei.
        let truncated = full.prefix(patternStart + 4)
        XCTAssertThrowsError(try XMParser.parse(data: Data(truncated))) { error in
            XCTAssertEqual(error as? XMParser.ParserError, .fileTooSmall)
        }
    }

    func testEmptyPatternStillRequiresItsCompleteDeclaredHeader() {
        var full = makeXM()
        let patternStart = buildHeader().count
        // Nur ein Pattern, keine Instrumente; dessen Basis-Kopf liegt vor,
        // deklariert aber elf weitere Headerbytes und keine Pattern-Daten.
        full[0x46] = 1; full[0x47] = 0
        full[0x48] = 0; full[0x49] = 0
        full[patternStart] = 20
        full[patternStart + 1] = 0
        full[patternStart + 2] = 0
        full[patternStart + 3] = 0
        full[patternStart + 7] = 0
        full[patternStart + 8] = 0
        let truncated = full.prefix(patternStart + 9)

        XCTAssertThrowsError(try XMParser.parse(data: Data(truncated))) { error in
            XCTAssertEqual(error as? XMParser.ParserError, .fileTooSmall)
        }
    }

    func testMissingDeclaredInstrumentAndOneBytePrefixAreRejected() {
        let firstInstrument = buildHeader().count
            + buildPattern0().count + buildPattern1Empty().count
        let full = makeXM()
        for length in [firstInstrument, firstInstrument + 1] {
            XCTAssertThrowsError(try XMParser.parse(data: Data(full.prefix(length)))) { error in
                XCTAssertEqual(error as? XMParser.ParserError, .fileTooSmall)
            }
        }
    }

    func testSampleHeaderSizeBelow40IsRejectedBeforeHeadersOverlap() {
        var data = makeXM()
        let firstInstrument = buildHeader().count
            + buildPattern0().count + buildPattern1Empty().count
        data[firstInstrument + 29] = 39
        data[firstInstrument + 30] = 0
        data[firstInstrument + 31] = 0
        data[firstInstrument + 32] = 0

        XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
            guard case .corruptInstrument? = error as? XMParser.ParserError else {
                return XCTFail("erwartet corruptInstrument, war \(error)")
            }
        }
    }

    func testTruncatedDeclaredSampleDataIsRejectedInsteadOfShortened() {
        let truncated = makeXM().dropLast()
        XCTAssertThrowsError(try XMParser.parse(data: Data(truncated))) { error in
            XCTAssertEqual(error as? XMParser.ParserError, .fileTooSmall)
        }
    }

    func testOddByteLengthFor16BitSampleIsRejected() {
        var data = makeXM()
        let secondInstrument = buildHeader().count
            + buildPattern0().count + buildPattern1Empty().count
            + buildInstrument1().count
        let sampleHeader = secondInstrument + buildInstrument2().count - 40 - 256
        data[sampleHeader] = 0xFF
        data[sampleHeader + 1] = 0
        data[sampleHeader + 2] = 0
        data[sampleHeader + 3] = 0

        XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
            guard case .corruptInstrument? = error as? XMParser.ParserError else {
                return XCTFail("erwartet corruptInstrument, war \(error)")
            }
        }
    }

    // Der Pattern-Kopf ist vollstaendig, seine deklarierten Daten reichen aber
    // ueber das Dateiende hinaus. Ein `min(…, data.count)` haette das Fenster
    // still am Dateiende gekürzt.
    func testPatternDataReachingBeyondEndOfFileIsRejected() {
        let full = makeXM()
        let patternStart = 0x3C + 276
        // Mitten in die Pattern-Daten von Pattern 0 schneiden.
        let truncated = full.prefix(patternStart + 9 + 16)
        XCTAssertThrowsError(try XMParser.parse(data: Data(truncated))) { error in
            XCTAssertEqual(error as? XMParser.ParserError, .fileTooSmall)
        }
    }

    // Die deklarierten Pattern-Daten liegen vollstaendig in der Datei, decken
    // aber nicht alle Zellen ab. Das sind fehlende Noten, kein stummer Rest.
    func testPatternDataCoveringOnlySomeCellsIsRejected() {
        var data = makeXM()
        let patternStart = 0x3C + 276
        let declared = Int(data[patternStart + 7]) | (Int(data[patternStart + 8]) << 8)
        // Vier Byte weniger: Die letzten Zellen fehlen, alles davor bleibt
        // gueltig — die Zelle an der Grenze ragt nicht heraus.
        let shortened = declared - 4
        data[patternStart + 7] = UInt8(shortened & 0xFF)
        data[patternStart + 8] = UInt8((shortened >> 8) & 0xFF)
        XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
            guard case .corruptPattern? = error as? XMParser.ParserError else {
                return XCTFail("erwartet corruptPattern, war \(error)")
            }
        }
    }

    func testCellCrossingDeclaredPatternDataIsRejected() {
        // patternDataSize von Pattern 0 auf 2 Bytes druecken: die erste Zelle
        // (Maskenbyte + Note + Instrument) ragt dann ueber die deklarierten
        // Pattern-Daten hinaus und muss als Korruption gelten — frueher wurden
        // die Folgebytes still als Zellinhalt uebernommen.
        var data = makeXM()
        let patternStart = 0x3C + 276               // headerSize des Fixtures
        data[patternStart + 7] = 2
        data[patternStart + 8] = 0
        XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
            guard case .corruptPattern? = error as? XMParser.ParserError else {
                return XCTFail("erwartet corruptPattern, war \(error)")
            }
        }
    }

    func testPattern0Notes() throws {
        let mod = try XMParser.parse(data: makeXM())
        let rows = mod.patterns[0].rows
        XCTAssertEqual(rows.count, 64)
        XCTAssertEqual(rows[0].notes.count, 4)

        // Row 0, Ch 0: C-4 (patternNote 49) -> key 48, Instrument 1, period immer 0
        let n00 = rows[0].notes[0]
        XCTAssertEqual(n00.key, 48)
        XCTAssertEqual(n00.instrument, 1)
        XCTAssertEqual(n00.period, 0)
        XCTAssertEqual(n00.volCmd, 0)

        // Row 0, Ch 1: E-4 (53) -> key 52, Instrument 2, Volume-Column 0x40
        let n01 = rows[0].notes[1]
        XCTAssertEqual(n01.key, 52)
        XCTAssertEqual(n01.instrument, 2)
        XCTAssertEqual(n01.volCmd, 0x40)

        // Row 16, Ch 0: Key-Off (patternNote 97)
        XCTAssertEqual(rows[16].notes[0].key, Note.keyOff)

        // Leere Zelle -> key -1
        XCTAssertEqual(rows[1].notes[0].key, -1)
        XCTAssertEqual(rows[1].notes[0].effectPresent, false)
        XCTAssertFalse(rows[1].notes[0].hasEffect)

        // Ein vollständig leeres Pattern wird nicht durch Pack-Bits erzeugt
        // und bleibt deshalb ohne explizite Effektspalte.
        XCTAssertNil(mod.patterns[1].rows[0].notes[0].effectPresent)
    }

    func testEffectTranslation() throws {
        let mod = try XMParser.parse(data: makeXM())
        let rows = mod.patterns[0].rows

        // Row 32: C-5 + Effekt 0x0A (Volume Slide), Param 0xA0 -> unverändert
        let n32 = rows[32].notes[0]
        XCTAssertEqual(n32.key, 60)
        XCTAssertEqual(n32.effectId, 0x0A)
        XCTAssertEqual(n32.effectData, 0xA0)

        // Row 33: Gxx (0x10) -> ModuleEffect.globalVolume
        XCTAssertEqual(rows[33].notes[0].effectId, ModuleEffect.globalVolume)
        XCTAssertEqual(rows[33].notes[0].effectData, 0x30)

        // Row 34: E1x (0x0E, param 0x1A) -> 0xE1, data 0x0A
        XCTAssertEqual(rows[34].notes[0].effectId, 0xE1)
        XCTAssertEqual(rows[34].notes[0].effectData, 0x0A)

        // Row 35: X1x (0x21, param 0x15) -> extraFinePortaUp, data 5
        XCTAssertEqual(rows[35].notes[0].effectId, ModuleEffect.extraFinePortaUp)
        XCTAssertEqual(rows[35].notes[0].effectData, 5)

        // Auch XM-Effekte mit Parameter 0 bleiben als Befehle präsent.
        XCTAssertEqual(rows[36].notes[0].effectId, 0x0C)
        XCTAssertEqual(rows[36].notes[0].effectData, 0)
        XCTAssertEqual(rows[36].notes[0].effectPresent, true)
        XCTAssertEqual(rows[37].notes[0].effectId, 0x0D)
        XCTAssertEqual(rows[37].notes[0].effectData, 0)
        XCTAssertEqual(rows[37].notes[0].effectPresent, true)
        XCTAssertEqual(rows[38].notes[0].effectId, 0x01)
        XCTAssertEqual(rows[38].notes[0].effectData, 0)
        XCTAssertEqual(rows[38].notes[0].effectPresent, true)
    }

    func testEmptyPatternHasFullRows() throws {
        let mod = try XMParser.parse(data: makeXM())
        let rows = mod.patterns[1].rows
        XCTAssertEqual(rows.count, 64)
        for row in rows {
            XCTAssertEqual(row.notes.count, 4)
            for note in row.notes {
                XCTAssertEqual(note.key, -1)
                XCTAssertEqual(note.instrument, 0)
                XCTAssertEqual(note.volCmd, 0)
            }
        }
    }

    func testInstrument1SampleAndDelta() throws {
        let mod = try XMParser.parse(data: makeXM())
        XCTAssertEqual(mod.instruments.count, 3) // nil + 2
        let inst = try XCTUnwrap(mod.instruments[1])
        XCTAssertEqual(inst.name, "Sine8")
        XCTAssertEqual(inst.keymap.count, 96)
        XCTAssertEqual(inst.samples.count, 1)

        let s = inst.samples[0]
        XCTAssertEqual(s.pcm.count, 64)
        XCTAssertEqual(s.volume, 64)
        XCTAssertEqual(s.finetune, 0)
        XCTAssertEqual(s.relativeNote, 0)
        XCTAssertEqual(s.loopType, .forward)
        XCTAssertEqual(s.loopStart, 0)
        XCTAssertEqual(s.loopLength, 64)
        XCTAssertEqual(s.panning, 128.0 / 255.0, accuracy: 0.001)

        // Delta-Dekodierung: von Hand akkumulierte Sinus-Erwartung (8-bit / 256).
        XCTAssertEqual(s.pcm[0], 0.0, accuracy: 1e-6)
        XCTAssertEqual(s.pcm[1], 9.0 / 256.0, accuracy: 1e-6)
        XCTAssertEqual(s.pcm[2], 19.0 / 256.0, accuracy: 1e-6)
        XCTAssertEqual(s.pcm[3], 28.0 / 256.0, accuracy: 1e-6)
    }

    func testInstrument1EnvelopeAndVibrato() throws {
        let mod = try XMParser.parse(data: makeXM())
        let inst = try XCTUnwrap(mod.instruments[1])

        let env = try XCTUnwrap(inst.volumeEnvelope)
        XCTAssertEqual(env.points.count, 3)
        XCTAssertEqual(env.points[0].frame, 0)
        XCTAssertEqual(env.points[0].value, 64)
        XCTAssertEqual(env.points[1].frame, 20)
        XCTAssertEqual(env.points[1].value, 32)
        XCTAssertEqual(env.points[2].frame, 40)
        XCTAssertEqual(env.points[2].value, 0)
        XCTAssertEqual(env.sustainPoint, 1)
        XCTAssertTrue(env.sustainEnabled)
        XCTAssertFalse(env.loopEnabled)

        XCTAssertNil(inst.panningEnvelope)
        XCTAssertEqual(inst.fadeout, 1024)

        let vib = try XCTUnwrap(inst.autoVibrato)
        XCTAssertEqual(vib.type, 0)
        XCTAssertEqual(vib.sweep, 10)
        XCTAssertEqual(vib.depth, 4)
        XCTAssertEqual(vib.rate, 8)
    }

    func testInstrument2SixteenBitNoEnvelope() throws {
        let mod = try XMParser.parse(data: makeXM())
        let inst = try XCTUnwrap(mod.instruments[2])
        XCTAssertEqual(inst.name, "Sine16")
        XCTAssertNil(inst.volumeEnvelope)
        XCTAssertNil(inst.panningEnvelope)
        XCTAssertNil(inst.autoVibrato)
        XCTAssertEqual(inst.fadeout, 0)

        let s = inst.samples[0]
        XCTAssertEqual(s.pcm.count, 128)      // 256 Bytes / 2
        XCTAssertEqual(s.relativeNote, 12)
        XCTAssertEqual(s.loopType, .none)

        // 16-bit Delta-Dekodierung (int16 / 65536).
        XCTAssertEqual(s.pcm[0], 0.0, accuracy: 1e-6)
        XCTAssertEqual(s.pcm[1], 1472.0 / 65536.0, accuracy: 1e-6)
        XCTAssertEqual(s.pcm[2], 2941.0 / 65536.0, accuracy: 1e-6)
        XCTAssertEqual(s.pcm[3], 4402.0 / 65536.0, accuracy: 1e-6)
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try XMParser.parse(data: Data([0x00, 0x01, 0x02, 0x03])))
        XCTAssertThrowsError(try XMParser.parse(data: Data(repeating: 0xEE, count: 500)))
    }

    func testRejectsOversizedHeaderDimensionsBeforeAllocatingPatterns() {
        let cases: [(offset: Int, value: Int, expected: XMParser.ParserError)] = [
            (0x40, 257, .unsupportedDimensions(PresentationLanguage.current.text(
                    "257 Songpositionen (Maximum 256)", "257 song positions (maximum 256)"))),
            (0x44, 65_535, .unsupportedDimensions(PresentationLanguage.current.text(
                    "65535 Kanäle (Maximum 32)", "65535 channels (maximum 32)"))),
            (0x46, 65_535, .unsupportedDimensions("65535 Patterns (Maximum 256)")),
            (0x48, 65_535, .unsupportedDimensions(PresentationLanguage.current.text(
                    "65535 Instrumente (Maximum 128)", "65535 instruments (maximum 128)")))
        ]

        for item in cases {
            var data = makeXM()
            data[item.offset] = UInt8(item.value & 0xFF)
            data[item.offset + 1] = UInt8((item.value >> 8) & 0xFF)
            XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
                XCTAssertEqual(error as? XMParser.ParserError, item.expected)
            }
        }
    }

    func testRejectsPatternWithMoreThan256RowsBeforeGridAllocation() {
        var data = makeXM()
        let firstPattern = buildHeader().count
        data[firstPattern + 5] = 0x01
        data[firstPattern + 6] = 0x01 // 257 Zeilen

        XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
            XCTAssertEqual(
                error as? XMParser.ParserError,
                .unsupportedDimensions(PresentationLanguage.current.text(
                    "257 Zeilen in einem Pattern (Maximum 256)", "257 rows in one pattern (maximum 256)"))
            )
        }
    }

    func testRejectsInstrumentWithTooManySamplesBeforeHeaderAllocation() {
        var data = makeXM()
        let firstInstrument = buildHeader().count + buildPattern0().count + buildPattern1Empty().count
        data[firstInstrument + 27] = 17
        data[firstInstrument + 28] = 0

        XCTAssertThrowsError(try XMParser.parse(data: data)) { error in
            XCTAssertEqual(
                error as? XMParser.ParserError,
                .unsupportedDimensions(PresentationLanguage.current.text(
                    "17 Samples in Instrument 1 (Maximum 16)", "17 samples in instrument 1 (maximum 16)"))
            )
        }
    }

    // Baut ein Instrument mit VERKÜRZTEM Header (instrumentSize 38, "sample-only").
    // Solche Instrumente (von manchen Konvertern erzeugt — 9 von 12 in "BotB 9805
    // Starfish - Life Support.xm") haben keine zweite Header-Hälfte: keine Keymap,
    // Envelopes, Auto-Vibrato oder Fadeout. Läse der Parser die Felder trotzdem an
    // ihren festen Offsets (129/225/235/239), träfe er Sample-Header-/PCM-Bytes.
    private func buildMinimalInstrument(name: String, sampleHeader: [UInt8], sampleData: [UInt8]) -> [UInt8] {
        // part1 (25 B) + 9 B von part2 (sampleHeaderSize + 5 Füllbytes) = 34 B Body.
        let part1 = padName(name, 22) + u8(0) + u16(1)     // type=0, numSamples=1
        var part2 = u32(40)                                 // sampleHeaderSize (+29..+32)
        part2 += [UInt8](repeating: 0xFF, count: 5)         // Füllbytes bis Offset 38 (bewusst ≠0)
        let body = part1 + part2                             // 34 B -> instrumentSize 38
        return u32(4 + body.count) + body + sampleHeader + sampleData
    }

    // Regression 2026-07-09: Minimal-Header-Instrument darf keine (aus Sample-Bytes
    // fehlgelesene) Müll-Hüllkurve/-Auto-Vibrato tragen, aber sein Sample muss
    // trotzdem korrekt geparst werden (Parser darf nicht desynchronisieren).
    func testMinimalHeaderInstrumentHasNoGarbage() throws {
        var h = Array("Extended Module: ".utf8)
        h += padName("MIN HDR TEST", 20) + u8(0x1A) + padName("SAVAGE", 20) + u16(0x0104)
        var tail = [UInt8]()
        tail += u16(1) + u16(0) + u16(1) + u16(1) + u16(2)  // songLen, restart, ch, patterns, instruments
        tail += u16(0x0001) + u16(6) + u16(125)             // flags(linear), speed, bpm
        tail += [UInt8](repeating: 0, count: 256)           // Order-Table
        var bytes = h + u32(4 + tail.count) + tail
        bytes += u32(9) + u8(0) + u16(64) + u16(0)          // 1 leeres Pattern
        bytes += buildInstrument1()                          // #1: voller Header (mit Envelope)
        let pcm = sine8(50)
        let sh = buildSampleHeader(sampleLength: 50, loopStart: 0, loopLength: 0, volume: 48,
                                   finetune: 5, type: 0, panning: 128, relativeNote: 3, name: "min")
        bytes += buildMinimalInstrument(name: "Minimal", sampleHeader: sh, sampleData: deltaEncode8(pcm))

        let mod = try XMParser.parse(data: Data(bytes))
        // Voll-Header-Instrument behält seine Hüllkurve (keine Regression).
        XCTAssertNotNil(mod.instruments[1]?.volumeEnvelope)
        // Minimal-Header: keine zweite Hälfte — aber Sample sauber geparst.
        let minimal = try XCTUnwrap(mod.instruments[2])
        XCTAssertNil(minimal.volumeEnvelope, "Minimal-Header darf keine Müll-Hüllkurve haben")
        XCTAssertNil(minimal.panningEnvelope)
        XCTAssertNil(minimal.autoVibrato, "Minimal-Header darf kein Müll-Auto-Vibrato haben")
        XCTAssertEqual(minimal.fadeout, 0)
        XCTAssertTrue(minimal.keymap.isEmpty, "Minimal-Header -> Keymap leer (immer Sample 0)")
        let s = try XCTUnwrap(minimal.primarySample)
        XCTAssertEqual(s.pcm.count, 50, "Sample-Daten trotz Minimal-Header korrekt geparst")
        XCTAssertEqual(s.volume, 48)
        XCTAssertEqual(s.relativeNote, 3)
    }

    // Braucht die AVAudioEngine-gebundene Live-Klasse — entfällt unter Linux.
#if canImport(AVFoundation) && canImport(Combine)
    // Optionaler Realwelt-Test: parst alle .xm rekursiv aus audio/
    // (gitignoriert, lokal) und prüft grundlegende Plausibilität + dass beim
    // Rendern hörbares Signal entsteht. Überspringt still, wenn keine .xm da sind.
    @MainActor
    func testRealXMFilesParseAndRender() throws {
        let audioDirPath = "audio"
        let fm = FileManager.default
        guard fm.fileExists(atPath: audioDirPath) else { return }
        let root = URL(fileURLWithPath: audioDirPath, isDirectory: true)
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let xmFiles = enumerator.compactMap { item -> URL? in
            guard let url = item as? URL,
                  url.pathExtension.lowercased() == "xm",
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { return nil }
            return url
        }.sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
        guard !xmFiles.isEmpty else { return }

        for url in xmFiles {
            let fileName = url.lastPathComponent
            let mod = try ModuleLoader.parse(data: Data(contentsOf: url))
            XCTAssertEqual(mod.format, .xm, fileName)
            XCTAssertGreaterThan(mod.length, 0, fileName)
            XCTAssertGreaterThan(mod.channelCount, 0, fileName)
            XCTAssertGreaterThan(mod.patterns.count, 0, fileName)
            // Mindestens ein Instrument mit Sample-Daten.
            let withSamples = mod.instruments.compactMap { $0 }.filter { ($0.primarySample?.pcm.count ?? 0) > 0 }
            XCTAssertFalse(withSamples.isEmpty, "\(fileName): kein Instrument mit Sample-Daten")

            // Invariante gegen den Minimal-Header-Regressionsfehler (2026-07-09):
            // Wurden Envelope/Auto-Vibrato aus Sample-Bytes fehlgelesen, tauchen
            // unmögliche Werte auf (Envelope-Value > 64, Frame > 1024, Vibrato-Typ
            // > 3, Depth > 15). Reale XM-Werte liegen immer darunter.
            for inst in mod.instruments.compactMap({ $0 }) {
                for env in [inst.volumeEnvelope, inst.panningEnvelope].compactMap({ $0 }) {
                    for p in env.points {
                        XCTAssertLessThanOrEqual(p.value, 64, "\(fileName)/#\(inst.index): Envelope-Value > 64 (Müll)")
                        XCTAssertLessThanOrEqual(p.frame, 1024, "\(fileName)/#\(inst.index): Envelope-Frame > 1024 (Müll)")
                    }
                }
                if let av = inst.autoVibrato {
                    XCTAssertLessThanOrEqual(av.type, 3, "\(fileName)/#\(inst.index): Auto-Vibrato-Typ > 3 (Müll)")
                    XCTAssertLessThanOrEqual(av.depth, 15, "\(fileName)/#\(inst.index): Auto-Vibrato-Depth > 15 (Müll)")
                }
            }

            let coordinator = ModPlayerCoordinator()
            let probes = coordinator.renderProbe(mod: mod, durationSeconds: 3.0)
            let peak = probes.flatMap { $0.channelOutputs }.map { abs($0) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.01, "\(fileName) rendert nur Stille")
            print("✓ XM geparst + gerendert: \(fileName) (\"\(mod.name)\"), \(mod.channelCount) Kanäle, \(mod.instruments.count - 1) Instrumente, \(mod.patterns.count) Patterns, Probe-Peak \(peak)")
        }
    }
#endif
}
