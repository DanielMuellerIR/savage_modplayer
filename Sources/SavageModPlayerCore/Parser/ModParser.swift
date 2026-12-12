import Foundation
public class ModParser {
    public enum ParserError: Error, LocalizedError {
        case fileTooSmall
        case invalidSignature(String)
        case emptySong
        case truncatedPatternData
        case truncatedSampleData

        public var errorDescription: String? {
            switch self {
            case .fileTooSmall:
                return PresentationLanguage.current.text(
                    "Datei zu klein für ein gültiges MOD-Modul.",
                    "File is too small to be a valid MOD module.")
            case .invalidSignature(let sig):
                let clean = sig.trimmingCharacters(in: .whitespacesAndNewlines)
                return PresentationLanguage.current.text(
                    "Unbekannte oder nicht unterstützte Signatur '\(clean)' (kein unterstütztes Amiga-MOD).",
                    "Unknown or unsupported signature “\(clean)” (not a supported Amiga MOD).")
            case .emptySong:
                return PresentationLanguage.current.text(
                    "Leeres Modul: keine Songpositionen (Länge 0).",
                    "Empty module: no song positions (length 0).")
            case .truncatedPatternData:
                return PresentationLanguage.current.text(
                    "Abgeschnittenes MOD: deklarierte Pattern-Daten fehlen.",
                    "Truncated MOD: declared pattern data is missing.")
            case .truncatedSampleData:
                return PresentationLanguage.current.text(
                    "Abgeschnittenes MOD: deklarierte Sample-Daten fehlen.",
                    "Truncated MOD: declared sample data is missing.")
            }
        }
    }

    // Ergebnis der Signatur-Erkennung: bestimmt, wie die Datei gelesen wird.
    private struct Layout {
        let channelCount: Int     // Logische Kanäle des Moduls (4, 6, 8, …)
        let instrumentCount: Int  // 31 (mit Signatur) oder 15 (Ur-Soundtracker)
        let format: ModuleFormat
        // FLT8 (StarTrekker) speichert 8 Kanäle als PAARE von 4-Kanal-Patterns:
        // logisches Pattern k = gespeicherte Patterns 2k (Kanal 1-4) und 2k+1
        // (Kanal 5-8). Die Playlist-Einträge zeigen auf das jeweils erste
        // gespeicherte Pattern und müssen halbiert werden.
        let flt8: Bool
    }

    // Feste Groesse der Playlist im Dateikopf. Gilt fuer beide Varianten:
    // 31 Instrumente (ab Offset 952) und Ur-Soundtracker (ab Offset 472).
    private static let orderTableEntries = 128

    // Eine Rechnung fuer Heuristik und Parser: Beide muessen dieselben Pattern-
    // und Samplegrenzen meinen. Alle Faktoren sind bereits durch das Format
    // begrenzt (maximal 512 gespeicherte Patterns und 31 UInt16-Samplelaengen),
    // deshalb koennen diese Summen auf den unterstuetzten 64-Bit-Plattformen
    // nicht ueberlaufen.
    private static func declaredDataEnds(
        data: Data,
        instrumentCount: Int,
        patternsOffset: Int,
        storedPatternCount: Int,
        storedPatternBytes: Int
    ) -> (patternsEnd: Int, samplesEnd: Int) {
        let patternsEnd = patternsOffset + storedPatternCount * storedPatternBytes
        var totalSampleBytes = 0
        for i in 0..<instrumentCount {
            let offset = 20 + i * 30
            totalSampleBytes += 2 * Int(
                UInt16(data[offset + 22]) << 8 | UInt16(data[offset + 23]))
        }
        return (patternsEnd, patternsEnd + totalSampleBytes)
    }

    // Signatur (Offset 1080) auf Layout mappen. Kein Treffer und keine
    // plausible 15-Sample-Struktur -> invalidSignature.
    private static func detectLayout(data: Data) throws -> Layout {
        if data.count >= 1084 {
            let sigBytes = data.subdata(in: 1080..<1084)
            let sig = String(decoding: sigBytes, as: UTF8.self)

            switch sig {
            case "M.K.", "M!K!", "FLT4", "4CHN":
                return Layout(channelCount: 4, instrumentCount: 31, format: .protracker, flt8: false)
            case "FLT8":
                return Layout(channelCount: 8, instrumentCount: 31, format: .multichannel, flt8: true)
            case "CD81", "OKTA", "OCTA":
                return Layout(channelCount: 8, instrumentCount: 31, format: .multichannel, flt8: false)
            default:
                break
            }

            // "xCHN" (2..9 Kanäle, z.B. 6CHN/8CHN)
            let chars = Array(sig)
            if chars.count == 4, chars[1] == "C", chars[2] == "H", chars[3] == "N",
               let n = chars[0].wholeNumberValue, n >= 2, n <= 9 {
                return Layout(channelCount: n, instrumentCount: 31, format: n == 4 ? .protracker : .multichannel, flt8: false)
            }
            // "xxCH" (10..32 Kanäle, z.B. 10CH..32CH)
            if chars.count == 4, chars[2] == "C", chars[3] == "H",
               let d1 = chars[0].wholeNumberValue, let d2 = chars[1].wholeNumberValue {
                let n = d1 * 10 + d2
                if n >= 10 && n <= 32 && n % 2 == 0 {
                    return Layout(channelCount: n, instrumentCount: 31, format: .multichannel, flt8: false)
                }
            }

            // Keine bekannte Signatur: unten die 15-Sample-Heuristik versuchen,
            // sonst mit genau dieser Signatur im Fehlertext ablehnen.
            if looksLikeSoundtracker15(data: data) {
                return Layout(channelCount: 4, instrumentCount: 15, format: .soundtracker, flt8: false)
            }
            throw ParserError.invalidSignature(sig)
        }

        // Zu klein für ein 31-Instrument-MOD: nur noch Ur-Soundtracker möglich.
        if looksLikeSoundtracker15(data: data) {
            return Layout(channelCount: 4, instrumentCount: 15, format: .soundtracker, flt8: false)
        }
        throw ParserError.fileTooSmall
    }

    // Ur-Soundtracker-Module (15 Instrumente) haben KEINE Signatur — sie sind
    // nur an einer durchgehend plausiblen Header-Struktur erkennbar. Die Checks
    // sind bewusst streng, damit beliebige Binärdaten nicht als Modul durchgehen.
    private static func looksLikeSoundtracker15(data: Data) -> Bool {
        // Mindestgröße: Header (600 Bytes) + ein volles Pattern (1024 Bytes).
        guard data.count >= 600 + 1024 else { return false }

        let songLength = Int(data[470])
        guard songLength >= 1 && songLength <= 128 else { return false }

        // Alle 128 Playlist-Einträge müssen gültige Pattern-Indizes sein.
        var maxPattern = 0
        for i in 0..<128 {
            let entry = Int(data[472 + i])
            guard entry < 64 else { return false }
            if i < songLength { maxPattern = max(maxPattern, entry) }
        }

        // Instrument-Header: Volume 0..64, Finetune-Byte 0 (das Feld gab es
        // im Ur-Soundtracker nicht), Sample-Länge in plausiblem Rahmen.
        for i in 0..<15 {
            let offset = 20 + i * 30
            let length = 2 * Int(UInt16(data[offset + 22]) << 8 | UInt16(data[offset + 23]))
            guard data[offset + 24] & 0xF0 == 0 else { return false }
            guard Int(data[offset + 25]) <= 64 else { return false }
            guard length <= 65536 else { return false }
        }

        let ends = declaredDataEnds(
            data: data,
            instrumentCount: 15,
            patternsOffset: 600,
            storedPatternCount: maxPattern + 1,
            storedPatternBytes: 1024)
        // Die deklarierten Patterns müssen vollständig in der Datei liegen.
        guard data.count >= ends.patternsEnd else { return false }
        // Die Heuristik darf bis zu 1024 fehlende Samplebytes noch als
        // Soundtracker-Struktur ERKENNEN. `parse` erzwingt danach trotzdem das
        // vollständige deklarierte Samplefenster und lehnt eine Kürzung ab.
        guard ends.samplesEnd <= data.count + 1024 else { return false }

        return true
    }

    public static func parse(data: Data) throws -> Mod {
        // Dieser Parser adressiert Dateioffsets direkt (data[470], data[952],
        // subdata(in: 0..<20)) und setzt damit startIndex 0 voraus. Ein Slice
        // aus einem groesseren Puffer haette einen anderen startIndex — siehe
        // `Data.rebasedToZero`. Ohne Slice kostet das nichts.
        let data = data.rebasedToZero
        guard data.count >= 600 else {
            throw ParserError.fileTooSmall
        }

        let layout = try detectLayout(data: data)

        // Offsets aus dem Layout ableiten: 31 Instrumente -> Playlist ab 950,
        // Signatur 1080, Patterns ab 1084. 15 Instrumente (Ur-Soundtracker) ->
        // Playlist ab 470, KEINE Signatur, Patterns ab 600.
        let headerSize = 20 + layout.instrumentCount * 30
        let orderOffset = headerSize + 2
        let patternsOffset = orderOffset + 128 + (layout.instrumentCount == 31 ? 4 : 0)
        // FLT8 speichert physisch 4-Kanal-Patterns (Paare); alle anderen
        // Varianten speichern Rows mit channelCount*4 Bytes am Stück.
        let storedChannels = layout.flt8 ? 4 : layout.channelCount
        let storedPatternBytes = 64 * storedChannels * 4

        // 1. Songname parsen (Offset 0, 20 Bytes)
        // Amiga-Strings sind roh/Latin-1, nicht UTF-8 — UTF-8-Dekodierung
        // verstuemmelte High-Bytes (z.B. © 0xA9 -> "?"). isoLatin1 mappt jedes
        // Byte direkt auf U+00XX und stimmt mit der JS-Variante (fromCodePoint) ueberein.
        let nameBytes = data.subdata(in: 0..<20).filter { $0 != 0 }
        let name = (String(bytes: nameBytes, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 2. Playlist / PatternTable parsen
        let songLength = Int(data[headerSize])
        // Eine leere Playlist (length 0) ergibt ein nicht abspielbares Mod und
        // wuerde in der UI patternTable[-1] indizieren -> Crash. Sauber ablehnen.
        guard songLength > 0 else {
            throw ParserError.emptySong
        }
        // Die Playlist ist physisch 128 Byte lang — dahinter stehen bei den
        // 31-Instrument-Varianten die Signatur und danach die Pattern-Daten.
        // Ein Laengenbyte ueber 128 ist deshalb keine laengere Playlist, sondern
        // ein defekter Wert: ohne diese Grenze landeten die Signaturbytes
        // "M.K." als Playlist-Eintraege 77, 46, 75, 46 im Song und der Player
        // spielte hinter dem echten Ende Patterns, die es nie gab.
        var patternTable = [Int]()
        for i in 0..<min(songLength, orderTableEntries) {
            if orderOffset + i < data.count {
                let raw = Int(data[orderOffset + i])
                // FLT8: Eintrag zeigt auf das erste 4-Kanal-Pattern des Paares.
                patternTable.append(layout.flt8 ? raw >> 1 : raw)
            } else {
                break
            }
        }
        guard !patternTable.isEmpty else { throw ParserError.emptySong }

        let maxPatternIndex = patternTable.max() ?? 0
        // Anzahl physisch gespeicherter Patterns (FLT8: 2 pro logischem Pattern).
        let storedPatternCount = layout.flt8 ? (maxPatternIndex + 1) * 2 : maxPatternIndex + 1

        // Pattern- und Samplefenster sind deklarierte Binärstruktur. Fehlende
        // Bytes dürfen nicht als leere Noten oder gekürzte PCM-Daten erfunden
        // werden; Trailerbytes hinter dem vollständigen Fenster bleiben erlaubt.
        let ends = declaredDataEnds(
            data: data,
            instrumentCount: layout.instrumentCount,
            patternsOffset: patternsOffset,
            storedPatternCount: storedPatternCount,
            storedPatternBytes: storedPatternBytes)
        let patternsEnd = ends.patternsEnd
        guard patternsEnd <= data.count else {
            throw ParserError.truncatedPatternData
        }

        guard ends.samplesEnd <= data.count else {
            throw ParserError.truncatedSampleData
        }

        let instruments = parseInstruments(data, layout: layout, sampleOffset: patternsEnd)

        // 4. Physisch gespeicherte Patterns parsen (Row = storedChannels * 4 Bytes)
        var storedPatterns = [Pattern]()
        for p in 0..<storedPatternCount {
            let patternOffset = patternsOffset + p * storedPatternBytes
            var rows = [Row]()
            for r in 0..<64 {
                let rowOffset = patternOffset + r * storedChannels * 4

                var notes = [Note]()
                for c in 0..<storedChannels {
                    let noteOffset = rowOffset + c * 4
                    let b0 = data[noteOffset]
                    let b1 = data[noteOffset + 1]
                    let b2 = data[noteOffset + 2]
                    let b3 = data[noteOffset + 3]

                    // Instrumenten-Index: Splitting über Byte 0 und Byte 2
                    let instrument = Int(b0 & 0xF0) | Int(b2 >> 4)

                    // Period (12-bit)
                    let period = Int(b0 & 0x0F) << 8 | Int(b1)

                    // Effekt
                    var effectId = Int(b2 & 0x0F)
                    var effectData = Int(b3)

                    if effectId == 0x0E {
                        effectId = 0xE0 | (effectData >> 4)
                        effectData &= 0x0F
                    }

                    notes.append(Note(
                        instrument: instrument,
                        period: period,
                        effectId: effectId,
                        effectData: effectData,
                        effectPresent: effectId != 0 || effectData != 0
                    ))
                }

                rows.append(Row(notes: notes))
            }
            storedPatterns.append(Pattern(rows: rows))
        }

        // 5. FLT8: Paare von 4-Kanal-Patterns zu logischen 8-Kanal-Patterns mischen.
        var patterns = [Pattern]()
        if layout.flt8 {
            var k = 0
            while k * 2 < storedPatterns.count {
                let first = storedPatterns[k * 2]
                let second = storedPatterns[k * 2 + 1]
                var rows = [Row]()
                for r in 0..<64 {
                    rows.append(Row(notes: first.rows[r].notes + second.rows[r].notes))
                }
                patterns.append(Pattern(rows: rows))
                k += 1
            }
        } else {
            patterns = storedPatterns
        }

        return Mod(
            name: name,
            // Wie bei S3M, XM und IT die tatsaechliche Playlistlaenge, nicht das
            // rohe Kopfbyte: sonst koennte `length` groesser als patternTable
            // sein, und der Sequencer wuerde fuer die ueberzaehligen Positionen
            // das letzte Pattern wiederholen statt den Song zu beenden.
            length: patternTable.count,
            patternTable: patternTable,
            instruments: instruments,
            patterns: patterns,
            channelCount: layout.channelCount,
            format: layout.format,
            channelPannings: Mod.defaultAmigaPannings(channelCount: layout.channelCount)
        )
    }

    // Der Aufrufer hat die deklarierten Header- und Samplebereiche geprüft.
    private static func parseInstruments(_ data: Data, layout: Layout, sampleOffset: Int) -> [Instrument?] {
        // 3. Instrumenten-Header parsen (Offset 20, je 30 Bytes)
        var instruments: [Instrument?] = [nil] // Index 0 ist leer
        var sampleStartOffset = sampleOffset

        for i in 0..<layout.instrumentCount {
            let offset = 20 + i * 30
            let header = data.subdata(in: offset..<(offset + 30))

            // Wie der Songname: roh/Latin-1 dekodieren (parity zur JS-Variante).
            let instNameBytes = header.subdata(in: 0..<22).filter { $0 != 0 }
            let instName = (String(bytes: instNameBytes, encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Big-Endian Words
            let instLength = 2 * Int(UInt16(header[22]) << 8 | UInt16(header[23]))

            // Finetune (signed 4-bit nibble)
            var finetune = Int(header[24] & 0x0F)
            if finetune > 7 { finetune -= 16 }

            let volume = Int(header[25])
            // Ur-Soundtracker speichert den Repeat-Offset in BYTES, alle
            // 31-Instrument-Varianten in Words (x2).
            let repeatOffsetRaw = Int(UInt16(header[26]) << 8 | UInt16(header[27]))
            let repeatOffset = layout.instrumentCount == 15 ? repeatOffsetRaw : 2 * repeatOffsetRaw
            let repeatLength = 2 * Int(UInt16(header[28]) << 8 | UInt16(header[29]))

            // Sample-Bytes extrahieren
            let end = sampleStartOffset + instLength
            let sampleData = data.subdata(in: sampleStartOffset..<end)

            // Convert to signed Int8
            let bytes = sampleData.map { Int8(bitPattern: $0) }
            sampleStartOffset += instLength

            // Eine Probe loopt genau dann, wenn die Loop-Laenge > 1 Word (> 2 Bytes)
            // ist. Ein repeatOffset > 0 allein markiert KEINEN Loop — sonst wuerde
            // ein One-Shot mit gesetztem Offset, aber 2-Byte-Sentinel-Laenge faelsch
            // eine winzige Region loopen (Brummen statt Ausklang).
            let isLooped = repeatLength > 2

            let instrument = Instrument(
                index: i + 1,
                name: instName,
                length: instLength,
                finetune: finetune,
                volume: volume,
                repeatOffset: repeatOffset,
                repeatLength: repeatLength,
                bytes: bytes,
                isLooped: isLooped
            )
            instruments.append(instrument)
        }
        return instruments
    }

    public static func generateDemoMod() -> Mod {
        var instruments = [Instrument?]()
        instruments.append(nil) // index 0

        // Square wave sample bytes
        var bytes = [Int8](repeating: 0, count: 256)
        for i in 0..<256 {
            bytes[i] = i < 128 ? 64 : -64
        }

        let demoInst = Instrument(
            index: 1,
            name: "Cyber Synth Osc",
            length: 256,
            finetune: 0,
            volume: 64,
            repeatOffset: 0,
            repeatLength: 256,
            bytes: bytes,
            isLooped: true
        )
        instruments.append(demoInst)

        for i in 2...31 {
            instruments.append(Instrument(
                index: i,
                name: "Empty Sample \(i)",
                length: 0,
                finetune: 0,
                volume: 0,
                repeatOffset: 0,
                repeatLength: 0,
                bytes: [],
                isLooped: false
            ))
        }

        var rows = [Row]()
        // C-major scale note periods: C-3 (214), E-3 (171), G-3 (144), C-4 (107)
        let melody = [214, 171, 144, 107, 144, 171]
        for r in 0..<64 {
            var notes = [Note]()

            // Channel 1: Lead Melody
            if r % 4 == 0 {
                let notePeriod = melody[(r / 4) % melody.count]
                notes.append(Note(instrument: 1, period: notePeriod, effectId: 0, effectData: 0))
            } else {
                notes.append(Note(instrument: 0, period: 0, effectId: 0, effectData: 0))
            }

            // Channel 2: Arpeggio Chords
            if r % 8 == 0 {
                notes.append(Note(instrument: 1, period: 214, effectId: 0x00, effectData: 0x47))
            } else {
                notes.append(Note(instrument: 0, period: 0, effectId: 0, effectData: 0))
            }

            // Channels 3 & 4 empty
            notes.append(Note(instrument: 0, period: 0, effectId: 0, effectData: 0))
            notes.append(Note(instrument: 0, period: 0, effectId: 0, effectData: 0))

            rows.append(Row(notes: notes))
        }

        let pattern = Pattern(rows: rows)

        return Mod(
            name: "Cyber Synth Demo",
            length: 1,
            patternTable: [0],
            instruments: instruments,
            patterns: [pattern]
        )
    }
}
