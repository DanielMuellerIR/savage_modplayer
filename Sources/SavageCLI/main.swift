import Foundation
import SavageModPlayerCore
#if os(Windows)
import CRT
if CommandLine.arguments.dropFirst() == ["--version"] {
    print(windowsBuildID)
    exit(0)
}
#endif

// Kopflose Kommandozeilen-Schnittstelle zum Core: lädt ein Tracker-Modul (MOD/
// S3M/XM/IT), rendert es mit DERSELBEN DSP-Engine wie die App zu einer WAV-Datei
// und/oder gibt die geparste Struktur als Text aus. Zweck: XM-/DSP-Korrektheit
// headless prüfen (A/B gegen Referenz-Renderer wie openmpt123), ohne die GUI
// bedienen zu müssen. Gleichzeitig das Fundament des geplanten Linux-CLI-Ports.
//
// Nutzung:
//   savage-cli <datei> [--out <pfad.wav>] [--seconds N] [--rate R]
//              [--normalize] [--no-interp] [--info] [--pattern N] [--quiet]
//              [--stdout] [--play]
//   savage-cli --list <ordner> [--play]
//
// Ohne --out schreibt der Renderer neben die Eingabe (<datei>.wav). --info gibt
// nur die Modul-Struktur aus (kein Render). --normalize hebt den Pegel an (wie
// Quick Look); für rohe Vergleiche weglassen. --stdout schreibt rohes PCM nach
// stdout (Pipe-Wiedergabe, z.B. `savage-cli x.mod --stdout | aplay ...`).
// --list scannt einen Ordner und listet die spielbaren Module; zusammen mit
// --play wird der Ordner stattdessen als Playlist abgespielt. An einem Terminal
// steuern Leertaste/p, n, b und q die laufende Wiedergabe.

struct Options {
    var input: String?
    var output: String?
    var seconds: Double = 0        // 0 = ganzer Song (bis endReached, Kappung 600 s)
    var rate: Double = 44100
    var rateExplicit = false       // wurde --rate ausdruecklich angegeben?
    var normalize = false
    var interpolation = true
    var infoOnly = false
    var dumpPattern: Int?          // Order-Index, dessen Pattern als Text ausgegeben wird
    var quiet = false
    var toStdout = false           // rohes PCM-s16le nach stdout statt in eine WAV-Datei
    var listDir: String?           // Ordner rekursiv nach spielbaren Modulen durchsuchen
    var play = false               // Echtzeit-Wiedergabe ueber die Audio-Ausgabe der Plattform
}

let cliMinSampleRate = 8_000.0

enum CLIError: Error, LocalizedError {
    case missingValue(String)
    case invalidValue(option: String, value: String, expected: String)
    case unknownOption(String)
    case duplicateInput(String)
    case incompatibleOptions(String)

    var errorDescription: String? {
        switch self {
        case .missingValue(let option):
            return PresentationLanguage.current.text("Wert für \(option) fehlt.", "Missing value for \(option).")
        case .invalidValue(let option, let value, let expected):
            return PresentationLanguage.current.text("Ungültiger Wert für \(option): '\(value)' (erwartet: \(expected)).", "Invalid value for \(option): “\(value)” (expected \(expected)).")
        case .unknownOption(let option):
            return PresentationLanguage.current.text("Unbekannte Option: \(option).", "Unknown option: \(option).")
        case .duplicateInput(let value):
            return PresentationLanguage.current.text("Mehr als eine Eingabedatei angegeben: \(value).", "More than one input file was specified: \(value).")
        case .incompatibleOptions(let detail):
            return PresentationLanguage.current.text("Unvereinbare Optionen: \(detail).", "Incompatible options: \(detail).")
        }
    }
}

func parseArgs(_ argv: [String]) throws -> Options {
    var o = Options()
    var i = 0
    func value(after option: String) throws -> String {
        guard i + 1 < argv.count else { throw CLIError.missingValue(option) }
        return argv[i + 1]
    }
    while i < argv.count {
        let a = argv[i]
        switch a {
        case "--out", "-o":
            o.output = try value(after: a); i += 1
        case "--seconds", "-s":
            let raw = try value(after: a)
            guard let seconds = Double(raw), seconds.isFinite,
                  seconds >= 0, seconds <= ModuleRenderer.maxDurationSeconds else {
                throw CLIError.invalidValue(
                    option: a, value: raw,
                    expected: PresentationLanguage.current.text("0...\(Int(ModuleRenderer.maxDurationSeconds)) endliche Sekunden", "finite number of seconds from 0 to \(Int(ModuleRenderer.maxDurationSeconds))")
                )
            }
            o.seconds = seconds; i += 1
        case "--rate", "-r":
            let raw = try value(after: a)
            guard let rate = Double(raw), rate.isFinite,
                  rate >= cliMinSampleRate,
                  rate <= ModuleRenderer.maxSampleRate else {
                throw CLIError.invalidValue(
                    option: a, value: raw,
                    expected: "\(Int(cliMinSampleRate))...\(Int(ModuleRenderer.maxSampleRate)) Hz"
                )
            }
            o.rate = rate; o.rateExplicit = true; i += 1
        case "--normalize":      o.normalize = true
        case "--no-interp":      o.interpolation = false
        case "--info":           o.infoOnly = true
        case "--pattern":
            let raw = try value(after: a)
            guard let pattern = Int(raw), pattern >= 0 else {
                throw CLIError.invalidValue(option: a, value: raw, expected: PresentationLanguage.current.text("nichtnegative Ganzzahl", "nonnegative integer"))
            }
            o.dumpPattern = pattern; i += 1
        case "--quiet", "-q":    o.quiet = true
        case "--stdout":         o.toStdout = true
        case "--play":           o.play = true
        case "--list":           o.listDir = try value(after: a); i += 1
        case "--help", "-h":     printUsageAndExit(0)
        default:
            if a.hasPrefix("-") { throw CLIError.unknownOption(a) }
            guard o.input == nil else { throw CLIError.duplicateInput(a) }
            o.input = a
        }
        i += 1
    }
    if o.toStdout, o.normalize {
        throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--stdout kann nicht peak-normalisieren, weil der Stream sofort ausgegeben wird", "--stdout cannot apply peak normalization because it streams immediately"))
    }
    if o.toStdout, o.output != nil {
        throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--stdout und --out", "--stdout and --out"))
    }
    // --play ist Echtzeit ueber die Plattform-Audioausgabe: Render-Optionen
    // wuerden dort still ignoriert. Lieber sofort ablehnen, als dass ein
    // gueltig aussehender Aufruf Ausgabepfad, Stream, Normalisierung oder
    // Samplerate verwirft.
    if o.play {
        if o.output != nil { throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--play und --out", "--play and --out")) }
        if o.toStdout { throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--play und --stdout", "--play and --stdout")) }
        if o.normalize { throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--play und --normalize", "--play and --normalize")) }
        if o.rateExplicit {
            throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--play und --rate (Echtzeit nutzt die Geraete-Samplerate)", "--play and --rate (playback uses the audio device sample rate)"))
        }
        // Dasselbe gilt fuer die Analyse-Ausgaben: Der --play-Zweig steht im
        // Ablauf VOR ihnen, `savage-cli modul.mod --play --info` startete also
        // die Wiedergabe, statt die angeforderte Textausgabe zu liefern — eine
        // Automatisierung, die eine endliche Ausgabe erwartet, blieb daran
        // hängen.
        if o.infoOnly { throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--play und --info", "--play and --info")) }
        if o.dumpPattern != nil { throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--play und --pattern", "--play and --pattern")) }
    }
    // Eingabedatei UND --list zusammen: Vorher gewann still --list und die Datei
    // verschwand kommentarlos. Ein Aufruf, dessen eine Haelfte wirkungslos ist,
    // gehoert abgelehnt statt halb ausgefuehrt.
    if o.listDir != nil, let input = o.input {
        throw CLIError.incompatibleOptions(PresentationLanguage.current.text("--list und die Eingabedatei \(input)", "--list and the input file \(input)"))
    }
    return o
}

func printUsageAndExit(_ status: Int32 = 2) -> Never {
    let output = status == 0 ? FileHandle.standardOutput : FileHandle.standardError
    let german = """
    savage-cli — headless Tracker-Modul-Renderer (MOD/S3M/XM/IT)

    savage-cli <datei> [optionen]
    savage-cli --list <ordner> [--play] [optionen]
      -o, --out <pfad>     WAV-Ausgabepfad (Standard: <datei>.wav)
      -s, --seconds N      Renderdauer 0...600 s (0 = ganzer Song, max. 600 s)
      -r, --rate R         Samplerate 8000...192000 Hz (Standard 44100)
          --normalize      Peak-Normalisierung (wie Quick Look; sonst roh)
          --no-interp      lineare Interpolation aus
          --info           nur Modul-Struktur ausgeben (IT intern analysierbar)
          --pattern N      Pattern an Order-Position N als Text ausgeben
      -q, --quiet          keine Fortschrittsausgabe
          --stdout         rohes PCM (s16le, stereo) nach stdout statt in eine Datei
          --list <ordner>  Ordner rekursiv nach spielbaren Modulen durchsuchen;
                           mit --play wird der Ordner als Playlist abgespielt
          --play           Echtzeit-Wiedergabe (macOS: AVAudioEngine, Linux: ALSA)

    Tasten waehrend --play (nur an einem Terminal):
      Leertaste, p   Pause / weiter
      n, Pfeil →     naechster Titel
      b, Pfeil ←     vorheriger Titel
      q              beenden

    Beispiele:
      savage-cli song.mod --stdout | aplay -f S16_LE -c2 -r44100
      savage-cli --list ~/mods --play

    """
    let english = """
    savage-cli — headless tracker module renderer (MOD/S3M/XM/IT)

    savage-cli <file> [options]
    savage-cli --list <folder> [--play] [options]
      -o, --out <path>     WAV output path (default: <file>.wav)
      -s, --seconds N      render 0...600 s (0 = whole track, up to 600 s)
      -r, --rate R         sample rate 8000...192000 Hz (default: 44100)
          --normalize      peak normalization (as in Quick Look)
          --no-interp      disable linear interpolation
          --info           print module structure (including IT details)
          --pattern N      print the pattern at order position N
      -q, --quiet          suppress progress messages
          --stdout         write raw stereo PCM (s16le) to stdout
          --list <folder>  find playable modules recursively
                           use --play to play them as a playlist
          --play           play in real time (macOS: AVAudioEngine, Linux: ALSA)

    Keys during --play (in a terminal):
      Space, p       pause or resume
      n, Right       next track
      b, Left        previous track
      q              quit

    Examples:
      savage-cli song.mod --stdout | aplay -f S16_LE -c2 -r44100
      savage-cli --list ~/mods --play

    """
    writeCLIText(PresentationLanguage.current.text(german, english), to: output)
    exit(status)
}

func log(_ s: String, quiet: Bool) {
    if !quiet { writeCLIText(s + "\n", to: .standardError) }
}

// ---- Struktur-Ausgabe (--info) ----------------------------------------------

func noteName(_ key: Int) -> String {
    // 0-basierter Halbton-Key -> "C-4" o.ä.; Spezialnoten separat markieren.
    if key == Note.keyOff { return "===" }
    if key == Note.keyCut { return "^^^" }
    if key == Note.keyFade { return "~~~" }
    guard key >= 0 else { return "..." }
    let names = ["C-", "C#", "D-", "D#", "E-", "F-", "F#", "G-", "G#", "A-", "A#", "B-"]
    return names[key % 12] + String(key / 12)
}

func printInfo(_ mod: Mod) {
    print(PresentationLanguage.current.text("Name:            \(mod.name.isEmpty ? "(leer)" : mod.name)", "Name:            \(mod.name.isEmpty ? "(empty)" : mod.name)"))
    print("Format:          \(mod.format)")
    print(PresentationLanguage.current.text("Kanäle:          \(mod.usedChannelCount) genutzt, \(mod.displayChannelCount) sichtbar, \(mod.channelCount) technisch", "Channels:        \(mod.usedChannelCount) used, \(mod.displayChannelCount) visible, \(mod.channelCount) total"))
    print(PresentationLanguage.current.text("Song-Länge:      \(mod.length) Positionen", "Song length:     \(mod.length) positions"))
    print("Patterns:        \(mod.patterns.count)")
    print(PresentationLanguage.current.text("Order-Tabelle:   \(mod.patternTable)", "Order table:     \(mod.patternTable)"))
    print(PresentationLanguage.current.text("Start-Speed/BPM: \(mod.initialSpeed) Ticks/Zeile @ \(mod.initialTempo) BPM", "Init speed/BPM:  \(mod.initialSpeed) ticks/row @ \(mod.initialTempo) BPM"))
    print(PresentationLanguage.current.text("Gesamtlautst.:   \(mod.initialGlobalVolume)", "Global volume:   \(mod.initialGlobalVolume)"))
    print(PresentationLanguage.current.text("Lineare Freq.:   \(mod.linearFrequency)", "Linear freq.:    \(mod.linearFrequency)"))
    if mod.format == .it {
        printITInfo(mod)
        return
    }
    let realInstruments = mod.instruments.compactMap { $0 }
    print(PresentationLanguage.current.text("Instrumente:     \(realInstruments.count)", "Instruments:     \(realInstruments.count)"))
    for inst in realInstruments {
        let env = inst.volumeEnvelope
        let envDesc: String
        if let e = env {
            let pts = e.points.map { "(\($0.frame),\($0.value))" }.joined(separator: " ")
            envDesc = "volEnv[sus=\(e.sustainEnabled ? String(e.sustainPoint) : "-"),loop=\(e.loopEnabled ? "\(e.loopStart)..\(e.loopEnd)" : "-")]: \(pts)"
        } else {
            envDesc = "volEnv=none"
        }
        let av = inst.autoVibrato.map { "autoVib[t\($0.type) d\($0.depth) r\($0.rate) sw\($0.sweep)]" } ?? "autoVib=none"
        print(String(format: "  #%02d '%@'  samples=%d fadeout=%d  %@  %@",
                     inst.index, inst.name, inst.samples.count, inst.fadeout, envDesc, av))
        for (si, s) in inst.samples.enumerated() {
            let loop = s.loopType == .none ? "none" : "\(s.loopType)[\(s.loopStart)..\(s.loopStart + s.loopLength)]"
            print(String(format: "      s%d '%@' len=%d vol=%d ft=%d rel=%d pan=%.2f loop=%@",
                         si, s.name, s.pcm.count, s.volume, s.finetune, s.relativeNote, s.panning, loop))
        }
        if !inst.keymap.isEmpty {
            // Nur ausgeben, wenn nicht trivial (alles Sample 0).
            let distinct = Set(inst.keymap)
            if distinct.count > 1 {
                print("      keymap: \(inst.keymap.map { String($0) }.joined(separator: ""))")
            }
        }
    }
}

func envelopeDescription(_ label: String, _ envelope: Envelope?) -> String {
    guard let envelope else { return "\(label)=none" }
    let points = envelope.points.map { "(\($0.frame),\($0.value))" }.joined(separator: " ")
    let sustain = envelope.sustainEnabled
        ? "\(envelope.sustainStart)..\(envelope.sustainEnd)"
        : "-"
    let loop = envelope.loopEnabled ? "\(envelope.loopStart)..\(envelope.loopEnd)" : "-"
    return "\(label)[mode=\(envelope.valueMode.rawValue),sus=\(sustain),loop=\(loop),carry=\(envelope.carryEnabled)]: \(points)"
}

func printITInfo(_ mod: Mod) {
    if let properties = mod.itProperties {
        if let identity = properties.trackerIdentity {
            print("Tracker:          \(identity.displayName)")
        }
        print(String(
            format: PresentationLanguage.current.text(
                "IT-Versionen:    cwtv=0x%04X (Ersteller), cmwt=0x%04X (benötigte IT-Semantik)",
                "IT versions:     cwtv=0x%04X (creator), cmwt=0x%04X (required IT semantics)"),
            properties.createdWithVersion,
            properties.compatibleWithVersion
        ))
        print(PresentationLanguage.current.text("IT-Modus:         \(properties.usesInstruments ? "Instrument" : "Sample")", "IT mode:         \(properties.usesInstruments ? "Instrument" : "Sample")"))
        print("IT-Mix/PanSep:    \(properties.mixVolume) / \(properties.panSeparation)")
        if case let .impulseTracker(compatibility)? = mod.playbackSemantics {
            print("IT-Flags:         oldFx=\(compatibility.oldEffects) compatGxx=\(compatibility.compatibleGxx)")
        }
        if let extensions = properties.openMPTExtensions {
            let created = extensions.createdWithVersion?.displayName ?? "-"
            let saved = extensions.lastSavedWithVersion?.displayName ?? "-"
            print(PresentationLanguage.current.text("OpenMPT-Version:  erstellt \(created), zuletzt gespeichert \(saved)", "OpenMPT version: created with \(created), last saved with \(saved)"))
            print(PresentationLanguage.current.text("OpenMPT-Timing:   \(tempoModeName(extensions.tempoMode)), Rows/Beat \(extensions.rowsPerBeat.map(String.init) ?? "Header/4"), Rows/Takt \(extensions.rowsPerMeasure.map(String.init) ?? "Header/16")", "OpenMPT timing:  \(tempoModeName(extensions.tempoMode)), rows/beat \(extensions.rowsPerBeat.map(String.init) ?? "Header/4"), rows/measure \(extensions.rowsPerMeasure.map(String.init) ?? "Header/16")"))
            print("OpenMPT-Mix:      Level \(extensions.rawMixLevel.map(String.init) ?? "Header"), Sample-/Synth-Preamp \(extensions.samplePreamp.map(String.init) ?? "Header")/\(extensions.synthPreamp.map(String.init) ?? "-")")
            print(PresentationLanguage.current.text("Erweiterungen:    \(extensions.chunks.count) strukturierte Chunks", "Extensions:      \(extensions.chunks.count) structured chunks"))
            for chunk in extensions.chunks {
                print("  \(chunk.context.rawValue).\(chunk.id) [\(chunk.classification.rawValue), \(chunk.size) B]: \(chunk.summary)")
            }
            if !extensions.playBehaviours.isEmpty {
                let flags = extensions.playBehaviours.map {
                    "\($0.bit):\($0.behaviour?.displayName ?? PresentationLanguage.current.text("unbekannt", "unknown"))"
                }.joined(separator: ", ")
                print("MSF.-Bits:        \(flags)")
            }
        }
        if let findings = properties.capabilityReport?.findings.filter({ $0.detected }) {
            print(PresentationLanguage.current.text("Capabilities:     \(findings.count) erkannte Merkmale", "Capabilities:     \(findings.count) recognized features"))
            for finding in findings {
                let use = finding.used
                    ? PresentationLanguage.current.text("verwendet", "used")
                    : PresentationLanguage.current.text("nicht verwendet", "unused")
                print("  \(finding.identifier): \(capabilitySupportName(finding.support)), \(use) — \(finding.detail)")
            }
        }
    }
    if !mod.compatibilityWarnings.isEmpty {
        print(PresentationLanguage.current.text("Einschränkungen:", "Limitations:"))
        for warning in mod.compatibilityWarnings { print(PresentationLanguage.current.text("  WARNUNG: \(warning)", "  WARNING: \(warning)")) }
    } else {
        print(PresentationLanguage.current.text("Einschränkungen:  keine hörbar relevanten", "Limitations:     none that affect playback"))
    }

    let instruments = mod.instruments.compactMap { $0 }
    print(PresentationLanguage.current.text("Instrumente:     \(instruments.count)", "Instruments:     \(instruments.count)"))
    for instrument in instruments {
        if let properties = instrument.itProperties {
            let pan = properties.defaultPanning.map(String.init) ?? "sample/channel"
            print(String(
                format: "  #%02d '%@' NNA=%d DCT=%d DCA=%d fade=%d gv=%d pan=%@ pps=%d/center%d",
                instrument.index, instrument.name,
                properties.newNoteAction.rawValue,
                properties.duplicateCheckType.rawValue,
                properties.duplicateCheckAction.rawValue,
                instrument.fadeout,
                properties.globalVolume,
                pan,
                properties.pitchPanSeparation,
                properties.pitchPanCenter
            ))
            let cutoff = properties.initialFilterCutoff.map(String.init) ?? "-"
            let resonance = properties.initialFilterResonance.map(String.init) ?? "-"
            print("      swing vol/pan=\(properties.randomVolumeVariation)/\(properties.randomPanningVariation) filter=\(cutoff)/\(resonance)")
            if properties.midiChannel > 0 {
                print(PresentationLanguage.current.text("      MIDI-Kanal/Programm/Bank=\(properties.midiChannel)/\(properties.midiProgram)/\(properties.midiBank) (nicht wiedergegeben)", "      MIDI channel/program/bank=\(properties.midiChannel)/\(properties.midiProgram)/\(properties.midiBank) (not played)"))
            }
        } else {
            print(String(format: "  #%02d '%@' fade=%d", instrument.index, instrument.name, instrument.fadeout))
        }
        print("      \(envelopeDescription("volEnv", instrument.volumeEnvelope))")
        print("      \(envelopeDescription("panEnv", instrument.panningEnvelope))")
        print("      \(envelopeDescription("pitchEnv", instrument.pitchEnvelope))")
        if let mapping = instrument.noteSampleMapping {
            let empty = mapping.entries.count { $0.sampleID == 0 }
            let transposed = mapping.entries.enumerated().count { $0.offset != $0.element.targetNote }
            let sampleIDs = Set(mapping.entries.map(\.sampleID).filter { $0 > 0 }).sorted()
            print("      notemap entries=120 samples=\(sampleIDs) empty=\(empty) transposed=\(transposed)")
            let exceptions = mapping.entries.enumerated().compactMap { source, entry -> String? in
                guard entry.sampleID == 0 || entry.targetNote != source else { return nil }
                return "\(noteName(source))->\(noteName(entry.targetNote))/S\(entry.sampleID)"
            }
            if !exceptions.isEmpty { print("      notemap exceptions: \(exceptions.joined(separator: " "))") }
        }
    }

    let samples = mod.samplePool.enumerated().compactMap { index, sample in
        sample.map { (index, $0) }
    }
    print("Samples:         \(samples.count)")
    for (index, sample) in samples {
        let loop = sample.loopType == .none
            ? "none"
            : "\(sample.loopType)[\(sample.loopStart)..\(sample.loopStart + sample.loopLength)]"
        let sustain = sample.sustainLoop.map {
            "\($0.type)[\($0.start)..\($0.start + $0.length)]"
        } ?? "none"
        let properties = sample.itProperties
        print(String(
            format: "  S%02d '%@' len=%d vol=%d gv=%d c5=%d pan=%@ loop=%@ sustain=%@ stereo=%@",
            index, sample.name, sample.pcm.count, sample.volume,
            properties?.globalVolume ?? 64,
            properties?.c5Speed ?? sample.c2spd,
            properties?.defaultPanning.map(String.init) ?? "-",
            loop,
            sustain,
            sample.rightPCM == nil ? "no" : "yes"
        ))
    }
}

func tempoModeName(_ mode: ITTempoMode) -> String {
    switch mode {
    case .classic: return PresentationLanguage.current.text("klassisch", "classic")
    case .alternative: return PresentationLanguage.current.text("alternativ", "alternative")
    case .modern: return "modern"
    }
}

func capabilitySupportName(_ support: ITCapabilitySupport) -> String {
    switch support {
    case .supported: return PresentationLanguage.current.text("unterstützt", "supported")
    case .irrelevantForPCM: return PresentationLanguage.current.text("für PCM-IT irrelevant", "irrelevant to PCM playback")
    case .metadataOnly: return PresentationLanguage.current.text("nur Metadaten", "metadata only")
    case .midiOrPluginOnly: return PresentationLanguage.current.text("nur MIDI/Plugin", "MIDI or plug-in only")
    case .unsupported: return PresentationLanguage.current.text("nicht unterstützt", "unsupported")
    case .differentPlayback: return PresentationLanguage.current.text("abweichende Wiedergabe", "playback differs")
    }
}

func dumpPattern(_ mod: Mod, orderIndex: Int) {
    guard orderIndex >= 0, orderIndex < mod.patternTable.count else {
        print(PresentationLanguage.current.text("Order-Index \(orderIndex) außerhalb 0..\(mod.patternTable.count - 1)", "Order index \(orderIndex) is outside 0..\(mod.patternTable.count - 1)"))
        return
    }
    let patIdx = mod.patternTable[orderIndex]
    guard patIdx >= 0, patIdx < mod.patterns.count else { print(PresentationLanguage.current.text("Pattern-Index ungültig", "Invalid pattern index")); return }
    let pat = mod.patterns[patIdx]
    print(PresentationLanguage.current.text("--- Order \(orderIndex) -> Pattern \(patIdx) (\(pat.rows.count) Zeilen, \(mod.channelCount) Kanäle) ---", "--- Order \(orderIndex) -> pattern \(patIdx) (\(pat.rows.count) rows, \(mod.channelCount) channels) ---"))
    for (r, row) in pat.rows.enumerated() {
        var cells: [String] = []
        for ch in 0..<min(mod.channelCount, row.notes.count) {
            let n = row.notes[ch]
            // Note: bei XM key-basiert, bei MOD period-basiert.
            let nn: String
            if n.key >= 0 || n.key == Note.keyOff || n.key == Note.keyCut { nn = noteName(n.key) }
            else if n.period > 0 { nn = String(format: "p%03d", Int(n.period)) }
            else { nn = "..." }
            let inst = n.instrument > 0 ? String(format: "%02d", n.instrument) : ".."
            let vol = n.volCmd > 0 ? String(format: "%02X", n.volCmd) : ".."
            let fx = n.hasEffect ? String(format: "%02X%02X", n.effectId & 0xFF, n.effectData & 0xFF) : "...."
            cells.append("\(nn) \(inst) \(vol) \(fx)")
        }
        print(String(format: "%02d| %@", r, cells.joined(separator: " | ")))
    }
}

// ---- Hauptprogramm ----------------------------------------------------------

let opts: Options
do {
    opts = try parseArgs(Array(CommandLine.arguments.dropFirst()))
} catch {
    writeCLIText(PresentationLanguage.current.text("Argumentfehler: \(error.localizedDescription)\n", "Argument error: \(error.localizedDescription)\n"), to: .standardError)
    exit(2)
}

// --list: Ordner scannen. Ohne --play werden die Treffer nur ausgegeben (ein
// Pfad je Zeile, damit die Ausgabe pipe-/skriptfreundlich bleibt); mit --play
// werden sie der Reihe nach abgespielt. Beides braucht keine Eingabedatei.
if let listDir = opts.listDir {
    let dirURL = cliURL(listDir, isDirectory: true)
    #if os(Windows)
    let isDirectory = (try? WindowsFileOperations.isDirectory(at: dirURL, followingLinks: true)) == true
    #else
    var isDir: ObjCBool = false
    let isDirectory = FileManager.default.fileExists(atPath: dirURL.path, isDirectory: &isDir) && isDir.boolValue
    #endif
    guard isDirectory else {
        writeCLIText(PresentationLanguage.current.text("Fehler: Kein Ordner: \(listDir)\n", "Error: Not a folder: \(listDir)\n"), to: .standardError)
        exit(1)
    }
    guard let modules = playableModules(in: dirURL) else {
        writeCLIText(PresentationLanguage.current.text("Fehler: Ordner nicht lesbar: \(listDir)\n", "Error: Could not read folder: \(listDir)\n"), to: .standardError)
        exit(1)
    }
    if opts.play {
        guard !modules.isEmpty else {
            writeCLIText(PresentationLanguage.current.text("Fehler: Keine spielbaren Module in \(listDir)\n", "Error: No playable modules in \(listDir)\n"), to: .standardError)
            exit(1)
        }
        log(PresentationLanguage.current.text("\(modules.count) spielbare Module in \(listDir)", "\(modules.count) playable modules in \(listDir)"), quiet: opts.quiet)
        exit(runRealtimePlayback(
            modules: modules,
            seconds: opts.seconds,
            useInterpolation: opts.interpolation,
            quiet: opts.quiet
        ))
    }
    for url in modules { print(cliPath(url)) }
    log(PresentationLanguage.current.text("\(modules.count) spielbare Module in \(listDir)", "\(modules.count) playable modules in \(listDir)"), quiet: opts.quiet)
    exit(modules.isEmpty ? 1 : 0)
}

guard let inputPath = opts.input else { printUsageAndExit() }

// --play mit einer einzelnen Datei laeuft durch denselben Wiedergabepfad wie
// eine Playlist — eine Liste mit einem Eintrag. Das steht vor dem Einlesen
// weiter unten, weil der Wiedergabepfad Lesen und Parsen selbst uebernimmt und
// die Datei sonst zweimal gelesen wuerde.
if opts.play {
    exit(runRealtimePlayback(
        modules: [cliURL(inputPath)],
        seconds: opts.seconds,
        useInterpolation: opts.interpolation,
        quiet: opts.quiet
    ))
}

let inputURL = cliURL(inputPath)
let data: Data
do {
    data = try readRegularInput(at: inputURL)
} catch {
    writeCLIText(
        PresentationLanguage.current.text("Fehler: Datei nicht lesbar: \(inputPath): \(error.localizedDescription)\n", "Error: Could not read file \(inputPath): \(error.localizedDescription)\n"), to: .standardError)
    exit(1)
}

let mod: Mod
do {
    mod = try ModuleLoader.parse(data: data)
} catch {
    writeCLIText(PresentationLanguage.current.text("Parse-Fehler: \(error.localizedDescription)\n", "Could not parse module: \(error.localizedDescription)\n"), to: .standardError)
    exit(1)
}

if opts.infoOnly || opts.dumpPattern != nil {
    printInfo(mod)
    if let p = opts.dumpPattern { print(""); dumpPattern(mod, orderIndex: p) }
    exit(0)
}

let maxDuration = opts.seconds > 0 ? opts.seconds : 600.0
log(PresentationLanguage.current.text("Rendere '\(mod.name.isEmpty ? inputURL.lastPathComponent : mod.name)' (\(mod.format), \(mod.channelCount) ch) …", "Rendering “\(mod.name.isEmpty ? inputURL.lastPathComponent : mod.name)” (\(mod.format), \(mod.channelCount) ch)…"), quiet: opts.quiet)

let started = Date()

// Pipe-Ausgabe zieht blockweise direkt aus derselben Render-Engine wie die
// Live-Wiedergabe. Kein kompletter Song und keine WAV liegen dabei im Speicher.
if opts.toStdout {
    let format = PCMFormat(sampleRate: opts.rate, channels: 2)
    let frameLimit: UInt64
    do {
        frameLimit = try ModuleRenderer.validatedFrameLimit(
            sampleRate: opts.rate,
            maxDurationSeconds: maxDuration
        )
    } catch {
        writeCLIText(PresentationLanguage.current.text("Render-Fehler: \(error.localizedDescription)\n", "Render error: \(error.localizedDescription)\n"), to: .standardError)
        exit(1)
    }
    let source = ModulePCMSource(
        mod: mod,
        format: format,
        maxFrames: frameLimit,
        useInterpolation: opts.interpolation
    )
    let sink = StdoutPCMSink(format: format)
    do {
        try sink.start(render: source.renderBlock())
    } catch {
        writeCLIText(PresentationLanguage.current.text("Render-Fehler: \(error.localizedDescription)\n", "Render error: \(error.localizedDescription)\n"), to: .standardError)
        exit(1)
    }
    let reason = sink.waitUntilFinished()
    switch reason {
    case .sourceFinished, .outputClosed:
        let elapsed = Date().timeIntervalSince(started)
        let renderedSeconds = Double(source.deliveredFrames) / opts.rate
        log(
            String(
                format: PresentationLanguage.current.text("Fertig: %.1f s Audio nach stdout (in %.2f s gestreamt)", "Done: %.1f s of audio to stdout (streamed in %.2f s)"),
                renderedSeconds,
                elapsed
            ),
            quiet: opts.quiet
        )
        exit(0)
    case .stopped:
        exit(0)
    case .failed(let detail):
        writeCLIText(PresentationLanguage.current.text("Render-Fehler: \(detail)\n", "Render error: \(detail)\n"), to: .standardError)
        exit(1)
    case .notStarted:
        writeCLIText(PresentationLanguage.current.text("Render-Fehler: Stream startete nicht.\n", "Render error: Stream did not start.\n"), to: .standardError)
        exit(1)
    }
}

let wav: Data
do {
    wav = try ModuleRenderer.renderWavData(
        mod: mod,
        sampleRate: opts.rate,
        maxDurationSeconds: maxDuration,
        normalize: opts.normalize,
        useInterpolation: opts.interpolation
    )
} catch {
    writeCLIText(PresentationLanguage.current.text("Render-Fehler: \(error.localizedDescription)\n", "Render error: \(error.localizedDescription)\n"), to: .standardError)
    exit(1)
}
let elapsed = Date().timeIntervalSince(started)

// data-Chunk-Größe steht ab Byte 40 (nach 44-Byte-Header).
let audioBytes = max(0, wav.count - 44)
let renderedSeconds = Double(audioBytes) / (opts.rate * 4.0) // 16-Bit-Stereo = 4 Byte/Frame

let outPath = opts.output ?? (inputPath + ".wav")
do {
    try wav.write(to: cliURL(outPath))
} catch {
    writeCLIText(PresentationLanguage.current.text("Schreib-Fehler: \(error.localizedDescription)\n", "Write error: \(error.localizedDescription)\n"), to: .standardError)
    exit(1)
}

log(String(format: PresentationLanguage.current.text("Fertig: %@ (%.1f s Audio, in %.2f s gerendert)", "Done: %@ (%.1f s of audio, rendered in %.2f s)"), outPath, renderedSeconds, elapsed), quiet: opts.quiet)
print(outPath)
