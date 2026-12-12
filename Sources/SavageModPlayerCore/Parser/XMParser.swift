import Foundation

// Parser für FastTracker-II-Module (.xm, "Extended Module"). Übersetzt das
// XM-Format in das interne Mod-Datenmodell. Anders als bei MOD/S3M werden
// Noten hier als 0-basierter Halbton-Key (Note.key) abgelegt (period bleibt
// immer 0); Instrumente tragen echte XM-Samples (delta-dekodiert, normalisiert),
// Volume-/Panning-Envelopes, Auto-Vibrato und Fadeout.
//
// Der Aufbau folgt strikt den Längenfeldern der Datei (headerSize,
// patternHeaderLen, patternDataSize, instrumentSize, sampleHeaderSize) — es
// wird NIE über feste Offsets gesprungen, weil reale FT2-Module von den
// Idealwerten abweichen (z. B. headerSize 275 statt 276).
//
// Bewusste Vereinfachungen (dokumentiert):
// - restartPos (Order-Index für Loop-Neustart) wird ignoriert; der Song wrappt
//   wie bei den anderen Formaten auf Position 0.
// - Order-Einträge, die auf ein nicht existierendes Pattern zeigen (Index >=
//   numPatterns), werden auf ein einmalig angehängtes leeres 64-Row-Pattern
//   umgebogen (robust gegen defekte/„Skip"-Order-Tables).
// - Der rohe XM-Volume-Column-Wert wird unverändert in Note.volCmd gelegt (die
//   Auswertung Set-Volume/Slide/Vibrato/Panning macht später der DSP).
public class XMParser {
    public enum ParserError: Error, LocalizedError, Equatable {
        case fileTooSmall
        case invalidSignature
        case emptySong
        case noChannels
        case unsupportedDimensions(String)
        case resourceLimit(String)
        case corruptPattern(String)
        case corruptInstrument(String)

        public var errorDescription: String? {
            switch self {
            case .fileTooSmall:
                return PresentationLanguage.current.text(
                    "Datei zu klein für ein gültiges XM-Modul.",
                    "File is too small to be a valid XM module.")
            case .invalidSignature:
                return PresentationLanguage.current.text(
                    "Kein \"Extended Module: \"-Kennung — kein FastTracker-II-Modul.",
                    "Missing “Extended Module: ” signature. This is not a FastTracker II module.")
            case .emptySong:
                return PresentationLanguage.current.text(
                    "Leeres XM-Modul: keine Songpositionen in der Order-Table.",
                    "Empty XM module: no positions in the order list.")
            case .noChannels:
                return PresentationLanguage.current.text(
                    "XM-Modul ohne Kanäle.",
                    "XM module has no channels.")
            case .unsupportedDimensions(let detail):
                return PresentationLanguage.current.text(
                    "Nicht unterstützte XM-Abmessungen: \(detail).",
                    "Unsupported XM dimensions: \(detail).")
            case .resourceLimit(let detail):
                return PresentationLanguage.current.text(
                    "XM-Modul überschreitet das sichere Ressourcenlimit: \(detail).",
                    "XM module exceeds the resource limit: \(detail).")
            case .corruptPattern(let detail):
                return PresentationLanguage.current.text(
                    "Beschädigtes XM-Pattern: \(detail).",
                    "Invalid XM pattern: \(detail).")
            case .corruptInstrument(let detail):
                return PresentationLanguage.current.text(
                    "Beschädigtes XM-Instrument: \(detail).",
                    "Invalid XM instrument: \(detail).")
            }
        }
    }

    // FastTracker-II-Grenzen plus ein bewusst konservatives PCM-Gesamtbudget.
    // Die Einzelgrenzen verhindern, dass 16-Bit-Headerfelder direkt riesige
    // Swift-Arrays auslösen; das Gesamtbudget begrenzt zusätzlich die Summe
    // vieler formal gültiger Patterns und Samples.
    private static let maxChannels = 32
    private static let maxPatterns = 256
    private static let maxInstruments = 128
    private static let maxRowsPerPattern = 256
    private static let maxSamplesPerInstrument = 16
    private static let maxSamples = maxInstruments * maxSamplesPerInstrument
    private static let maxPatternCells = maxPatterns * maxRowsPerPattern * maxChannels
    private static let maxPCMFrames = 32 * 1_024 * 1_024

    // Schneller Vorab-Check für den Format-Dispatch (ModuleLoader).
    // Prüft die 17-Byte-Signatur "Extended Module: " ab Offset 0.
    public static func canParse(data: Data) -> Bool {
        let sig: [UInt8] = Array("Extended Module: ".utf8) // 17 Bytes
        guard data.count >= sig.count else { return false }
        for i in 0..<sig.count where data[data.startIndex + i] != sig[i] { return false }
        return true
    }

    public static func parse(data: Data) throws -> Mod {
        // Die festen Headerfelder reichen bis einschliesslich Offset 0x4F.
        // Erst danach duerfen die Reader verwendet werden; ihre Nullwerte
        // ausserhalb der Eingabe sind kein Ersatz fuer einen Struktur-Guard.
        guard data.count >= 80 else { throw ParserError.fileTooSmall }
        guard canParse(data: data) else { throw ParserError.invalidSignature }

        let reader = Reader(data: data)

        // ---- Datei-Header (§1) ----
        let name = reader.string(0x11, 20)
        let headerSize = reader.dword(0x3C)          // Größe ab 0x3C; erstes Pattern bei 0x3C + headerSize
        let songLength = reader.word(0x40)
        // restartPos = reader.word(0x42) — bewusst ignoriert (Song wrappt auf 0).
        let numChannels = reader.word(0x44)
        let numPatterns = reader.word(0x46)
        let numInstruments = reader.word(0x48)
        let flags = reader.word(0x4A)
        let linearFrequency = (flags & 1) != 0  // Bit0: 0 = Amiga-Perioden, 1 = linear
        let defaultTempo = reader.word(0x4C)           // "Speed" = Ticks pro Row -> initialSpeed
        let defaultBPM = reader.word(0x4E)             // BPM -> initialTempo

        guard numChannels > 0 else { throw ParserError.noChannels }
        guard songLength > 0 else { throw ParserError.emptySong }
        guard songLength <= 256 else {
            throw ParserError.unsupportedDimensions(PresentationLanguage.current.text(
                "\(songLength) Songpositionen (Maximum 256)",
                "\(songLength) song positions (maximum 256)"))
        }
        guard numChannels <= maxChannels else {
            throw ParserError.unsupportedDimensions(PresentationLanguage.current.text(
                "\(numChannels) Kanäle (Maximum \(maxChannels))",
                "\(numChannels) channels (maximum \(maxChannels))"))
        }
        guard numPatterns <= maxPatterns else {
            throw ParserError.unsupportedDimensions("\(numPatterns) Patterns (Maximum \(maxPatterns))")
        }
        guard numInstruments <= maxInstruments else {
            throw ParserError.unsupportedDimensions(PresentationLanguage.current.text(
                "\(numInstruments) Instrumente (Maximum \(maxInstruments))",
                "\(numInstruments) instruments (maximum \(maxInstruments))"))
        }

        // Struktur-Guards gegen abgeschnittene Header: Die Reader liefern
        // außerhalb der Datei stillschweigend 0 — ohne diese Prüfungen würde
        // ein passend gekürzter Dateirest als künstliches leeres XM
        // akzeptiert statt als strukturell defekt abgelehnt. headerSize muss
        // die festen Felder (20 Byte ab 0x3C) plus die genutzten
        // Order-Einträge abdecken (gestrippte XMs kürzen die Order-Table auf
        // songLength — deshalb nicht pauschal 276 verlangen), und der ganze
        // deklarierte Header muss in der Datei liegen.
        guard headerSize >= 20 + songLength else {
            throw ParserError.unsupportedDimensions(
                PresentationLanguage.current.text(
                    "headerSize \(headerSize) deckt \(songLength) Songpositionen nicht ab",
                    "headerSize \(headerSize) does not cover \(songLength) song positions"))
        }
        _ = try reader.checkedEnd(start: 0x3C, length: headerSize)

        // Order-Table (256 Byte ab 0x50), nur die ersten songLength Einträge gültig.
        var patternTable = (0..<songLength).map { reader.byte(0x50 + $0) }

        var pos = 0x3C + headerSize
        var patterns = try parsePatterns(reader, count: numPatterns, channels: numChannels, position: &pos)

        // Order-Einträge auf nicht existierende Patterns -> ein leeres Pattern.
        let realPatternCount = patterns.count
        if patternTable.contains(where: { $0 < 0 || $0 >= realPatternCount }) {
            let emptyNote = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
            let emptyRow = Row(notes: Array(repeating: emptyNote, count: numChannels))
            let emptyIndex = patterns.count
            patterns.append(Pattern(rows: [Row](repeating: emptyRow, count: 64)))
            patternTable = patternTable.map { ($0 >= 0 && $0 < realPatternCount) ? $0 : emptyIndex }
        }

        let instruments = try parseInstruments(reader, count: numInstruments, position: pos)

        return Mod(
            name: name,
            length: patternTable.count,
            patternTable: patternTable,
            instruments: instruments,
            patterns: patterns,
            channelCount: numChannels,
            format: .xm,
            // Der lockfreie Seek-Snapshot speichert Speed in einem Byte. XM
            // deklariert das Headerfeld zwar als Word, Tracker-Effekte und die
            // uebrigen Formate liefern hier aber hoechstens 255.
            initialSpeed: defaultTempo > 0 ? min(255, defaultTempo) : 6,
            initialTempo: defaultBPM >= 32 ? defaultBPM : 125,
            initialGlobalVolume: 64,
            channelPannings: [Float](repeating: 0.5, count: numChannels), // XM-Kanal-Default = Mitte
            linearFrequency: linearFrequency)
    }


    private struct Reader {
        let data: Data

        // Die Strukturen prüfen ihr deklariertes Fenster vor dem Lesen.
        // Offsets sind auch bei Data-Slices relativ zum Dateianfang.
        func byte(_ o: Int) -> Int {
            guard o >= 0, o < data.count else { return 0 }
            return Int(data[data.startIndex + o])
        }
        func word(_ o: Int) -> Int { byte(o) | (byte(o + 1) << 8) }
        func dword(_ o: Int) -> Int { word(o) | (word(o + 2) << 16) }
        // Signed Byte (finetune, relativeNote): -128..127.
        func sbyte(_ o: Int) -> Int { Int(Int8(bitPattern: UInt8(byte(o) & 0xFF))) }
        // Latin-1-String fester Länge, 0x00/0x20-Padding entfernt.
        func string(_ o: Int, _ len: Int) -> String {
            let bytes = (0..<len).map { UInt8(truncatingIfNeeded: byte(o + $0)) }.filter { $0 != 0 }
            return (String(bytes: bytes, encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Ein einziger ueberlaufgepruefter Fensterhelfer fuer alle variablen
        // XM-Strukturen. Jede deklarierte Laenge wird damit vollstaendig
        // erzwungen, bevor auch nur ein Feld aus ihrem Fenster gelesen wird.
        func checkedEnd(start: Int, length: Int) throws -> Int {
            guard start >= 0, length >= 0 else { throw ParserError.fileTooSmall }
            let (end, overflow) = start.addingReportingOverflow(length)
            guard !overflow, end <= data.count else { throw ParserError.fileTooSmall }
            return end
        }
    }

    private static func parsePatterns(_ reader: Reader, count numPatterns: Int,
                                      channels numChannels: Int, position pos: inout Int) throws -> [Pattern] {
        var patterns = [Pattern]()
        patterns.reserveCapacity(numPatterns)
        var totalPatternCells = 0
        for _ in 0..<numPatterns {
            // Jeder Pattern-Kopf ist mindestens neun Byte lang (Header-Länge 4,
            // Packing 1, Zeilenzahl 2, Datenlänge 2). Liegt er nicht mehr
            // vollständig in der Datei, ist die Datei abgeschnitten. Früher
            // trat an dieser Stelle ein leeres 64-Zeilen-Pattern an seine
            // Stelle — damit galt ein sauber endendes Präfix als gültiges,
            // teilweise stummes Modul.
            guard pos >= 0, pos + 9 <= reader.data.count else { throw ParserError.fileTooSmall }
            let patternHeaderLen = reader.dword(pos)
            guard patternHeaderLen >= 9 else {
                throw ParserError.corruptPattern(
                    PresentationLanguage.current.text(
                        "Pattern-Kopf ist mit \(patternHeaderLen) Byte kuerzer als 9 Byte",
                        "pattern header has \(patternHeaderLen) bytes and requires at least 9"))
            }
            let patternHeaderEnd = try reader.checkedEnd(start: pos, length: patternHeaderLen)
            // let packingType = reader.byte(pos + 4) // immer 0
            var numRows = reader.word(pos + 5)
            let patternDataSize = reader.word(pos + 7)
            if numRows == 0 { numRows = 64 }
            guard numRows <= maxRowsPerPattern else {
                throw ParserError.unsupportedDimensions(
                    PresentationLanguage.current.text(
                        "\(numRows) Zeilen in einem Pattern (Maximum \(maxRowsPerPattern))",
                        "\(numRows) rows in one pattern (maximum \(maxRowsPerPattern))")
                )
            }
            let (cellCount, cellsOverflow) = numRows.multipliedReportingOverflow(by: numChannels)
            let (newTotalCells, totalOverflow) = totalPatternCells.addingReportingOverflow(cellCount)
            guard !cellsOverflow, !totalOverflow, newTotalCells <= maxPatternCells else {
                throw ParserError.resourceLimit(PresentationLanguage.current.text(
                    "zu viele Pattern-Zellen",
                    "too many pattern cells"))
            }
            totalPatternCells = newTotalCells

            // Grid mit Leernoten vorbelegen; belegte Zellen werden überschrieben.
            var grid = (0..<numRows).map { _ in
                [Note](repeating: Note(instrument: 0, period: 0, effectId: 0, effectData: 0), count: numChannels)
            }

            if patternDataSize > 0 {
                let dataStart = patternHeaderEnd
                // Die deklarierten Pattern-Daten müssen VOLLSTÄNDIG in der Datei
                // liegen. Ein `min(…, data.count)` würde das Fenster still am
                // Dateiende kürzen und eine abgeschnittene Datei als gültig
                // durchlassen.
                let dataEnd = try reader.checkedEnd(start: dataStart, length: patternDataSize)
                var cursor = dataStart
                var cell = 0
                while cell < cellCount && cursor < dataEnd {
                    let b = reader.byte(cursor); cursor += 1
                    var patternNote = 0, instr = 0, vol = 0, fxType = 0, fxParam = 0
                    // Benötigte Feldbytes VOR dem Lesen gegen die deklarierte
                    // Pattern-Grenze prüfen: eine Zelle, deren Felder dataEnd
                    // überschreiten würden, läse sonst Bytes der folgenden
                    // Struktur (nächster Pattern-Header, Instrumente) als
                    // Note/Instrument/Effekt ein.
                    let needed: Int
                    if b & 0x80 != 0 {
                        needed = (b & 0x01 != 0 ? 1 : 0) + (b & 0x02 != 0 ? 1 : 0)
                            + (b & 0x04 != 0 ? 1 : 0) + (b & 0x08 != 0 ? 1 : 0)
                            + (b & 0x10 != 0 ? 1 : 0)
                    } else {
                        needed = 4
                    }
                    guard cursor + needed <= dataEnd else {
                        throw ParserError.corruptPattern(
                            PresentationLanguage.current.text(
                                "Zelle \(cell) überschreitet die deklarierten Pattern-Daten",
                                "cell \(cell) exceeds the declared pattern data"))
                    }
                    if b & 0x80 != 0 {
                        // Komprimiert: nur die per Bit markierten Felder folgen.
                        if b & 0x01 != 0 { patternNote = reader.byte(cursor); cursor += 1 }
                        if b & 0x02 != 0 { instr = reader.byte(cursor); cursor += 1 }
                        if b & 0x04 != 0 { vol = reader.byte(cursor); cursor += 1 }
                        if b & 0x08 != 0 { fxType = reader.byte(cursor); cursor += 1 }
                        if b & 0x10 != 0 { fxParam = reader.byte(cursor); cursor += 1 }
                    } else {
                        // Unkomprimiert: gelesenes Byte IST die Note, dann 4 feste Felder.
                        patternNote = b
                        instr = reader.byte(cursor); cursor += 1
                        vol = reader.byte(cursor); cursor += 1
                        fxType = reader.byte(cursor); cursor += 1
                        fxParam = reader.byte(cursor); cursor += 1
                    }

                    let row = cell / numChannels
                    let ch = cell % numChannels
                    grid[row][ch] = makeNote(patternNote: patternNote, instr: instr, vol: vol,
                                             fxType: fxType, fxParam: fxParam)
                    cell += 1
                }
                // Nicht-leere Pattern-Daten müssen ALLE deklarierten Zellen
                // liefern. Endeten sie vorher, fehlen echte Noten — das ist
                // Korruption und kein stummer Rest. (Überschüssige Füllbytes
                // hinter der letzten Zelle bleiben dagegen erlaubt: die
                // Schleife bricht dann über `cell == cellCount` ab.)
                guard cell == cellCount else {
                    throw ParserError.corruptPattern(
                        PresentationLanguage.current.text(
                            "nur \(cell) von \(cellCount) Zellen in den deklarierten Pattern-Daten",
                            "only \(cell) of \(cellCount) cells in the declared pattern data"))
                }
            }

            patterns.append(Pattern(rows: grid.map { Row(notes: $0) }))
            pos = try reader.checkedEnd(start: patternHeaderEnd, length: patternDataSize)
        }
        return patterns
    }

    private static func parseInstruments(_ reader: Reader, count numInstruments: Int,
                                         position: Int) throws -> [Instrument?] {
        var pos = position
        var instruments: [Instrument?] = [nil] // 1-basiert: Index 0 = nil
        var totalSamples = 0
        var totalPCMFrames = 0
        for i in 0..<numInstruments {
            // Auch ein Instrument ohne Samples besitzt den festen 29-Byte-
            // Kopf. Fehlt ein deklariertes Instrument ganz oder teilweise,
            // ist das XM abgeschnitten und darf nicht als stilles Mod laden.
            _ = try reader.checkedEnd(start: pos, length: 29)
            let instrStart = pos
            let instrumentSize = reader.dword(instrStart)
            guard instrumentSize >= 29 else {
                throw ParserError.corruptInstrument(
                    PresentationLanguage.current.text(
                        "Kopf von Instrument \(i + 1) ist kuerzer als 29 Byte",
                        "instrument \(i + 1) header is shorter than 29 bytes"))
            }
            let instrumentEnd = try reader.checkedEnd(start: instrStart, length: instrumentSize)
            let instName = reader.string(instrStart + 4, 22)
            let numSamples = reader.word(instrStart + 27)

            guard numSamples <= maxSamplesPerInstrument else {
                throw ParserError.unsupportedDimensions(
                    PresentationLanguage.current.text(
                        "\(numSamples) Samples in Instrument \(i + 1) (Maximum \(maxSamplesPerInstrument))",
                        "\(numSamples) samples in instrument \(i + 1) (maximum \(maxSamplesPerInstrument))")
                )
            }
            let (newTotalSamples, sampleOverflow) = totalSamples.addingReportingOverflow(numSamples)
            guard !sampleOverflow, newTotalSamples <= maxSamples else {
                throw ParserError.resourceLimit(PresentationLanguage.current.text(
                    "zu viele Samples",
                    "too many samples"))
            }
            totalSamples = newTotalSamples

            if numSamples == 0 {
                // Platzhalter-Instrument: kein Teil-2-Header, keine Samples.
                instruments.append(Instrument(index: i + 1, name: instName, samples: []))
                pos = instrumentEnd
                continue
            }

            // Teil 2 (nur wenn numSamples > 0), Offsets relativ zum Instrument-Start.
            // sampleHeaderSize liegt bei +29 (im minimalen wie im vollen Header).
            guard instrumentSize >= 33 else {
                throw ParserError.corruptInstrument(
                    PresentationLanguage.current.text(
                        "Instrument \(i + 1) mit Samples hat keinen sampleHeaderSize-Wert",
                        "instrument \(i + 1) has samples but no sampleHeaderSize value"))
            }
            let sampleHeaderSize = reader.dword(instrStart + 29)
            guard sampleHeaderSize >= 40 else {
                throw ParserError.corruptInstrument(
                    PresentationLanguage.current.text(
                        "Sample-Kopf in Instrument \(i + 1) ist mit \(sampleHeaderSize) Byte kuerzer als 40 Byte",
                        "instrument \(i + 1) sample header has \(sampleHeaderSize) bytes and requires at least 40"))
            }

            // WICHTIG: Die "zweite Hälfte" des Instrument-Headers (Keymap ab +33,
            // Envelopes ab +129, Envelope-Metadaten +225.., Vibrato +235.., Fadeout
            // +239) ist NUR vorhanden, wenn der Header groß genug ist. FastTracker II
            // schreibt hier 263 Bytes; manche Konverter/Tracker schreiben aber einen
            // "sample-only"-Header von nur 38 Bytes (instrumentSize < 241). Läse man
            // die Felder dann an ihren festen Offsets, träfe man Sample-Header-/PCM-
            // Bytes → absurde Auto-Vibrati (depth 229), Envelope-Punkte wie (8202,
            // 64054) (Lautstärke ×1000 → Clipping), Müll-Fadeout, Out-of-range-Keymap.
            // Solche Instrumente haben KEINE zweite Hälfte: Keymap = alles Sample 0,
            // keine Hüllkurven, kein Auto-Vibrato, kein Fadeout. (Feld-Ende Fadeout =
            // Offset 241 → das ist die Schwelle.)
            let hasExtendedHeader = instrumentSize >= 241

            // Volume-/Panning-Envelope-Punkte: je 12 (x,y)-Word-Paare.
            func envelopePoints(_ off: Int, _ count: Int) -> [EnvelopePoint] {
                (0..<min(count, 12)).map { j in
                    EnvelopePoint(frame: reader.word(off + j * 4), value: reader.word(off + j * 4 + 2))
                }
            }

            let keymap: [UInt8]
            var volumeEnvelope: Envelope?
            var panningEnvelope: Envelope?
            var autoVibrato: AutoVibrato?
            var fadeout = 0

            if hasExtendedHeader {
                keymap = (0..<96).map { UInt8(truncatingIfNeeded: reader.byte(instrStart + 33 + $0)) }

                let numVolPoints = reader.byte(instrStart + 225)
                let numPanPoints = reader.byte(instrStart + 226)
                let volSustainPoint = reader.byte(instrStart + 227)
                let volLoopStart = reader.byte(instrStart + 228)
                let volLoopEnd = reader.byte(instrStart + 229)
                let panSustainPoint = reader.byte(instrStart + 230)
                let panLoopStart = reader.byte(instrStart + 231)
                let panLoopEnd = reader.byte(instrStart + 232)
                let volType = reader.byte(instrStart + 233)
                let panType = reader.byte(instrStart + 234)
                let vibType = reader.byte(instrStart + 235)
                let vibSweep = reader.byte(instrStart + 236)
                let vibDepth = reader.byte(instrStart + 237)
                let vibRate = reader.byte(instrStart + 238)
                fadeout = reader.word(instrStart + 239)

                // Envelope nur bauen, wenn das jeweilige Type-Bit0 (on) gesetzt ist.
                if volType & 0x01 != 0 {
                    volumeEnvelope = Envelope(
                        points: envelopePoints(instrStart + 129, numVolPoints),
                        sustainPoint: volSustainPoint, loopStart: volLoopStart, loopEnd: volLoopEnd,
                        sustainEnabled: volType & 0x02 != 0, loopEnabled: volType & 0x04 != 0)
                }
                if panType & 0x01 != 0 {
                    panningEnvelope = Envelope(
                        points: envelopePoints(instrStart + 177, numPanPoints),
                        sustainPoint: panSustainPoint, loopStart: panLoopStart, loopEnd: panLoopEnd,
                        sustainEnabled: panType & 0x02 != 0, loopEnabled: panType & 0x04 != 0)
                }

                // Auto-Vibrato nur, wenn depth > 0 (sonst ohne Wirkung).
                autoVibrato = vibDepth > 0
                    ? AutoVibrato(type: vibType, sweep: vibSweep, depth: vibDepth, rate: vibRate)
                    : nil
            } else {
                keymap = []   // leer => sample(forNote:) liefert immer Sample 0
            }

            // Erst ALLE Sample-Header lesen, dann ALLE Sample-Daten (§4).
            let shStart = instrumentEnd
            let (sampleHeaderBytes, sampleHeaderOverflow) =
                numSamples.multipliedReportingOverflow(by: sampleHeaderSize)
            guard !sampleHeaderOverflow else {
                throw ParserError.resourceLimit(PresentationLanguage.current.text(
                    "Sample-Kopfbereich laeuft ueber",
                    "sample header range overflows"))
            }
            let sampleHeadersEnd = try reader.checkedEnd(
                start: shStart, length: sampleHeaderBytes)
            struct RawSampleHeader {
                let length, loopStart, loopLength, volume, finetune, type, panning, relativeNote: Int
                let name: String
            }
            var rawHeaders = [RawSampleHeader]()
            rawHeaders.reserveCapacity(numSamples)
            for s in 0..<numSamples {
                let shp = shStart + s * sampleHeaderSize
                rawHeaders.append(RawSampleHeader(
                    length: reader.dword(shp), loopStart: reader.dword(shp + 4), loopLength: reader.dword(shp + 8),
                    volume: reader.byte(shp + 12), finetune: reader.sbyte(shp + 13), type: reader.byte(shp + 14),
                    panning: reader.byte(shp + 15), relativeNote: reader.sbyte(shp + 16), name: reader.string(shp + 18, 22)))
            }

            // Das gesamte PCM-Fenster wird VOR der ersten Dekodierung
            // validiert. Dadurch kann kein fruehes Sample die Daten des
            // naechsten Instruments still als eigenen, gekuerzten Inhalt lesen.
            var totalSampleBytes = 0
            for h in rawHeaders {
                let is16bit = (h.type & 0x10) != 0
                if is16bit, h.length % 2 != 0 {
                    throw ParserError.corruptInstrument(
                        PresentationLanguage.current.text(
                            "16-Bit-Sample in Instrument \(i + 1) hat eine ungerade Byte-Laenge",
                            "16-bit sample in instrument \(i + 1) has an odd byte length"))
                }
                let (newTotalBytes, byteOverflow) =
                    totalSampleBytes.addingReportingOverflow(h.length)
                guard !byteOverflow else {
                    throw ParserError.resourceLimit(PresentationLanguage.current.text(
                        "Sample-Datenbereich laeuft ueber",
                        "sample data range overflows"))
                }
                totalSampleBytes = newTotalBytes

                let frames = is16bit ? h.length / 2 : h.length
                let (newTotalPCMFrames, pcmOverflow) =
                    totalPCMFrames.addingReportingOverflow(frames)
                guard !pcmOverflow, newTotalPCMFrames <= maxPCMFrames else {
                    throw ParserError.resourceLimit(
                        PresentationLanguage.current.text(
                            "mehr als \(maxPCMFrames) dekodierte PCM-Frames",
                            "more than \(maxPCMFrames) decoded PCM frames"))
                }
                totalPCMFrames = newTotalPCMFrames
            }
            let sampleDataEnd = try reader.checkedEnd(
                start: sampleHeadersEnd, length: totalSampleBytes)

            var sdPos = sampleHeadersEnd
            var samples = [Sample]()
            samples.reserveCapacity(numSamples)
            for h in rawHeaders {
                let is16bit = (h.type & 0x10) != 0
                let frames = is16bit ? h.length / 2 : h.length

                // Delta-Dekodierung + Normalisierung (§5). Überlauf wrappt bewusst
                // auf die Bitbreite (&+ auf Int8/Int16).
                var pcm = [Float]()
                if is16bit {
                    pcm.reserveCapacity(frames)
                    var old: Int16 = 0
                    for k in 0..<frames {
                        old = old &+ Int16(bitPattern: UInt16(reader.word(sdPos + k * 2)))
                        pcm.append(Float(old) / 65536.0)
                    }
                } else {
                    pcm.reserveCapacity(frames)
                    var old: Int8 = 0
                    for k in 0..<frames {
                        old = old &+ Int8(bitPattern: UInt8(reader.byte(sdPos + k) & 0xFF))
                        pcm.append(Float(old) / 256.0)
                    }
                }

                // Loop-Grenzen in Frames (16-bit: Bytes/2).
                let divisor = is16bit ? 2 : 1
                let loopType: LoopType
                switch h.type & 0x03 {
                case 1: loopType = .forward
                case 2: loopType = .pingpong
                default: loopType = .none
                }

                samples.append(Sample(
                    pcm: pcm,
                    loopStart: h.loopStart / divisor,
                    loopLength: h.loopLength / divisor,
                    loopType: loopType,
                    volume: h.volume,
                    finetune: h.finetune,
                    relativeNote: h.relativeNote,
                    panning: Float(h.panning) / 255.0,
                    c2spd: 8363,
                    name: h.name))

                sdPos += h.length // immer um die deklarierte Länge weiterrücken
            }

            instruments.append(Instrument(
                index: i + 1, name: instName, samples: samples, keymap: keymap,
                volumeEnvelope: volumeEnvelope, panningEnvelope: panningEnvelope,
                fadeout: fadeout, autoVibrato: autoVibrato))

            pos = sampleDataEnd
        }
        return instruments
    }

    // Eine gepackte XM-Zelle in eine interne Note übersetzen.
    private static func makeNote(patternNote: Int, instr: Int, vol: Int,
                                 fxType: Int, fxParam: Int) -> Note {
        let key: Int
        switch patternNote {
        case 0:            key = -1              // keine Note
        case 1...96:       key = patternNote - 1 // 0-basiert (C-0=0, C-4=48)
        case 97:           key = Note.keyOff     // Key-Off (253)
        default:           key = -1              // 98..255 ungültig
        }
        let (effectId, effectData) = translateEffect(type: fxType, param: fxParam)
        return Note(instrument: instr, period: 0, effectId: effectId, effectData: effectData,
                    key: key, volume: -1, volCmd: vol,
                    effectPresent: effectId != 0 || effectData != 0)
    }

    // XM-Effekt-Typ (0x00..0x21) + Parameter auf interne (effectId, effectData)
    // übersetzen. 0x00..0x0D bleiben unverändert (ProTracker-kompatibel), die
    // E-Serie wird auf 0xE0|sub gemappt, XM-Buchstaben-Effekte (G..X) auf die
    // ModuleEffect.*-Konstanten. Nicht abbildbare Codes -> (0, 0).
    private static func translateEffect(type: Int, param: Int) -> (Int, Int) {
        switch type {
        case 0x00...0x0D:
            return (type, param)                             // Arpeggio..Pattern-Break (Dxx roh)
        case 0x0E:
            return (0xE0 | (param >> 4), param & 0x0F)       // Extended E-Serie
        case 0x0F:
            return (0x0F, param)                             // Set Speed/Tempo
        case 0x10:
            return (ModuleEffect.globalVolume, param)        // Gxx
        case 0x11:
            return (ModuleEffect.globalVolumeSlide, param)   // Hxy
        case 0x14:
            return (ModuleEffect.keyOff, param)              // Kxx
        case 0x15:
            return (ModuleEffect.setEnvelopePos, param)      // Lxx
        case 0x19:
            return (ModuleEffect.panSlide, param)            // Pxy
        case 0x1B:
            return (ModuleEffect.multiRetrig, param)         // Rxy
        case 0x1D:
            return (ModuleEffect.tremor, param)              // Txy
        case 0x21:
            switch param >> 4 {
            case 1: return (ModuleEffect.extraFinePortaUp, param & 0x0F)   // X1x
            case 2: return (ModuleEffect.extraFinePortaDown, param & 0x0F) // X2x
            default: return (0, 0)
            }
        default:
            return (0, 0)
        }
    }
}
