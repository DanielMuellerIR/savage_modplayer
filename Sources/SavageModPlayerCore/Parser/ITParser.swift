import Foundation

// Liest Impulse-Tracker-Module für ModuleLoader. Header, Abschnittsoffsets
// und Datenlängen werden geprüft, bevor Instrumente, Samples und Patterns
// als Wiedergabemodell zusammengeführt werden.
public enum ITParser {
    public enum ParserError: Error, LocalizedError, Equatable {
        case fileTooSmall
        case invalidSignature
        case unsupportedCounts(orders: Int, instruments: Int, samples: Int, patterns: Int)
        case invalidHeaderValue(String, Int)
        case emptySong
        case resourceLimitExceeded(String)
        case invalidOrder(Int)
        case invalidOffset(kind: String, index: Int, offset: Int)
        case invalidPatternRows(pattern: Int, rows: Int)
        case invalidPatternValue(pattern: Int, row: Int, channel: Int, field: String, value: Int)
        case truncatedPattern(Int)
        case invalidInstrumentHeader(Int)
        case invalidInstrumentValue(instrument: Int, field: String, value: Int)
        case invalidInstrumentEnvelope(instrument: Int, envelope: String, reason: String)
        case invalidSampleHeader(Int)
        case unsupportedSampleEncoding(sample: Int, convertFlags: Int)
        case invalidSampleLoop(sample: Int, kind: String, start: Int, end: Int, length: Int)
        case truncatedSample(Int)
        case invalidExtension(String)

        public var errorDescription: String? {
            switch self {
            case .fileTooSmall:
                return PresentationLanguage.current.text(
                    "Datei zu klein für ein gültiges Impulse-Tracker-Modul.",
                    "File is too small to be a valid Impulse Tracker module.")
            case .invalidSignature:
                return PresentationLanguage.current.text(
                    "Keine IMPM-Signatur — kein Impulse-Tracker-Modul.",
                    "Missing IMPM signature. This is not an Impulse Tracker module.")
            case let .unsupportedCounts(orders, instruments, samples, patterns):
                return PresentationLanguage.current.text(
                    "IT-Anzahlen außerhalb der sicheren Grenzen (Orders \(orders), Instrumente \(instruments), Samples \(samples), Patterns \(patterns)).",
                    "IT counts exceed safe limits (orders \(orders), instruments \(instruments), samples \(samples), patterns \(patterns)).")
            case let .invalidHeaderValue(field, value):
                return PresentationLanguage.current.text(
                    "Ungültiger IT-Headerwert \(field)=\(value).",
                    "Invalid IT header value \(field)=\(value).")
            case let .resourceLimitExceeded(resource):
                return PresentationLanguage.current.text(
                    "IT-Modul überschreitet das sichere \(resource)-Budget.",
                    "IT module exceeds the safe allocation for \(resource).")
            case .emptySong:
                return PresentationLanguage.current.text(
                    "Leeres IT-Modul: keine abspielbaren Songpositionen.",
                    "Empty IT module: no playable song positions.")
            case let .invalidOrder(order):
                return PresentationLanguage.current.text(
                    "Ungültiger IT-Orderwert \(order).",
                    "Invalid IT order value \(order).")
            case let .invalidOffset(kind, index, offset):
                return PresentationLanguage.current.text(
                    "Ungültiger IT-Offset für \(kind) \(index): \(offset).",
                    "Invalid IT offset for \(kind) \(index): \(offset).")
            case let .invalidPatternRows(pattern, rows):
                return PresentationLanguage.current.text(
                    "IT-Pattern \(pattern) hat ungültige Zeilenzahl \(rows).",
                    "IT pattern \(pattern) has an invalid row count (\(rows)).")
            case let .invalidPatternValue(pattern, row, channel, field, value):
                return PresentationLanguage.current.text(
                    "IT-Pattern \(pattern), Zeile \(row), Kanal \(channel): ungültiges Feld \(field)=\(value).",
                    "IT pattern \(pattern), row \(row), channel \(channel): invalid field \(field)=\(value).")
            case let .truncatedPattern(pattern):
                return PresentationLanguage.current.text(
                    "IT-Pattern \(pattern) ist abgeschnitten.",
                    "IT pattern \(pattern) is truncated.")
            case let .invalidInstrumentHeader(instrument):
                return PresentationLanguage.current.text(
                    "IT-Instrument \(instrument) besitzt keinen gültigen IMPI-Header.",
                    "IT instrument \(instrument) is missing a valid IMPI header.")
            case let .invalidInstrumentValue(instrument, field, value):
                return PresentationLanguage.current.text(
                    "IT-Instrument \(instrument) hat einen ungültigen Wert \(field)=\(value).",
                    "IT instrument \(instrument) has an invalid value \(field)=\(value).")
            case let .invalidInstrumentEnvelope(instrument, envelope, reason):
                return PresentationLanguage.current.text(
                    "IT-Instrument \(instrument) hat eine ungültige \(envelope)-Hüllkurve: \(reason).",
                    "IT instrument \(instrument) has an invalid \(envelope) envelope: \(reason).")
            case let .invalidSampleHeader(sample):
                return PresentationLanguage.current.text(
                    "IT-Sample \(sample) besitzt keinen gültigen IMPS-Header.",
                    "IT sample \(sample) is missing a valid IMPS header.")
            case let .unsupportedSampleEncoding(sample, convertFlags):
                return PresentationLanguage.current.text(
                    "IT-Sample \(sample) verwendet nicht unterstützte Convert-Flags 0x\(String(convertFlags, radix: 16)).",
                    "IT sample \(sample) uses unsupported conversion flags 0x\(String(convertFlags, radix: 16)).")
            case let .invalidSampleLoop(sample, kind, start, end, length):
                return PresentationLanguage.current.text(
                    "IT-Sample \(sample) hat einen ungültigen \(kind)-Loop \(start)..<\(end) bei Länge \(length).",
                    "IT sample \(sample) has an invalid \(kind) loop \(start)..<\(end) for a sample of length \(length).")
            case let .truncatedSample(sample):
                return PresentationLanguage.current.text(
                    "IT-Sample \(sample) ist abgeschnitten.",
                    "IT sample \(sample) is truncated.")
            case let .invalidExtension(reason):
                return PresentationLanguage.current.text(
                    "Ungueltige IT-/OpenMPT-Erweiterung: \(reason).",
                    "Invalid IT/OpenMPT extension: \(reason).")
            }
        }
    }

    private static let headerSize = 0xC0
    private static let channelCount = 64
    private static let maximumOrders = 256
    private static let maximumInstruments = 99
    private static let maximumSamples = 99
    // OpenMPTs erweitertes IT-Profil erlaubt bis zu 240 Pattern und 1...1024
    // Reihen. Das Dateiformat verwendet weiterhin dieselben sicheren Tabellen-
    // und Packed-Pattern-Grenzen; nur die historischen IT-2.14-UI-Limits
    // 200/32...200 werden nicht mehr künstlich als Parserlimit behandelt.
    private static let maximumPatterns = 240
    private static let maximumPatternRows = 1_024
    private static let maximumPatternCells = 4 * 1_024 * 1_024

    private struct Reader {
        let data: Data
        let base: Data.Index

        init(_ data: Data) {
            self.data = data
            self.base = data.startIndex
        }

        func byte(_ offset: Int) throws -> Int {
            guard offset >= 0, offset < data.count else { throw ParserError.fileTooSmall }
            return Int(data[base + offset])
        }

        func signedByte(_ offset: Int) throws -> Int {
            Int(Int8(bitPattern: UInt8(try byte(offset))))
        }

        func word(_ offset: Int) throws -> Int {
            try byte(offset) | (byte(offset + 1) << 8)
        }

        func dword(_ offset: Int) throws -> Int {
            try word(offset) | (word(offset + 2) << 16)
        }

        func string(_ offset: Int, length: Int) throws -> String {
            guard offset >= 0, length >= 0, offset <= data.count - length else {
                throw ParserError.fileTooSmall
            }
            let bytes = (0..<length).map { data[base + offset + $0] }.prefix { $0 != 0 }
            return (String(bytes: bytes, encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static func canParse(data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let base = data.startIndex
        return data[base] == 0x49 && data[base + 1] == 0x4D
            && data[base + 2] == 0x50 && data[base + 3] == 0x4D
    }

    public static func parse(data: Data) throws -> Mod {
        // Der eigene Reader rechnet relativ zu data.startIndex und vertruege
        // einen Slice — ITOpenMPTExtensionParser, an den hier weitergereicht
        // wird, adressiert seine Chunks dagegen absolut. Bei einem Slice aus
        // einem groesseren Puffer beendete das den Prozess. Deshalb wird die
        // Eingabe wie in ModParser und S3MParser einmal normalisiert; ohne
        // Slice kostet das nichts (siehe Data.rebasedToZero).
        let data = data.rebasedToZero
        guard data.count >= headerSize else { throw ParserError.fileTooSmall }
        guard canParse(data: data) else { throw ParserError.invalidSignature }
        let reader = Reader(data)

        let orderCount = try reader.word(0x20)
        let instrumentCount = try reader.word(0x22)
        let sampleCount = try reader.word(0x24)
        let patternCount = try reader.word(0x26)
        guard orderCount <= maximumOrders,
              instrumentCount <= maximumInstruments,
              sampleCount <= maximumSamples,
              patternCount <= maximumPatterns else {
            throw ParserError.unsupportedCounts(
                orders: orderCount,
                instruments: instrumentCount,
                samples: sampleCount,
                patterns: patternCount
            )
        }

        let tablesSize = orderCount + instrumentCount * 4 + sampleCount * 4 + patternCount * 4
        guard tablesSize <= data.count - headerSize else { throw ParserError.fileTooSmall }

        let createdWithVersion = try reader.word(0x28)
        let compatibleWithVersion = try reader.word(0x2A)
        let flags = try reader.word(0x2C)
        let special = try reader.word(0x2E)
        let patternHighlight = try reader.word(0x1E)
        let globalVolume = try reader.byte(0x30)
        let mixVolume = try reader.byte(0x31)
        let initialSpeed = try reader.byte(0x32)
        let initialTempo = try reader.byte(0x33)
        let panSeparation = try reader.byte(0x34)
        let pitchWheelDepth = try reader.byte(0x35)
        let songMessageLength = try reader.word(0x36)
        let songMessageOffset = try reader.dword(0x38)
        let reserved = try reader.dword(0x3C)

        guard globalVolume <= 128 else {
            throw ParserError.invalidHeaderValue("globalVolume", globalVolume)
        }
        guard mixVolume <= 128 else {
            throw ParserError.invalidHeaderValue("mixVolume", mixVolume)
        }
        guard initialSpeed > 0 else {
            throw ParserError.invalidHeaderValue("initialSpeed", initialSpeed)
        }
        guard initialTempo >= 32 else {
            throw ParserError.invalidHeaderValue("initialTempo", initialTempo)
        }
        guard panSeparation <= 128 else {
            throw ParserError.invalidHeaderValue("panSeparation", panSeparation)
        }
        let hasSongMessage = special & 0x01 != 0
        if hasSongMessage {
            guard songMessageOffset > 0,
                  songMessageOffset <= data.count - songMessageLength else {
                throw ParserError.invalidOffset(
                    kind: "SongMessage", index: 0, offset: songMessageOffset
                )
            }
        }

        var channelPannings = [Float]()
        var channelVolumes = [Int]()
        var channelSurrounds = [Bool]()
        var channelDisabled = [Bool]()
        channelPannings.reserveCapacity(channelCount)
        channelVolumes.reserveCapacity(channelCount)
        channelSurrounds.reserveCapacity(channelCount)
        channelDisabled.reserveCapacity(channelCount)

        for channel in 0..<channelCount {
            let rawPan = try reader.byte(0x40 + channel)
            let pan = rawPan & 0x7F
            let disabled = rawPan & 0x80 != 0
            let surround = pan == 100
            // IT-Kanal-Pan: 0..64 = Position, 100 = Surround; das Disable-Bit (0x80)
            // kommt oben drauf. Viele Tracker legen deaktivierte/ungenutzte Kanäle als
            // 0xFF ab — der Pan-Anteil ist dann 127 (außerhalb 0..64). OpenMPT verwirft
            // solche Module NICHT, sondern klemmt den Pan; wir ebenso: ungültige Pan-
            // Werte auf Mitte setzen statt das ganze Modul abzulehnen (der Kanal ist in
            // aller Regel ohnehin deaktiviert und damit stumm).
            let clampedPan = pan <= 64 ? pan : 32
            let volume = try reader.byte(0x80 + channel)
            guard volume <= 64 else {
                throw ParserError.invalidHeaderValue("channelVolume[\(channel)]", volume)
            }

            channelPannings.append(surround ? 0.5 : Float(clampedPan) / 64.0)
            channelVolumes.append(volume)
            channelSurrounds.append(surround)
            channelDisabled.append(disabled)
        }

        let ordersOffset = headerSize
        let instrumentOffsetsOffset = ordersOffset + orderCount
        let sampleOffsetsOffset = instrumentOffsetsOffset + instrumentCount * 4
        let patternOffsetsOffset = sampleOffsetsOffset + sampleCount * 4

        // M3/M6 lesen den Inhalt. M2 validiert bereits alle 32-Bit-Ziele, damit
        // abgeschnittene oder überlaufende Tabellen kontrolliert scheitern.
        let instrumentOffsets = try readOffsets(
            reader: reader,
            count: instrumentCount,
            tableOffset: instrumentOffsetsOffset,
            kind: "Instrument",
            minimumBytes: 4
        )
        let sampleOffsets = try readOffsets(
            reader: reader,
            count: sampleCount,
            tableOffset: sampleOffsetsOffset,
            kind: "Sample",
            minimumBytes: 4
        )

        let (patternTable, orderMap) = try parseOrders(
            reader: reader,
            offset: ordersOffset,
            count: orderCount,
            patternCount: patternCount
        )
        guard !patternTable.isEmpty else { throw ParserError.emptySong }

        let parsedSamples = try parseSamples(
            reader: reader,
            offsets: sampleOffsets,
            createdWithVersion: createdWithVersion
        )
        let samples = parsedSamples.samples

        var totalPatternCells = 0
        for index in 0..<patternCount {
            let offset = try reader.dword(patternOffsetsOffset + index * 4)
            let rows: Int
            if offset == 0 {
                rows = 64
            } else {
                guard offset <= data.count - 8 else {
                    throw ParserError.invalidOffset(kind: "Pattern", index: index, offset: offset)
                }
                rows = try reader.word(offset + 2)
                guard (1...maximumPatternRows).contains(rows) else {
                    throw ParserError.invalidPatternRows(pattern: index, rows: rows)
                }
            }
            totalPatternCells += rows * channelCount
            guard totalPatternCells <= maximumPatternCells else {
                throw ParserError.resourceLimitExceeded("Pattern")
            }
        }
        var patterns = [Pattern]()
        patterns.reserveCapacity(patternCount)
        var payloadEnd = max(
            patternOffsetsOffset + patternCount * 4,
            parsedSamples.endOffset
        )
        for (index, offset) in instrumentOffsets.enumerated() {
            payloadEnd = max(
                payloadEnd,
                try instrumentPayloadEnd(reader: reader, offset: offset, index: index + 1)
            )
        }
        for patternIndex in 0..<patternCount {
            let offset = try reader.dword(patternOffsetsOffset + patternIndex * 4)
            if offset == 0 {
                patterns.append(emptyPattern(rowCount: 64))
            } else {
                guard offset <= data.count - 8 else {
                    throw ParserError.invalidOffset(kind: "Pattern", index: patternIndex, offset: offset)
                }
                let packedLength = try reader.word(offset)
                guard packedLength <= data.count - offset - 8 else {
                    throw ParserError.truncatedPattern(patternIndex)
                }
                payloadEnd = max(payloadEnd, offset + 8 + packedLength)
                patterns.append(try parsePattern(
                    reader: reader,
                    patternIndex: patternIndex,
                    offset: offset,
                    orderMap: orderMap,
                    songLength: patternTable.count
                ))
            }
        }
        if hasSongMessage {
            payloadEnd = max(payloadEnd, songMessageOffset + songMessageLength)
        }

        let allPayloadOffsets = instrumentOffsets + sampleOffsets + (0..<patternCount).compactMap {
            let value = try? reader.dword(patternOffsetsOffset + $0 * 4)
            return value.flatMap { $0 > 0 ? $0 : nil }
        } + (hasSongMessage ? [songMessageOffset] : [])
        let firstPayloadOffset = allPayloadOffsets.min() ?? payloadEnd
        let extensions = try ITOpenMPTExtensionParser.parse(
            data: data,
            tablesEnd: patternOffsetsOffset + patternCount * 4,
            firstPayloadOffset: firstPayloadOffset,
            payloadEnd: payloadEnd,
            instrumentOffsets: instrumentOffsets,
            flags: flags,
            special: special
        )

        let usesInstruments = flags & 0x04 != 0
        let instruments: [Instrument?]
        if usesInstruments {
            instruments = try parseInstruments(
                reader: reader,
                offsets: instrumentOffsets,
                compatibleWithVersion: compatibleWithVersion,
                extensions: extensions
            )
        } else {
            instruments = [nil] + samples.enumerated().map { index, sample in
                Instrument(index: index + 1, name: sample.name, samples: [sample])
            }
        }
        let compatibility = ITCompatibility(
            oldEffects: flags & 0x10 != 0,
            compatibleGxx: flags & 0x20 != 0
        )
        let trackerIdentity = ITTrackerDetector.identify(
            createdWithVersion: createdWithVersion,
            compatibleWithVersion: compatibleWithVersion,
            reserved: reserved,
            extensions: extensions
        )
        let declaredChannelCount = extensions.channelCount ?? channelCount
        let effectiveChannelCount = max(1, min(channelCount, declaredChannelCount))
        let initialExtensionTempo = extensions.defaultTempo ?? initialTempo
        let baseProperties = ITModuleProperties(
            createdWithVersion: createdWithVersion,
            compatibleWithVersion: compatibleWithVersion,
            usesInstruments: usesInstruments,
            stereo: flags & 0x01 != 0,
            volumeZeroMixOptimization: flags & 0x02 != 0,
            linearSlides: flags & 0x08 != 0,
            patternHighlight: patternHighlight,
            mixVolume: mixVolume,
            panSeparation: panSeparation,
            pitchWheelDepth: pitchWheelDepth,
            hasSongMessage: hasSongMessage,
            songMessageLength: songMessageLength,
            songMessageOffset: songMessageOffset,
            usesMIDIPitchController: flags & 0x40 != 0,
            hasEmbeddedMIDIConfiguration: flags & 0x80 != 0 || special & 0x08 != 0,
            extendedFilterRange: flags & 0x1000 != 0,
            unknownHeaderFlags: flags & ~0x10FF,
            unknownSpecialFlags: special & ~0x000F,
            trackerIdentity: trackerIdentity,
            openMPTExtensions: extensions
        )

        let capabilityReport = ITCapabilityAnalyzer.analyze(
            compatibleWithVersion: compatibleWithVersion,
            initialSpeed: initialSpeed,
            usesInstruments: usesInstruments,
            usesMIDIPitchController: flags & 0x40 != 0,
            unknownHeaderFlags: baseProperties.unknownHeaderFlags,
            unknownSpecialFlags: baseProperties.unknownSpecialFlags,
            extensions: extensions,
            instruments: instruments,
            samples: samples,
            patterns: patterns,
            patternTable: patternTable
        )
        let properties = ITModuleProperties(
            createdWithVersion: createdWithVersion,
            compatibleWithVersion: compatibleWithVersion,
            usesInstruments: usesInstruments,
            stereo: baseProperties.stereo,
            volumeZeroMixOptimization: baseProperties.volumeZeroMixOptimization,
            linearSlides: baseProperties.linearSlides,
            patternHighlight: patternHighlight,
            mixVolume: mixVolume,
            panSeparation: panSeparation,
            pitchWheelDepth: pitchWheelDepth,
            hasSongMessage: hasSongMessage,
            songMessageLength: songMessageLength,
            songMessageOffset: songMessageOffset,
            usesMIDIPitchController: baseProperties.usesMIDIPitchController,
            hasEmbeddedMIDIConfiguration: baseProperties.hasEmbeddedMIDIConfiguration,
            extendedFilterRange: baseProperties.extendedFilterRange,
            unknownHeaderFlags: baseProperties.unknownHeaderFlags,
            unknownSpecialFlags: baseProperties.unknownSpecialFlags,
            trackerIdentity: trackerIdentity,
            openMPTExtensions: extensions,
            capabilityReport: capabilityReport
        )

        return Mod(
            name: try reader.string(0x04, length: 26),
            length: patternTable.count,
            patternTable: patternTable,
            instruments: instruments,
            samplePool: [nil] + samples.map(Optional.some),
            patterns: patterns,
            channelCount: effectiveChannelCount,
            format: .it,
            initialSpeed: initialSpeed,
            initialTempo: initialExtensionTempo,
            initialGlobalVolume: globalVolume,
            channelPannings: Array(channelPannings.prefix(effectiveChannelCount)),
            linearFrequency: properties.linearSlides,
            channelVolumes: Array(channelVolumes.prefix(effectiveChannelCount)),
            channelSurrounds: Array(channelSurrounds.prefix(effectiveChannelCount)),
            channelDisabled: Array(channelDisabled.prefix(effectiveChannelCount)),
            playbackSemantics: .impulseTracker(compatibility),
            itProperties: properties
        )
    }

    // MARK: - Instrumente

    private static let instrumentSize = 554

    // Ermittelt das reale Ende alter erweiterter IT-Instrumentheader. Nur diese
    // strukturelle Grenze darf den Beginn globaler XTPM-/STPM-Daten bestimmen.
    private static func instrumentPayloadEnd(
        reader: Reader,
        offset: Int,
        index: Int
    ) throws -> Int {
        guard offset <= reader.data.count - instrumentSize else {
            throw ParserError.invalidInstrumentHeader(index)
        }
        var end = offset + instrumentSize
        let marker = try reader.string(offset + instrumentSize - 4, length: 4)
        if marker == "XTPM" || marker == "MPTX" {
            guard end <= reader.data.count - 120 else {
                throw ParserError.invalidExtension(
                    PresentationLanguage.current.text(
                        "abgeschnittene erweiterte Sample-Map von Instrument \(index)",
                        "truncated extended sample map for instrument \(index)")
                )
            }
            end += 120
        }
        guard end <= reader.data.count - 8,
              try reader.string(end, length: 4) == "MSNI" else { return end }
        let size = try reader.dword(end + 4)
        guard size <= reader.data.count - end - 8 else {
            throw ParserError.invalidExtension(PresentationLanguage.current.text(
                "abgeschnittener MSNI-Block von Instrument \(index)",
                "truncated MSNI block for instrument \(index)"))
        }
        return end + 8 + size
    }

    private static func parseInstruments(
        reader: Reader,
        offsets: [Int],
        compatibleWithVersion: Int,
        extensions: ITOpenMPTExtensions
    ) throws -> [Instrument?] {
        var instruments: [Instrument?] = [nil]
        instruments.reserveCapacity(offsets.count + 1)
        for (zeroBasedIndex, offset) in offsets.enumerated() {
            let index = zeroBasedIndex + 1
            guard offset <= reader.data.count - instrumentSize,
                  try reader.byte(offset) == 0x49,
                  try reader.byte(offset + 1) == 0x4D,
                  try reader.byte(offset + 2) == 0x50,
                  try reader.byte(offset + 3) == 0x49 else {
                throw ParserError.invalidInstrumentHeader(index)
            }
            if compatibleWithVersion < 0x0200 {
                instruments.append(try parseOldInstrument(
                    reader: reader, offset: offset, index: index
                ))
            } else {
                instruments.append(try parseModernInstrument(
                    reader: reader, offset: offset, index: index,
                    extensions: extensions
                ))
            }
        }
        return instruments
    }

    private static func parseModernInstrument(
        reader: Reader,
        offset: Int,
        index: Int,
        extensions: ITOpenMPTExtensions
    ) throws -> Instrument {
        let nnaRaw = try reader.byte(offset + 0x11)
        let dctRaw = try reader.byte(offset + 0x12)
        let dcaRaw = try reader.byte(offset + 0x13)
        guard let nna = NewNoteAction(rawValue: nnaRaw) else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "NNA", value: nnaRaw)
        }
        guard let dct = DuplicateCheckType(rawValue: dctRaw) else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "DCT", value: dctRaw)
        }
        guard let dca = DuplicateCheckAction(rawValue: dcaRaw) else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "DCA", value: dcaRaw)
        }

        let globalVolume = try reader.byte(offset + 0x18)
        let rawDefaultPanning = try reader.byte(offset + 0x19)
        let pitchPanCenter = try reader.byte(offset + 0x17)
        guard globalVolume <= 128 else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "globalVolume", value: globalVolume)
        }
        guard pitchPanCenter < 120 else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "pitchPanCenter", value: pitchPanCenter)
        }

        let mapping = try parseNoteSampleMapping(
            reader: reader, offset: offset + 0x40, instrument: index
        )
        let volumeEnvelope = try parseEnvelope(
            reader: reader, offset: offset + 0x130, instrument: index,
            name: "Volume", valueOffset: 0, allowFilter: false
        )
        let panningEnvelope = try parseEnvelope(
            reader: reader, offset: offset + 0x182, instrument: index,
            name: "Panning", valueOffset: 32, allowFilter: false
        )
        let pitchEnvelope = try parseEnvelope(
            reader: reader, offset: offset + 0x1D4, instrument: index,
            name: "Pitch/Filter", valueOffset: 32, allowFilter: true
        )

        let rawCutoff = try reader.byte(offset + 0x3A)
        let rawResonance = try reader.byte(offset + 0x3B)
        let defaultPanValue = rawDefaultPanning & 0x7F
        let headerDefaultPanning: Int? = rawDefaultPanning & 0x80 != 0
            ? nil
            : (defaultPanValue <= 64 ? defaultPanValue : 32)
        // OpenMPT speichert den erweiterten Pan-Wert in 0...256. Das interne
        // IT-Modell verwendet wie der Originalheader 0...64.
        let defaultPanning = extensionValue(
            .panning, instrument: index, extensions: extensions
        ).map { max(0, min(64, $0 / 4)) } ?? headerDefaultPanning
        let headerMIDIChannel = try reader.byte(offset + 0x3C)
        let headerMIDIProgram = try reader.byte(offset + 0x3D)
        let headerMIDIBank = try reader.word(offset + 0x3E)
        let rawMIDIChannel = extensionValue(
            .midiChannel, instrument: index, extensions: extensions
        ) ?? headerMIDIChannel
        let headerFadeout = try reader.word(offset + 0x14) << 5
        let extendedFadeout = extensionValue(
            .fadeout, instrument: index, extensions: extensions
        )
        if let extendedFadeout, !(0...32_768).contains(extendedFadeout) {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "fadeout", value: extendedFadeout)
        }
        let fadeout = extendedFadeout ?? headerFadeout
        let legacyPluginSlot = rawMIDIChannel & 0x80 != 0 ? rawMIDIChannel & 0x7F : 0
        let pluginSlot = extensionValue(
            .pluginSlot, instrument: index, extensions: extensions
        ) ?? legacyPluginSlot
        let properties = ITInstrumentProperties(
            newNoteAction: nna,
            duplicateCheckType: dct,
            duplicateCheckAction: dca,
            globalVolume: globalVolume,
            defaultPanning: defaultPanning,
            pitchPanSeparation: try reader.signedByte(offset + 0x16),
            pitchPanCenter: pitchPanCenter,
            randomVolumeVariation: min(100, try reader.byte(offset + 0x1A)),
            randomPanningVariation: min(64, try reader.byte(offset + 0x1B)),
            initialFilterCutoff: rawCutoff & 0x80 != 0 ? rawCutoff & 0x7F : nil,
            initialFilterResonance: rawResonance & 0x80 != 0 ? rawResonance & 0x7F : nil,
            midiChannel: rawMIDIChannel & 0x80 != 0 ? 0 : rawMIDIChannel,
            midiProgram: extensionValue(
                .midiProgram, instrument: index, extensions: extensions
            ) ?? headerMIDIProgram,
            midiBank: extensionValue(
                .midiBank, instrument: index, extensions: extensions
            ) ?? headerMIDIBank,
            pluginSlot: pluginSlot > 0 ? pluginSlot : nil,
            midiPitchWheelDepth: extensionValue(
                .midiPitchWheelDepth, instrument: index, extensions: extensions
            )
        )
        return Instrument(
            index: index,
            name: try reader.string(offset + 0x20, length: 26),
            samples: [],
            volumeEnvelope: volumeEnvelope,
            panningEnvelope: panningEnvelope,
            fadeout: fadeout,
            pitchEnvelope: pitchEnvelope,
            noteSampleMapping: mapping,
            itProperties: properties
        )
    }

    private static func extensionValue(
        _ property: ITInstrumentExtensionProperty,
        instrument: Int,
        extensions: ITOpenMPTExtensions
    ) -> Int? {
        guard instrument > 0,
              let field = extensions.instrumentFields.last(where: { $0.property == property }),
              field.values.indices.contains(instrument - 1) else { return nil }
        return field.values[instrument - 1]
    }

    // Das Vor-2.00-Format besitzt nur eine Volume-Hüllkurve und kodiert deren
    // Knoten separat hinter einer ungenutzten, vorinterpolierten 200-Byte-Tabelle.
    private static func parseOldInstrument(
        reader: Reader,
        offset: Int,
        index: Int
    ) throws -> Instrument {
        let flags = try reader.byte(offset + 0x11)
        guard flags & ~0x07 == 0 else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "envelopeFlags", value: flags)
        }
        let nnaRaw = try reader.byte(offset + 0x1A)
        let dctRaw = try reader.byte(offset + 0x1B)
        guard let nna = NewNoteAction(rawValue: nnaRaw) else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "NNA", value: nnaRaw)
        }
        guard let dct = DuplicateCheckType(rawValue: dctRaw) else {
            throw ParserError.invalidInstrumentValue(instrument: index, field: "DCT", value: dctRaw)
        }

        var points = [EnvelopePoint]()
        points.reserveCapacity(25)
        for node in 0..<25 {
            let tick = try reader.byte(offset + 0x1F8 + node * 2)
            if tick == 0xFF { break }
            let value = try reader.byte(offset + 0x1F9 + node * 2)
            guard value <= 64, points.last.map({ tick >= $0.frame }) ?? true else {
                throw ParserError.invalidInstrumentEnvelope(
                    instrument: index, envelope: "Volume", reason: PresentationLanguage.current.text(
                        "ungültiger Knoten \(node)",
                        "invalid node \(node)")
                )
            }
            points.append(EnvelopePoint(frame: tick, value: value))
        }
        let volumeEnvelope = try makeEnvelope(
            points: points,
            flags: flags,
            loopStart: try reader.byte(offset + 0x12),
            loopEnd: try reader.byte(offset + 0x13),
            sustainStart: try reader.byte(offset + 0x14),
            sustainEnd: try reader.byte(offset + 0x15),
            instrument: index,
            name: "Volume",
            valueMode: .standard
        )
        let mapping = try parseNoteSampleMapping(
            reader: reader, offset: offset + 0x40, instrument: index
        )
        let properties = ITInstrumentProperties(
            newNoteAction: nna,
            duplicateCheckType: dct,
            duplicateCheckAction: .cut,
            globalVolume: 128,
            defaultPanning: nil,
            pitchPanSeparation: 0,
            pitchPanCenter: 60,
            randomVolumeVariation: 0,
            randomPanningVariation: 0,
            initialFilterCutoff: nil,
            initialFilterResonance: nil
        )
        return Instrument(
            index: index,
            name: try reader.string(offset + 0x20, length: 26),
            samples: [],
            volumeEnvelope: volumeEnvelope,
            fadeout: try reader.word(offset + 0x18) << 6,
            noteSampleMapping: mapping,
            itProperties: properties
        )
    }

    private static func parseNoteSampleMapping(
        reader: Reader,
        offset: Int,
        instrument: Int
    ) throws -> NoteSampleMapping {
        let entries = try (0..<120).map { sourceNote in
            let rawTarget = try reader.byte(offset + sourceNote * 2)
            let sampleID = try reader.byte(offset + sourceNote * 2 + 1)
            guard sampleID <= maximumSamples else {
                throw ParserError.invalidInstrumentValue(
                    instrument: instrument,
                    field: "noteMap[\(sourceNote)].sample",
                    value: sampleID
                )
            }
            return try NoteSampleMapping.Entry(
                targetNote: rawTarget < 120 ? rawTarget : sourceNote,
                sampleID: sampleID
            )
        }
        return try NoteSampleMapping(entries: entries)
    }

    private static func parseEnvelope(
        reader: Reader,
        offset: Int,
        instrument: Int,
        name: String,
        valueOffset: Int,
        allowFilter: Bool
    ) throws -> Envelope? {
        let flags = try reader.byte(offset)
        let allowedFlags = allowFilter ? 0x8F : 0x0F
        guard flags & ~allowedFlags == 0 else {
            throw ParserError.invalidInstrumentEnvelope(
                instrument: instrument, envelope: name,
                reason: PresentationLanguage.current.text(
                    "unbekannte Flags 0x\(String(flags, radix: 16))",
                    "unknown flags 0x\(String(flags, radix: 16))")
            )
        }
        let count = try reader.byte(offset + 1)
        guard count <= 25 else {
            throw ParserError.invalidInstrumentEnvelope(
                instrument: instrument, envelope: name, reason: PresentationLanguage.current.text(
                    "\(count) Knoten",
                    "\(count) nodes")
            )
        }
        var points = [EnvelopePoint]()
        points.reserveCapacity(count)
        for node in 0..<count {
            let rawValue = try reader.signedByte(offset + 6 + node * 3)
            let value = rawValue + valueOffset
            let tick = try reader.word(offset + 7 + node * 3)
            guard value >= 0, value <= 64, points.last.map({ tick >= $0.frame }) ?? true else {
                throw ParserError.invalidInstrumentEnvelope(
                    instrument: instrument, envelope: name, reason: PresentationLanguage.current.text(
                        "ungültiger Knoten \(node)",
                        "invalid node \(node)")
                )
            }
            points.append(EnvelopePoint(frame: tick, value: value))
        }
        let valueMode: EnvelopeValueMode = allowFilter && flags & 0x80 != 0 ? .filter
            : (allowFilter ? .pitch : .standard)
        return try makeEnvelope(
            points: points,
            flags: flags,
            loopStart: try reader.byte(offset + 2),
            loopEnd: try reader.byte(offset + 3),
            sustainStart: try reader.byte(offset + 4),
            sustainEnd: try reader.byte(offset + 5),
            instrument: instrument,
            name: name,
            valueMode: valueMode
        )
    }

    private static func makeEnvelope(
        points: [EnvelopePoint],
        flags: Int,
        loopStart: Int,
        loopEnd: Int,
        sustainStart: Int,
        sustainEnd: Int,
        instrument: Int,
        name: String,
        valueMode: EnvelopeValueMode
    ) throws -> Envelope? {
        guard flags & 0x01 != 0 else { return nil }
        guard !points.isEmpty else {
            throw ParserError.invalidInstrumentEnvelope(
                instrument: instrument, envelope: name, reason: PresentationLanguage.current.text(
                    "aktiv, aber ohne Knoten",
                    "active but contains no nodes")
            )
        }
        if flags & 0x02 != 0 {
            guard loopStart <= loopEnd, loopEnd < points.count else {
                throw ParserError.invalidInstrumentEnvelope(
                    instrument: instrument, envelope: name, reason: PresentationLanguage.current.text(
                        "ungültiger Loop",
                        "invalid loop")
                )
            }
        }
        if flags & 0x04 != 0 {
            guard sustainStart <= sustainEnd, sustainEnd < points.count else {
                throw ParserError.invalidInstrumentEnvelope(
                    instrument: instrument, envelope: name, reason: PresentationLanguage.current.text(
                        "ungültiger Sustain-Bereich",
                        "invalid sustain range")
                )
            }
        }
        return Envelope(
            points: points,
            sustainStart: sustainStart,
            sustainEnd: sustainEnd,
            loopStart: loopStart,
            loopEnd: loopEnd,
            sustainEnabled: flags & 0x04 != 0,
            loopEnabled: flags & 0x02 != 0,
            carryEnabled: flags & 0x08 != 0,
            valueMode: valueMode
        )
    }

    private static func readOffsets(
        reader: Reader,
        count: Int,
        tableOffset: Int,
        kind: String,
        minimumBytes: Int
    ) throws -> [Int] {
        var offsets = [Int]()
        offsets.reserveCapacity(count)
        for index in 0..<count {
            let offset = try reader.dword(tableOffset + index * 4)
            guard offset > 0, offset <= reader.data.count - minimumBytes else {
                throw ParserError.invalidOffset(kind: kind, index: index, offset: offset)
            }
            offsets.append(offset)
        }
        return offsets
    }

    private static func parseSamples(
        reader: Reader,
        offsets: [Int],
        createdWithVersion: Int
    ) throws -> (samples: [Sample], endOffset: Int) {
        // Pointer dürfen sich wiederholen. Das Budget zählt jede entstehende
        // PCM-Kopie und bei Stereo beide Kanäle, bevor der erste Puffer entsteht.
        var totalPCMValues = 0
        for (index, offset) in offsets.enumerated() {
            guard offset <= reader.data.count - 80 else {
                throw ParserError.invalidSampleHeader(index + 1)
            }
            let flags = try reader.byte(offset + 0x12)
            guard flags & 0x01 != 0 else { continue }
            let length = try reader.dword(offset + 0x30)
            let channels = flags & 0x04 != 0 && createdWithVersion >= 0x0214 ? 2 : 1
            guard length <= (ITSampleDecompressor.maximumPCMValues - totalPCMValues) / channels else {
                throw ParserError.resourceLimitExceeded("PCM")
            }
            totalPCMValues += length * channels
        }
        var samples = [Sample]()
        samples.reserveCapacity(offsets.count)
        var endOffset = 0

        for (zeroBasedIndex, offset) in offsets.enumerated() {
            let sampleIndex = zeroBasedIndex + 1
            guard offset <= reader.data.count - 80,
                  try reader.byte(offset) == 0x49,
                  try reader.byte(offset + 1) == 0x4D,
                  try reader.byte(offset + 2) == 0x50,
                  try reader.byte(offset + 3) == 0x53 else {
                throw ParserError.invalidSampleHeader(sampleIndex)
            }

            let globalVolume = try reader.byte(offset + 0x11)
            let flags = try reader.byte(offset + 0x12)
            let defaultVolume = try reader.byte(offset + 0x13)
            let convertFlags = try reader.byte(offset + 0x2E)
            let rawDefaultPanning = try reader.byte(offset + 0x2F)
            let length = try reader.dword(offset + 0x30)
            let loopStart = try reader.dword(offset + 0x34)
            let loopEnd = try reader.dword(offset + 0x38)
            let c5Speed = try reader.dword(offset + 0x3C)
            let sustainStart = try reader.dword(offset + 0x40)
            let sustainEnd = try reader.dword(offset + 0x44)
            let sampleDataOffset = try reader.dword(offset + 0x48)
            let vibratoSpeed = try reader.byte(offset + 0x4C)
            let vibratoDepth = try reader.byte(offset + 0x4D)
            let vibratoRate = try reader.byte(offset + 0x4E)
            let vibratoType = try reader.byte(offset + 0x4F)

            guard globalVolume <= 64 else {
                throw ParserError.invalidHeaderValue("sample[\(sampleIndex)].globalVolume", globalVolume)
            }
            guard defaultVolume <= 64 else {
                throw ParserError.invalidHeaderValue("sample[\(sampleIndex)].volume", defaultVolume)
            }
            guard c5Speed <= 9_999_999 else {
                throw ParserError.invalidHeaderValue("sample[\(sampleIndex)].c5Speed", c5Speed)
            }
            // Sample-Vibrato-Parameter tolerant klemmen statt das Modul zu verwerfen:
            // manche Module (z. B. mehrere Unreal-Tournament-ITs) tragen in ungenutzten
            // Sample-Feldern Werte außerhalb der IT-Spec (Speed 0..64, Depth 0..64,
            // Typ 0..3). OpenMPT klemmt diese; die Parameter wirken ohnehin nur, wenn
            // die Tiefe > 0 ist.
            let vibSpeed = min(vibratoSpeed, 64)
            let vibDepth = min(vibratoDepth, 64)
            let vibWaveform = ITSampleVibratoWaveform(rawValue: vibratoType) ?? .sine
            guard convertFlags & ~0x07 == 0 else {
                throw ParserError.unsupportedSampleEncoding(
                    sample: sampleIndex,
                    convertFlags: convertFlags
                )
            }

            // Ein leeres Sample (Länge 0) kann nicht loopen. Manche Module (z. B.
            // smb3-map2.it, NCBelow.IT) lassen bei ungenutzten/leeren Samples das
            // Loop-Flag samt Müll-Grenzen stehen — solche Loops effektiv ignorieren
            // statt das ganze Modul zu verwerfen.
            let loopEnabled = (flags & 0x10 != 0) && length > 0
            let sustainEnabled = (flags & 0x20 != 0) && length > 0
            if loopEnabled {
                try validateLoop(
                    sample: sampleIndex,
                    kind: "normalen",
                    start: loopStart,
                    end: loopEnd,
                    length: length
                )
            }
            if sustainEnabled {
                try validateLoop(
                    sample: sampleIndex,
                    kind: "Sustain",
                    start: sustainStart,
                    end: sustainEnd,
                    length: length
                )
            }

            let defaultPanning: Int?
            if rawDefaultPanning & 0x80 != 0 {
                let value = rawDefaultPanning & 0x7F
                guard value <= 64 else {
                    throw ParserError.invalidHeaderValue("sample[\(sampleIndex)].defaultPanning", value)
                }
                defaultPanning = value
            } else {
                defaultPanning = nil
            }

            let pcm = try samplePCM(reader: reader, sample: sampleIndex, flags: flags,
                                    convertFlags: convertFlags, version: createdWithVersion,
                                    offset: sampleDataOffset, length: length)
            endOffset = max(endOffset, offset + 80, pcm.endOffset)

            let loopType: LoopType = loopEnabled
                ? (flags & 0x40 != 0 ? .pingpong : .forward)
                : .none
            let sustainLoop: SampleLoop? = sustainEnabled
                ? SampleLoop(
                    start: sustainStart,
                    length: sustainEnd - sustainStart,
                    type: flags & 0x80 != 0 ? .pingpong : .forward
                )
                : nil
            let vibrato = ITSampleVibrato(
                speed: vibSpeed,
                depth: vibDepth,
                rate: vibratoRate,
                waveform: vibWaveform
            )
            let name = try reader.string(offset + 0x14, length: 26)

            samples.append(Sample(
                pcm: pcm.left,
                loopStart: loopEnabled ? loopStart : 0,
                loopLength: loopEnabled ? loopEnd - loopStart : 0,
                loopType: loopType,
                volume: defaultVolume,
                finetune: 0,
                relativeNote: 0,
                panning: defaultPanning.map { Float($0) / 64.0 } ?? 0.5,
                c2spd: 8363,
                name: name,
                rightPCM: pcm.right,
                sustainLoop: sustainLoop,
                itProperties: ITSampleProperties(
                    c5Speed: c5Speed,
                    globalVolume: globalVolume,
                    defaultPanning: defaultPanning,
                    vibrato: vibDepth > 0 ? vibrato : nil
                )
            ))
        }
        return (samples, endOffset)
    }

    private static func samplePCM(
        reader: Reader, sample: Int, flags: Int, convertFlags: Int,
        version: Int, offset: Int, length: Int
    ) throws -> (left: [Float], right: [Float]?, endOffset: Int) {
        guard flags & 0x01 != 0, length > 0 else { return ([], nil, 0) }
        let is16Bit = flags & 0x02 != 0
        // IT 2.14 führte das Stereo-Flag für zwei hintereinanderliegende Kanäle ein.
        let isStereo = flags & 0x04 != 0 && version >= 0x0214
        if flags & 0x08 != 0 {
            let decompressed = try ITSampleDecompressor.decompress(
                data: reader.data, offset: offset, frameCount: length,
                bitDepth: is16Bit ? .sixteen : .eight, stereo: isStereo,
                version: convertFlags & 0x04 != 0 ? .it215 : .it214
            )
            let divisor: Float = is16Bit ? 65_536.0 : 256.0
            return (decompressed.left.map { Float($0) / divisor },
                    decompressed.right?.map { Float($0) / divisor },
                    offset + decompressed.bytesConsumed)
        }

        let (channelBytes, channelOverflow) = length.multipliedReportingOverflow(by: is16Bit ? 2 : 1)
        let (requiredBytes, totalOverflow) = channelBytes.multipliedReportingOverflow(by: isStereo ? 2 : 1)
        guard !channelOverflow, !totalOverflow,
              offset > 0, offset <= reader.data.count - requiredBytes else {
            throw ParserError.truncatedSample(sample)
        }
        func decode(at start: Int) throws -> [Float] {
            try decodePCMChannel(reader: reader, offset: start, frameCount: length, is16Bit: is16Bit,
                                 isSigned: convertFlags & 0x01 != 0,
                                 isBigEndian: convertFlags & 0x02 != 0,
                                 isDelta: convertFlags & 0x04 != 0)
        }
        return (try decode(at: offset),
                isStereo ? try decode(at: offset + channelBytes) : nil,
                offset + requiredBytes)
    }

    private static func validateLoop(
        sample: Int,
        kind: String,
        start: Int,
        end: Int,
        length: Int
    ) throws {
        guard start <= end, end <= length else {
            throw ParserError.invalidSampleLoop(
                sample: sample, kind: kind, start: start, end: end, length: length
            )
        }
    }

    private static func decodePCMChannel(
        reader: Reader,
        offset: Int,
        frameCount: Int,
        is16Bit: Bool,
        isSigned: Bool,
        isBigEndian: Bool,
        isDelta: Bool
    ) throws -> [Float] {
        var pcm = [Float]()
        pcm.reserveCapacity(frameCount)

        if is16Bit {
            var accumulator: UInt16 = 0
            for frame in 0..<frameCount {
                let byte0 = try reader.byte(offset + frame * 2)
                let byte1 = try reader.byte(offset + frame * 2 + 1)
                let raw = UInt16(isBigEndian ? (byte0 << 8) | byte1 : byte0 | (byte1 << 8))
                accumulator = isDelta ? accumulator &+ raw : raw
                let centered = isSigned
                    ? Int(Int16(bitPattern: accumulator))
                    : Int(accumulator) - 32_768
                pcm.append(Float(centered) / 65_536.0)
            }
        } else {
            var accumulator: UInt8 = 0
            for frame in 0..<frameCount {
                let raw = UInt8(try reader.byte(offset + frame))
                accumulator = isDelta ? accumulator &+ raw : raw
                let centered = isSigned
                    ? Int(Int8(bitPattern: accumulator))
                    : Int(accumulator) - 128
                pcm.append(Float(centered) / 256.0)
            }
        }
        return pcm
    }

    private static func parseOrders(
        reader: Reader,
        offset: Int,
        count: Int,
        patternCount: Int
    ) throws -> ([Int], [Int]) {
        var patternTable = [Int]()
        var filteredIndex = [Int?](repeating: nil, count: count)
        var ended = false

        for rawIndex in 0..<count {
            let value = try reader.byte(offset + rawIndex)
            if ended { continue }
            switch value {
            case 255:
                ended = true
            case 254:
                continue
            case 0..<patternCount:
                filteredIndex[rawIndex] = patternTable.count
                patternTable.append(value)
            // OpenMPT erhaelt auch Order-Eintraege, deren Pattern inzwischen
            // geloescht wurde, ueberspringt sie bei der Wiedergabe aber ohne
            // Zeitverbrauch. Sie verhalten sich damit wie ein +++-Eintrag.
            case patternCount...253:
                continue
            default:
                // 254/255 wurden oben bereits behandelt; der Zweig bleibt nur
                // fuer eine vollstaendige, defensive Switch-Abdeckung.
                throw ParserError.invalidOrder(value)
            }
        }

        var orderMap = [Int](repeating: patternTable.count, count: max(1, count))
        var next = patternTable.count
        if count > 0 {
            for rawIndex in stride(from: count - 1, through: 0, by: -1) {
                if let mapped = filteredIndex[rawIndex] {
                    next = mapped
                }
                orderMap[rawIndex] = next
            }
        }
        return (patternTable, orderMap)
    }

    private static func emptyPattern(rowCount: Int) -> Pattern {
        let empty = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        return Pattern(rows: (0..<rowCount).map { _ in
            Row(notes: [Note](repeating: empty, count: channelCount))
        })
    }

    private static func parsePattern(
        reader: Reader,
        patternIndex: Int,
        offset: Int,
        orderMap: [Int],
        songLength: Int
    ) throws -> Pattern {
        guard offset >= 0, offset <= reader.data.count - 8 else {
            throw ParserError.invalidOffset(kind: "Pattern", index: patternIndex, offset: offset)
        }
        let packedLength = try reader.word(offset)
        let rowCount = try reader.word(offset + 2)
        guard (1...maximumPatternRows).contains(rowCount) else {
            throw ParserError.invalidPatternRows(pattern: patternIndex, rows: rowCount)
        }
        let packedStart = offset + 8
        guard packedLength <= reader.data.count - packedStart else {
            throw ParserError.truncatedPattern(patternIndex)
        }
        let packedEnd = packedStart + packedLength

        let empty = Note(instrument: 0, period: 0, effectId: 0, effectData: 0)
        var grid = (0..<rowCount).map { _ in
            [Note](repeating: empty, count: channelCount)
        }
        var masks = [Int](repeating: 0, count: channelCount)
        var lastNotes = [Int?](repeating: nil, count: channelCount)
        var lastInstruments = [Int?](repeating: nil, count: channelCount)
        var lastVolumes = [Int?](repeating: nil, count: channelCount)
        var lastCommands = [(Int, Int)?](repeating: nil, count: channelCount)

        var cursor = packedStart
        var row = 0

        func nextByte() throws -> Int {
            guard cursor < packedEnd else { throw ParserError.truncatedPattern(patternIndex) }
            defer { cursor += 1 }
            return try reader.byte(cursor)
        }

        while row < rowCount {
            let marker = try nextByte()
            if marker == 0 {
                row += 1
                continue
            }

            let channel = (marker - 1) & 63
            if marker & 0x80 != 0 {
                masks[channel] = try nextByte()
            }
            let mask = masks[channel]

            var noteValue: Int?
            var instrumentValue: Int?
            var volumeValue: Int?
            var commandValue: (Int, Int)?

            if mask & 0x01 != 0 {
                let value = try nextByte()
                lastNotes[channel] = value
                noteValue = value
            }
            if mask & 0x02 != 0 {
                let value = try nextByte()
                guard value <= 99 else {
                    throw ParserError.invalidPatternValue(
                        pattern: patternIndex, row: row, channel: channel,
                        field: "instrument", value: value
                    )
                }
                lastInstruments[channel] = value
                instrumentValue = value
            }
            if mask & 0x04 != 0 {
                let value = try nextByte()
                guard value <= 212 else {
                    throw ParserError.invalidPatternValue(
                        pattern: patternIndex, row: row, channel: channel,
                        field: "volume", value: value
                    )
                }
                lastVolumes[channel] = value
                volumeValue = value
            }
            if mask & 0x08 != 0 {
                let command = try nextByte()
                let value = try nextByte()
                guard command <= 31 else {
                    throw ParserError.invalidPatternValue(
                        pattern: patternIndex, row: row, channel: channel,
                        field: "command", value: command
                    )
                }
                lastCommands[channel] = (command, value)
                commandValue = (command, value)
            }

            if mask & 0x10 != 0 { noteValue = lastNotes[channel] }
            if mask & 0x20 != 0 { instrumentValue = lastInstruments[channel] }
            if mask & 0x40 != 0 { volumeValue = lastVolumes[channel] }
            if mask & 0x80 != 0 { commandValue = lastCommands[channel] }

            grid[row][channel] = makeNote(
                noteValue: noteValue,
                instrumentValue: instrumentValue,
                volumeValue: volumeValue,
                commandValue: commandValue,
                orderMap: orderMap,
                songLength: songLength
            )
        }

        return Pattern(rows: grid.map { Row(notes: $0) })
    }

    private static func makeNote(
        noteValue: Int?,
        instrumentValue: Int?,
        volumeValue: Int?,
        commandValue: (Int, Int)?,
        orderMap: [Int],
        songLength: Int
    ) -> Note {
        let key: Int
        if let noteValue {
            switch noteValue {
            case 0...119:
                key = noteValue
            case 255:
                key = Note.keyOff
            case 254:
                key = Note.keyCut
            default:
                key = Note.keyFade
            }
        } else {
            key = -1
        }

        let command = commandValue?.0 ?? 0
        var parameter = commandValue?.1 ?? 0
        if command == 2 { // Bxx: rohe Order-Position auf gefilterte Liste abbilden
            parameter = parameter < orderMap.count ? orderMap[parameter] : songLength
        }
        let effectPresent = commandValue != nil && command != 0
        let effectID = effectPresent ? ModuleEffect.impulseTrackerCommand(command) : 0

        return Note(
            instrument: instrumentValue ?? 0,
            period: 0,
            effectId: effectID,
            effectData: parameter,
            key: key,
            volume: volumeValue ?? -1,
            effectPresent: effectPresent
        )
    }
}
