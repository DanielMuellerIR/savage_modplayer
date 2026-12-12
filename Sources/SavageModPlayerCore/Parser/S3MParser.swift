import Foundation

// Parser für ScreamTracker-3-Module (.s3m). Übersetzt das S3M-Format in das
// interne Mod-Datenmodell: Noten werden als Halbton-Keys (Note.key) abgelegt,
// Buchstaben-Effekte auf ProTracker-IDs bzw. ModuleEffect.*-IDs gemappt.
// Der DSP spielt S3M dann über das ST3-Periodenmodell (s3mMode) ab.
//
// Bewusste Vereinfachungen (dokumentiert, betreffen nur seltene Module):
// - AdLib-Instrumente (Typ >= 2) werden als stille Instrumente geladen.
// - Stereo-Samples nutzen nur den linken Kanal, 16-Bit-Samples werden auf
//   8 Bit reduziert (High-Byte) — passend zur 8-Bit-Engine des Players.
// - Qxy (Retrigger) ignoriert den Volume-Modifier x.
// - Txy mit x < 2 (Tempo-Slide) und "Fast Volume Slides" (ST3.00) fehlen.
public class S3MParser {
    public enum ParserError: Error, LocalizedError, Equatable {
        case fileTooSmall
        case invalidSignature
        case emptySong
        case noChannels
        case unsupportedDimensions(String)
        case resourceLimit(String)
        case corruptInstrument(String)
        case corruptPattern(String)
        case truncatedSample(Int)

        public var errorDescription: String? {
            switch self {
            case .fileTooSmall:
                return PresentationLanguage.current.text(
                    "Datei zu klein für ein gültiges S3M-Modul.",
                    "File is too small to be a valid S3M module.")
            case .invalidSignature:
                return PresentationLanguage.current.text(
                    "Keine SCRM-Signatur — kein ScreamTracker-3-Modul.",
                    "Missing SCRM signature. This is not a Scream Tracker 3 module.")
            case .emptySong:
                return PresentationLanguage.current.text(
                    "Leeres S3M-Modul: keine abspielbaren Songpositionen.",
                    "Empty S3M module: no playable song positions.")
            case .noChannels:
                return PresentationLanguage.current.text(
                    "S3M-Modul ohne aktive PCM-Kanäle.",
                    "S3M module has no active PCM channels.")
            case .unsupportedDimensions(let detail):
                return PresentationLanguage.current.text(
                    "Nicht unterstützte S3M-Abmessungen: \(detail).",
                    "Unsupported S3M dimensions: \(detail).")
            case .resourceLimit(let detail):
                return PresentationLanguage.current.text(
                    "S3M-Modul überschreitet das sichere Ressourcenlimit: \(detail).",
                    "S3M module exceeds the resource limit: \(detail).")
            case .corruptInstrument(let detail):
                return PresentationLanguage.current.text(
                    "Beschädigtes S3M-Instrument: \(detail).",
                    "Invalid S3M instrument: \(detail).")
            case .corruptPattern(let detail):
                return PresentationLanguage.current.text(
                    "Beschädigtes S3M-Pattern: \(detail).",
                    "Invalid S3M pattern: \(detail).")
            case .truncatedSample(let instrument):
                return PresentationLanguage.current.text(
                    "Abgeschnittenes S3M-Sample in Instrument \(instrument).",
                    "Truncated S3M sample in instrument \(instrument).")
            }
        }
    }

    // Scream Tracker 3 hält diese Tabellen bewusst klein. Die Limits werden
    // geprüft, bevor Pointertabellen, Pattern-Grids oder PCM-Puffer entstehen.
    private static let maxOrders = 256
    private static let maxInstruments = 99
    private static let maxPatterns = 100
    private static let maxPatternCells = maxPatterns * 64 * 32
    private static let maxPCMFrames = 32 * 1_024 * 1_024

    // Schneller Vorab-Check für den Format-Dispatch (ModuleLoader).
    public static func canParse(data: Data) -> Bool {
        guard data.count >= 0x60 else { return false }
        let base = data.startIndex
        return data[base + 0x2C] == 0x53 && data[base + 0x2D] == 0x43
            && data[base + 0x2E] == 0x52 && data[base + 0x2F] == 0x4D // "SCRM"
    }

    public static func parse(data: Data) throws -> Mod {
        // Wie ModParser adressiert dieser Parser Dateioffsets direkt (func byte
        // liest data[o], subdata(in: 0..<28)) und setzt damit startIndex 0
        // voraus — siehe `Data.rebasedToZero`. Ohne Slice kostet das nichts.
        let data = data.rebasedToZero
        guard data.count >= 0x60 else { throw ParserError.fileTooSmall }
        guard canParse(data: data) else { throw ParserError.invalidSignature }

        // Little-Endian-Leser mit Bounds-Guard (korrupte Dateien liefern 0
        // statt zu crashen; die Struktur-Checks unten fangen den Rest).
        func byte(_ o: Int) -> Int { o >= 0 && o < data.count ? Int(data[o]) : 0 }
        func word(_ o: Int) -> Int { byte(o) | (byte(o + 1) << 8) }
        func dword(_ o: Int) -> Int { word(o) | (word(o + 2) << 16) }

        // ---- Header ----
        let nameBytes = data.subdata(in: 0..<28).filter { $0 != 0 }
        let name = (String(bytes: nameBytes, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let ordNum = word(0x20)
        let insNum = word(0x22)
        let patNum = word(0x24)
        let cwtv = word(0x28)           // "created with tracker version", z.B. 0x1320 = ST 3.20
        let ffi = word(0x2A)            // 1 = signed Samples (alt), 2 = unsigned
        let globalVolume = byte(0x30)
        let initialSpeed = byte(0x31)
        let initialTempo = byte(0x32)
        let masterVolume = byte(0x33)   // Bit 7 = Stereo
        let defaultPanFlag = byte(0x35) // 0xFC = Pan-Sektion vorhanden

        guard ordNum <= maxOrders else {
            throw ParserError.unsupportedDimensions("\(ordNum) Orders (Maximum \(maxOrders))")
        }
        guard insNum <= maxInstruments else {
            throw ParserError.unsupportedDimensions(PresentationLanguage.current.text(
                "\(insNum) Instrumente (Maximum \(maxInstruments))",
                "\(insNum) instruments (maximum \(maxInstruments))"))
        }
        guard patNum <= maxPatterns else {
            throw ParserError.unsupportedDimensions("\(patNum) Patterns (Maximum \(maxPatterns))")
        }
        let (instrumentPointerBytes, instrumentPointerOverflow) = insNum.multipliedReportingOverflow(by: 2)
        let (patternPointerBytes, patternPointerOverflow) = patNum.multipliedReportingOverflow(by: 2)
        let (afterOrders, orderOverflow) = 0x60.addingReportingOverflow(ordNum)
        let (afterInstruments, instrumentOverflow) = afterOrders.addingReportingOverflow(instrumentPointerBytes)
        let (tableEnd, tableOverflow) = afterInstruments.addingReportingOverflow(patternPointerBytes)
        guard !instrumentPointerOverflow, !patternPointerOverflow, !orderOverflow,
              !instrumentOverflow, !tableOverflow, tableEnd <= data.count else {
            throw ParserError.fileTooSmall
        }

        // ---- Kanal-Settings (32 Bytes ab 0x40) ----
        // Werte 0..15 sind PCM-Kanäle (0-7 = Links 1-8, 8-15 = Rechts 1-8),
        // 16..31 AdLib, 255 unbenutzt. Wir spielen nur PCM-Kanäle und
        // verdichten sie auf ein kompaktes 0..N-1-Layout.
        var channelMap = [Int](repeating: -1, count: 32)
        var channelIsRight = [Bool]()
        var channelCount = 0
        for i in 0..<32 {
            let setting = byte(0x40 + i)
            if setting < 16 {
                channelMap[i] = channelCount
                channelIsRight.append(setting >= 8)
                channelCount += 1
            }
        }
        guard channelCount > 0 else { throw ParserError.noChannels }

        let (patternTable, orderMap) = try parseOrders(data[0x60..<afterOrders], patternCount: patNum)

        // ---- Parapointer ----
        let instParaOffset = 0x60 + ordNum
        let patParaOffset = instParaOffset + insNum * 2

        // ---- Default-Panning ----
        // Mono: alles Mitte. Stereo: L/R nach Kanal-Setting. Eine Pan-Sektion
        // (dp == 0xFC, 32 Bytes hinter den Pattern-Parapointern) übersteuert.
        let stereo = (masterVolume & 0x80) != 0
        var pannings = (0..<channelCount).map { i -> Float in
            stereo ? (channelIsRight[i] ? 0.8 : 0.2) : 0.5
        }
        var payloadFloor = tableEnd
        if defaultPanFlag == 0xFC {
            let panOffset = patParaOffset + patNum * 2
            let (panEnd, panOverflow) = panOffset.addingReportingOverflow(32)
            guard !panOverflow, panEnd <= data.count else {
                throw ParserError.fileTooSmall
            }
            payloadFloor = panEnd
            for i in 0..<32 {
                let target = channelMap[i]
                guard target >= 0 else { continue }
                let p = byte(panOffset + i)
                if p & 0x20 != 0 {
                    pannings[target] = Float(p & 0x0F) / 15.0
                }
            }
        }

        // ---- Instrumente ----
        var instruments: [Instrument?] = [nil]
        var totalPCMFrames = 0
        for i in 0..<insNum {
            let paragraph = word(instParaOffset + i * 2)
            if paragraph == 0 {
                // Null ist der dokumentierte leere Instrument-Slot. Erst bei
                // einem echten Parapointer darf ein Header gelesen werden.
                instruments.append(Instrument(
                    index: i + 1, name: "", length: 0, finetune: 0,
                    volume: 0, repeatOffset: 0, repeatLength: 0, bytes: [],
                    isLooped: false
                ))
                continue
            }
            let off = paragraph * 16
            // Ein nichtleerer Pointer muss einen kompletten 80-Byte-Header
            // hinter den Haupttabellen (und einer deklarierten Pan-Sektion)
            // bezeichnen. Der bisherige Null-lesende Helfer machte aus einem
            // abgeschnittenen Pointer still ein leeres Instrument.
            guard off >= payloadFloor, off <= data.count - 0x50 else {
                throw ParserError.corruptInstrument(
                    PresentationLanguage.current.text(
                        "Instrument \(i + 1): Header-Pointer liegt ausserhalb der Datei",
                        "instrument \(i + 1): header pointer is outside the file"))
            }
            let type = byte(off)
            let hasSCRS = byte(off + 0x4C) == 0x53 && byte(off + 0x4D) == 0x43
                && byte(off + 0x4E) == 0x52 && byte(off + 0x4F) == 0x53

            let instNameBytes = (0..<28).map { UInt8(byte(off + 0x30 + $0)) }.filter { $0 != 0 }
            let instName = (String(bytes: instNameBytes, encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if type == 1, !hasSCRS {
                throw ParserError.corruptInstrument(PresentationLanguage.current.text(
                    "Instrument \(i + 1): SCRS-Signatur fehlt",
                    "instrument \(i + 1): SCRS signature is missing"))
            }
            guard type == 1 else {
                // Leer-/AdLib-Instrument: Platzhalter, damit die Indizes stimmen.
                instruments.append(Instrument(
                    index: i + 1, name: instName, length: 0, finetune: 0,
                    volume: 0, repeatOffset: 0, repeatLength: 0, bytes: [],
                    isLooped: false
                ))
                continue
            }

            let memseg = (byte(off + 0x0D) << 16) | word(off + 0x0E)
            let sampleOffset = memseg * 16
            let length = dword(off + 0x10)
            var loopStart = dword(off + 0x14)
            var loopEnd = dword(off + 0x18)
            let volume = min(64, byte(off + 0x1C))
            let flags = byte(off + 0x1F) // 1 = Loop, 2 = Stereo, 4 = 16 Bit
            var c2spd = dword(off + 0x20)
            if c2spd <= 0 { c2spd = 8363 }

            let is16Bit = (flags & 4) != 0
            let bytesPerSample = is16Bit ? 2 : 1
            let sampleChannelCount = (flags & 2) != 0 ? 2 : 1
            let (bytesPerFrame, frameSizeOverflow) = bytesPerSample
                .multipliedReportingOverflow(by: sampleChannelCount)
            let (sampleByteCount, sampleSizeOverflow) = length
                .multipliedReportingOverflow(by: bytesPerFrame)
            let (sampleEnd, sampleEndOverflow) = sampleOffset
                .addingReportingOverflow(sampleByteCount)
            guard length == 0 || sampleOffset >= payloadFloor else {
                throw ParserError.corruptInstrument(
                    PresentationLanguage.current.text(
                        "Instrument \(i + 1): Sample-Pointer liegt im Dateikopf",
                        "instrument \(i + 1): sample pointer is inside the file header"))
            }
            guard length == 0 || (
                    !frameSizeOverflow && !sampleSizeOverflow && !sampleEndOverflow
                    && sampleOffset >= 0 && sampleEnd <= data.count
                  ) else {
                throw ParserError.truncatedSample(i + 1)
            }

            let (newTotalPCMFrames, pcmOverflow) = totalPCMFrames.addingReportingOverflow(length)
            guard !pcmOverflow, newTotalPCMFrames <= maxPCMFrames else {
                throw ParserError.resourceLimit(PresentationLanguage.current.text(
                    "mehr als \(maxPCMFrames) dekodierte PCM-Frames",
                    "more than \(maxPCMFrames) decoded PCM frames"))
            }
            totalPCMFrames = newTotalPCMFrames

            var bytes = [Int8]()
            bytes.reserveCapacity(length)
            for s in 0..<length {
                let raw: Int
                if is16Bit {
                    // 16 Bit -> 8 Bit: High-Byte des Little-Endian-Words.
                    raw = byte(sampleOffset + s * 2 + 1)
                } else {
                    raw = byte(sampleOffset + s)
                }
                // ffi == 2: unsigned PCM -> signed umklappen. ffi == 1 (alte
                // signed Module) bleibt unverändert.
                let signed = ffi == 2 ? raw ^ 0x80 : raw
                bytes.append(Int8(bitPattern: UInt8(signed & 0xFF)))
            }

            loopEnd = min(loopEnd, length)
            loopStart = min(loopStart, length)
            let repeatLength = max(0, loopEnd - loopStart)
            let isLooped = (flags & 1) != 0 && repeatLength > 0

            instruments.append(Instrument(
                index: i + 1,
                name: instName,
                length: bytes.count,
                finetune: 0,
                volume: volume,
                repeatOffset: loopStart,
                repeatLength: repeatLength,
                bytes: bytes,
                isLooped: isLooped,
                c2spd: c2spd
            ))
        }

        // ---- Patterns (gepackt) ----
        let emptyNote = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        let (patternCells, patternCellOverflow) = patNum.multipliedReportingOverflow(by: 64 * channelCount)
        guard !patternCellOverflow, patternCells <= maxPatternCells else {
            throw ParserError.resourceLimit(PresentationLanguage.current.text(
                "zu viele Pattern-Zellen",
                "too many pattern cells"))
        }
        var patterns = [Pattern]()
        patterns.reserveCapacity(patNum)
        for p in 0..<patNum {
            let para = word(patParaOffset + p * 2)
            var grid = (0..<64).map { _ in [Note](repeating: emptyNote, count: channelCount) }

            if para > 0 {
                let packedStart = para * 16
                guard packedStart >= payloadFloor else {
                    throw ParserError.corruptPattern(
                        PresentationLanguage.current.text(
                            "Pattern \(p): Pointer liegt im Dateikopf",
                            "pattern \(p): pointer is inside the file header"))
                }
                // Das Zwei-Byte-Längenfeld deklariert die Gesamtlänge des
                // gepackten Patterns INKLUSIVE der beiden Längenbytes. Diese
                // Grenze gilt für JEDEN Feldzugriff — sonst liest ein
                // abgeschnittenes Pattern Sample- oder Folgedaten als Events
                // und scannt bei bis zu 100 Patterns wiederholt große Teile
                // einer präparierten Datei.
                let declaredLength = word(packedStart)
                // 64 Zeilen brauchen mindestens 64 Terminator-Bytes plus das
                // Längenfeld; weniger kann strukturell kein volles Pattern sein.
                guard declaredLength >= 2 + 64, packedStart + declaredLength <= data.count else {
                    throw ParserError.corruptPattern(
                        PresentationLanguage.current.text(
                            "Pattern \(p): deklarierte Länge \(declaredLength) passt nicht zur Datei",
                            "pattern \(p): declared length \(declaredLength) does not fit the file"))
                }
                let dataEnd = packedStart + declaredLength
                var pos = packedStart + 2
                var row = 0
                while row < 64 {
                    // Fehlende Zeilen vor dem deklarierten Ende sind Korruption,
                    // kein stilles "Rest bleibt leer".
                    guard pos < dataEnd else {
                        throw ParserError.corruptPattern(
                            PresentationLanguage.current.text(
                                "Pattern \(p): endet nach Zeile \(row) statt 64",
                                "pattern \(p): ends after row \(row) instead of row 64"))
                    }
                    let what = byte(pos); pos += 1
                    if what == 0 {
                        row += 1
                        continue
                    }
                    // Benötigte Bytes aus den Flag-Bits ableiten und die Grenze
                    // VOR dem Lesen prüfen.
                    var needed = 0
                    if what & 32 != 0 { needed += 2 }
                    if what & 64 != 0 { needed += 1 }
                    if what & 128 != 0 { needed += 2 }
                    guard pos + needed <= dataEnd else {
                        throw ParserError.corruptPattern(
                            PresentationLanguage.current.text(
                                "Pattern \(p): Event in Zeile \(row) überschreitet die Pattern-Grenze",
                                "pattern \(p): event at row \(row) exceeds the pattern boundary"))
                    }
                    var noteByte = 255
                    var instByte = 0
                    var volByte = -1
                    var cmd = 0
                    var info = 0
                    if what & 32 != 0 {
                        noteByte = byte(pos)
                        instByte = byte(pos + 1)
                        pos += 2
                    }
                    if what & 64 != 0 {
                        volByte = byte(pos)
                        pos += 1
                    }
                    if what & 128 != 0 {
                        cmd = byte(pos)
                        info = byte(pos + 1)
                        pos += 2
                    }

                    let target = channelMap[what & 31]
                    guard target >= 0 else { continue }

                    let key: Int
                    switch noteByte {
                    case 255: key = -1                                  // keine Note
                    case 254: key = Note.keyCut                         // ^^
                    default: key = (noteByte >> 4) * 12 + (noteByte & 0x0F)
                    }

                    let (effectId, effectData) = translateEffect(
                        cmd: cmd,
                        info: info,
                        orderMap: orderMap,
                        songEnd: patternTable.count)

                    grid[row][target] = Note(
                        instrument: instByte,
                        period: 0,
                        effectId: effectId,
                        effectData: effectData,
                        key: key,
                        volume: volByte >= 0 ? min(64, volByte) : -1,
                        effectPresent: effectId != 0 || effectData != 0
                    )
                }
            }

            patterns.append(Pattern(rows: grid.map { Row(notes: $0) }))
        }

        return Mod(
            name: name,
            length: patternTable.count,
            patternTable: patternTable,
            instruments: instruments,
            patterns: patterns,
            channelCount: channelCount,
            format: .s3m,
            initialSpeed: initialSpeed > 0 ? initialSpeed : 6,
            initialTempo: initialTempo >= 32 ? initialTempo : 125,
            initialGlobalVolume: normalizedGlobalVolume(globalVolume, createdWithTracker: cwtv),
            channelPannings: pannings
        )
    }

    // Header-Global-Volume: Der Spezifikationsbereich ist 0...64 und gilt
    // wörtlich — auch 0 (ein bewusst stumm startender Song). Einzige,
    // dokumentierte Realwelt-Ausnahme (so auch in OpenMPT, Beispiel
    // DARKNESS.S3M von Purple Motion, ST 3.00): Scream Tracker vor 3.20
    // schrieb 0 häufig als "nicht gesetzt", dort gilt weiter volle
    // Lautstärke. Werte über 64 werden wie bisher auf 64 geklemmt.
    static func normalizedGlobalVolume(_ raw: Int, createdWithTracker cwtv: Int) -> Int {
        let clamped = min(max(0, raw), 64)
        if clamped == 0, cwtv < 0x1320 { return 64 }
        return clamped
    }

    // S3M-Buchstaben-Effekt (cmd 1 = A, 2 = B, …) auf interne Effekt-IDs
    // übersetzen. Nicht abbildbare/exotische Effekte werden zu (0, 0) = kein
    // Effekt.
    private static func translateEffect(
        cmd: Int,
        info: Int,
        orderMap: [Int],
        songEnd: Int
    ) -> (Int, Int) {
        switch cmd {
        case 1: // Axx: Set Speed (Ticks/Zeile)
            return (ModuleEffect.setSpeed, info)
        case 2: // Bxx: Position Jump — durch die gefilterte Order-Liste remappen
            let target = info < orderMap.count ? orderMap[info] : songEnd
            return (0x0B, target)
        case 3: // Cxx: Pattern Break (Zielzeile als BCD, wie MOD Dxx)
            return (0x0D, info)
        case 4: // Dxy: Volume Slide (inkl. Fine-Slides + Memory)
            return (ModuleEffect.volumeSlideS3M, info)
        case 5: // Exx: Portamento Down
            return (ModuleEffect.portaDownS3M, info)
        case 6: // Fxx: Portamento Up
            return (ModuleEffect.portaUpS3M, info)
        case 7: // Gxx: Tone Portamento (DSP skaliert x4 im s3mMode)
            return (0x03, info)
        case 8: // Hxy: Vibrato
            return (0x04, info)
        case 9: // Ixy: Tremor
            return (ModuleEffect.tremor, info)
        case 10: // Jxy: Arpeggio
            return (0x00, info)
        case 11: // Kxy: Vibrato + Volume Slide
            return (0x06, info)
        case 12: // Lxy: Tone Portamento + Volume Slide
            return (0x05, info)
        case 15: // Oxx: Sample Offset
            return (0x09, info)
        case 17: // Qxy: Retrigger alle y Ticks (Volume-Modifier x entfällt)
            let y = info & 0x0F
            return y > 0 ? (0xE9, y) : (0, 0)
        case 18: // Rxy: Tremolo
            return (0x07, info)
        case 19: // Sxy: Extended
            let sub = (info >> 4) & 0x0F
            let x = info & 0x0F
            switch sub {
            case 0x8: return (0xE8, x)  // Panning (16 Stufen)
            case 0xB: return (0xE6, x)  // Pattern Loop
            case 0xC: return (0xEC, x)  // Note Cut auf Tick x
            case 0xD: return (0xED, x)  // Note Delay bis Tick x
            case 0xE: return (0xEE, x)  // Pattern Delay
            default: return (0, 0)
            }
        case 20: // Txx: Set Tempo (BPM); x < 2 wäre Tempo-Slide (unsupported)
            return (ModuleEffect.setTempo, info)
        case 21: // Uxy: Fine Vibrato
            return (ModuleEffect.fineVibrato, info)
        case 22: // Vxx: Global Volume
            return (ModuleEffect.globalVolume, info)
        case 24: // Xxx: Panning 0..0x80; 0xA4 = Surround (als Mitte behandelt)
            if info == 0xA4 { return (0x08, 128) }
            return (0x08, min(255, info * 2))
        default:
            return (0, 0)
        }
    }

    private static func parseOrders(_ orders: Data, patternCount patNum: Int) throws -> ([Int], [Int]) {
        let ordNum = orders.count
        // ---- Order-Liste ----
        // 254 (++) = Skip-Marker, 255 (--) = Ende. Skip-Marker werden entfernt,
        // beim ersten Endmarker ist die Liste wirklich zu Ende;
        // damit Bxx (Position Jump) weiter stimmt, merken wir uns pro
        // Original-Index den Ziel-Index in der gefilterten Liste.
        var patternTable = [Int]()
        var rawIsSkip = [Bool](repeating: false, count: ordNum)
        var effectiveOrderCount = ordNum
        for i in 0..<ordNum {
            let v = Int(orders[orders.startIndex + i])
            if v == 255 {
                effectiveOrderCount = i
                break
            } else if v == 254 {
                rawIsSkip[i] = true
            } else {
                // Anders als 254/255 ist jeder andere Wert ein echter
                // Pattern-Verweis. Ein Index ausserhalb der deklarierten
                // Pattern-Tabelle ist strukturelle Korruption und darf nicht
                // als 64 Zeilen Stille weitergereicht werden.
                guard v < patNum else {
                    throw ParserError.corruptPattern(
                        PresentationLanguage.current.text(
                            "Order \(i) verweist auf nicht deklariertes Pattern \(v)",
                            "order \(i) references undeclared pattern \(v)"))
                }
                patternTable.append(v)
            }
        }
        guard !patternTable.isEmpty else { throw ParserError.emptySong }

        // orderMap[original] = Index in patternTable; Skip-Marker zeigen auf
        // den nächsten echten Eintrag. Der Endmarker, der Rest dahinter und
        // Sprungziele ausserhalb der Order-Liste zeigen auf `length`: Der
        // Sequencer behandelt das als Songende statt als Sprung zu Position 0.
        var orderMap = [Int](repeating: patternTable.count, count: max(1, ordNum))
        var filtered = 0
        for i in 0..<effectiveOrderCount {
            orderMap[i] = min(filtered, patternTable.count)
            if !rawIsSkip[i] { filtered += 1 }
        }
        return (patternTable, orderMap)
    }

}
