import XCTest
@testable import SavageModPlayerCore

// Tests fuer die Bibliotheks-Schicht: Index laden/speichern, Abgleich mit dem
// Dateisystem (Fremdablagen und Fremdloeschungen), Anzeigebaum, Loeschen und
// das Zuruecksetzen.
//
// Alle Fixtures entstehen zur Laufzeit in einem Temp-Verzeichnis — im Repo
// liegen keine Moduldateien.
final class MusicLibraryTests: XCTestCase {

    private var workDir: URL!
    private var rootURL: URL!
    private var indexURL: URL!

    override func setUpWithError() throws {
        workDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("MusicLibraryTests-\(UUID().uuidString)", isDirectory: true)
        rootURL = workDir.appendingPathComponent("Library", isDirectory: true)
        // Der Index liegt bewusst NEBEN der Bibliothek, nicht darin.
        indexURL = workDir.appendingPathComponent("Support/library-index.json")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    // MARK: - Helfer

    private func makeLibrary() -> MusicLibrary {
        MusicLibrary(rootURL: rootURL, indexURL: indexURL)
    }

    // Legt eine Datei mit unterscheidbarem Inhalt in der Bibliothek ab.
    @discardableResult
    private func writeFile(_ relativePath: String, marker: UInt8 = 0x41) throws -> URL {
        let url = rootURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: marker, count: 64 + Int(marker)).write(to: url)
        return url
    }

    // Alle Moduldateien, die tatsaechlich auf der Platte liegen.
    private func modulesOnDisk() -> Set<String> {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        var result: Set<String> = []
        let base = rootURL.standardizedFileURL.path
        while let url = enumerator.nextObject() as? URL {
            guard PlaylistScanner.isModFile(url) else { continue }
            let path = url.standardizedFileURL.path
            if path.hasPrefix(base + "/") { result.insert(String(path.dropFirst(base.count + 1))) }
        }
        return result
    }

    func testRemoveRejectsAParentReplacedByASymlink() throws {
        try writeFile("Pack/song.mod")
        let library = makeLibrary()
        _ = try library.rescan()
        let item = try XCTUnwrap(library.item(withRelativePath: "Pack/song.mod"))
        let outside = workDir.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.moveItem(at: rootURL.appendingPathComponent("Pack"), to: outside)
        try FileManager.default.createSymbolicLink(
            at: rootURL.appendingPathComponent("Pack"), withDestinationURL: outside)

        XCTAssertThrowsError(try library.remove(item))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("song.mod").path))
        XCTAssertNotNil(library.item(withRelativePath: item.relativePath))
    }

    // MARK: - Index laden und speichern

    func testLoadWithoutIndexFileStartsEmpty() throws {
        let library = makeLibrary()
        XCTAssertNoThrow(try library.load())
        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertEqual(library.index.formatVersion, LibraryIndex.currentFormatVersion)
    }

    func testLoadWithBrokenIndexStartsEmptyInsteadOfThrowing() throws {
        try FileManager.default.createDirectory(
            at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("kein json".utf8).write(to: indexURL)

        let library = makeLibrary()
        XCTAssertNoThrow(try library.load())
        XCTAssertTrue(library.index.items.isEmpty)
    }

    // Neustart-Ersatz: eine zweite Instanz auf dieselben URLs muss denselben
    // Stand sehen.
    func testIndexSurvivesFreshInstance() throws {
        try writeFile("Chiptunes/4mat/tune.mod", marker: 0x01)
        try writeFile("Chiptunes/andere.s3m", marker: 0x02)

        let first = makeLibrary()
        try first.load()
        let report = try first.rescan()
        XCTAssertEqual(report.added.count, 2)

        let second = makeLibrary()
        try second.load()
        XCTAssertEqual(second.index.items.count, 2)
        let item = try XCTUnwrap(second.item(withRelativePath: "Chiptunes/4mat/tune.mod"))
        XCTAssertEqual(item.displayName, "tune.mod")
        XCTAssertEqual(item.folderPath, ["Chiptunes", "4mat"])
        XCTAssertEqual(second.url(for: item).path, rootURL.appendingPathComponent(item.relativePath).path)
        // Der Fingerabdruck ueberlebt das Speichern unveraendert.
        XCTAssertEqual(item.contentHash, try ContentHasher.fingerprint(of: second.url(for: item)).hash)
    }

    // MARK: - Abgleich mit dem Dateisystem

    func testRescanDetectsManualAddRemoveAndArchives() throws {
        try writeFile("bleibt.mod", marker: 0x10)
        try writeFile("verschwindet.xm", marker: 0x11)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        XCTAssertEqual(library.index.items.count, 2)

        // Nutzer legt per Dateien-App etwas dazu, loescht etwas und wirft ein
        // Archiv sowie eine belanglose Datei dazwischen.
        try writeFile("Neu/handgelegt.it", marker: 0x12)
        try FileManager.default.removeItem(at: rootURL.appendingPathComponent("verschwindet.xm"))
        try writeFile("Neu/sammlung.zip", marker: 0x13)
        try writeFile("Neu/liesmich.txt", marker: 0x14)

        let report = try library.rescan()

        XCTAssertEqual(report.added, ["Neu/handgelegt.it"])
        XCTAssertEqual(report.removed, ["verschwindet.xm"])
        XCTAssertEqual(report.unchanged, 1)
        XCTAssertEqual(report.archivesFound, ["Neu/sammlung.zip"])
        XCTAssertFalse(report.wasCancelled)
        // Weder Archiv noch Textdatei landen als Titel im Index.
        XCTAssertEqual(
            Set(library.index.items.map(\.relativePath)),
            ["bleibt.mod", "Neu/handgelegt.it"])
    }

    func testRescanSecondRunReportsEverythingUnchanged() throws {
        try writeFile("a.mod", marker: 0x20)
        try writeFile("Sub/b.mod", marker: 0x21)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        let second = try library.rescan()

        XCTAssertEqual(second.unchanged, 2)
        XCTAssertTrue(second.added.isEmpty)
        XCTAssertTrue(second.removed.isEmpty)
        XCTAssertTrue(second.changed.isEmpty)
    }

    // Finder oder ein anderer Prozess kann eine Verknuepfung direkt unter der
    // Bibliothekswurzel ablegen. Der Abgleich darf dadurch keine externe Datei
    // in den Index aufnehmen.
    func testRescanIgnoresSymbolicLinksToExternalModules() throws {
        let outside = workDir.appendingPathComponent("Ausserhalb/song.mod")
        try FileManager.default.createDirectory(
            at: outside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x23, count: 100).write(to: outside)
        let link = rootURL.appendingPathComponent("extern.mod")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let library = makeLibrary()
        try library.load()
        let report = try library.rescan()

        XCTAssertTrue(report.added.isEmpty)
        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
    }

    #if !os(Windows)
    func testRescanIgnoresNamedPipeWithModuleExtension() throws {
        let fifo = rootURL.appendingPathComponent("haenger.mod")
        try XCTSkipIf(mkfifo(fifo.path, 0o644) != 0, "FIFO liess sich nicht anlegen")
        let library = makeLibrary()
        try library.load()

        let report = try library.rescan()

        XCTAssertTrue(report.added.isEmpty)
        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fifo.path))
    }
    #endif

    // Wird eine bekannte Datei von aussen ersetzt, faellt das ueber Groesse
    // bzw. Zeitstempel auf und der Eintrag wird neu gehasht.
    func testRescanDetectsChangedContent() throws {
        let url = try writeFile("a.mod", marker: 0x30)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        let before = try XCTUnwrap(library.item(withRelativePath: "a.mod"))

        try Data(repeating: 0x31, count: 999).write(to: url)
        let report = try library.rescan()

        XCTAssertEqual(report.changed, ["a.mod"])
        let after = try XCTUnwrap(library.item(withRelativePath: "a.mod"))
        XCTAssertNotEqual(after.contentHash, before.contentHash)
        XCTAssertEqual(after.fileSize, 999)
    }

    // Nach einem Abbruch darf der Abgleich nichts loeschen — ueber die nicht
    // besuchten Dateien ist nichts bekannt.
    func testCancelledRescanKeepsKnownItems() throws {
        try writeFile("a.mod", marker: 0x40)
        try writeFile("b.mod", marker: 0x41)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()

        let report = try library.rescan(isCancelled: { true })
        XCTAssertTrue(report.wasCancelled)
        XCTAssertTrue(report.removed.isEmpty)
        XCTAssertEqual(library.index.items.count, 2)
    }

    // Ein Enumerationsfehler (unlesbares Unterverzeichnis) macht den Lauf
    // unvollstaendig: keine Loeschungen, Fehlertext im Bericht. Frueher
    // verschwanden dann alle nicht mehr besuchten Indexeintraege.
    func testEnumerationErrorKeepsKnownItemsAndIsReported() throws {
        try writeFile("frei.mod", marker: 0x42)
        try writeFile("Gesperrt/drin.mod", marker: 0x43)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        XCTAssertEqual(library.index.items.count, 2)

        let locked = rootURL.appendingPathComponent("Gesperrt", isDirectory: true)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }
        // Als root (z.B. CI-Container) greifen Dateirechte nicht.
        if (try? FileManager.default.contentsOfDirectory(atPath: locked.path)) != nil {
            throw XCTSkip("Dateirechte greifen in dieser Umgebung nicht (root?)")
        }

        let report = try library.rescan()
        XCTAssertNotNil(report.enumerationError)
        XCTAssertFalse(report.isComplete)
        XCTAssertTrue(report.removed.isEmpty, "Teil-Scan darf keine Loeschungen ableiten")
        XCTAssertNotNil(library.item(withRelativePath: "Gesperrt/drin.mod"))
        XCTAssertEqual(library.index.items.count, 2)
    }

    /// Scheitert die Typabfrage einer bereits enumerierten Datei, ist auch das
    /// ein Teil-Scan. Vorher wurde der Fehler mit `try?` verschluckt; weil der
    /// Pfad nie in `seen` gelangte, loeschte der Abgleich den real vorhandenen
    /// Indexeintrag anschliessend als angeblich verschwunden.
    func testResourceClassificationErrorKeepsKnownItemAndMarksScanIncomplete() throws {
        try writeFile("a.mod", marker: 0x44)
        let initial = makeLibrary()
        try initial.load()
        _ = try initial.rescan()

        let failing = MusicLibrary(
            rootURL: rootURL,
            indexURL: indexURL,
            resourceValuesReader: { url, keys in
                if url.lastPathComponent == "a.mod" {
                    throw NSError(
                        domain: "MusicLibraryTests", code: 44,
                        userInfo: [NSLocalizedDescriptionKey: "simulierter Metadatenfehler"])
                }
                return try url.resourceValues(forKeys: keys)
            })
        try failing.load()

        let report = try failing.rescan()

        XCTAssertFalse(report.isComplete)
        XCTAssertNotNil(report.enumerationError)
        XCTAssertTrue(report.removed.isEmpty)
        XCTAssertNotNil(failing.item(withRelativePath: "a.mod"))
    }

    /// Auch nach erfolgreicher Typabfrage kann das blockweise Lesen scheitern.
    /// Dann darf der Abgleich weder einen veralteten Fingerabdruck als aktuellen
    /// Erfolg ausgeben noch aus dem Teilbestand Loeschungen ableiten.
    func testFingerprintReadErrorKeepsKnownItemAndMarksScanIncomplete() throws {
        let file = try writeFile("a.mod", marker: 0x45)
        let initial = makeLibrary()
        try initial.load()
        _ = try initial.rescan()
        let original = try XCTUnwrap(initial.item(withRelativePath: "a.mod"))

        try Data(repeating: 0x46, count: 91).write(to: file)
        let failing = MusicLibrary(
            rootURL: rootURL,
            indexURL: indexURL,
            fingerprintReader: { url in
                if url.lastPathComponent == "a.mod" {
                    throw NSError(
                        domain: "MusicLibraryTests", code: 45,
                        userInfo: [NSLocalizedDescriptionKey: "simulierter Lesefehler"])
                }
                let fingerprint = try ContentHasher.fingerprint(of: url)
                return (fingerprint.hash, fingerprint.size)
            })
        try failing.load()

        let report = try failing.rescan()

        XCTAssertFalse(report.isComplete)
        XCTAssertTrue(report.enumerationError?.contains("Lesefehler") == true)
        XCTAssertTrue(report.changed.isEmpty)
        XCTAssertTrue(report.removed.isEmpty)
        XCTAssertEqual(failing.item(withRelativePath: "a.mod")?.contentHash,
                       original.contentHash)
    }

    // MARK: - Anzeigebaum

    func testFolderTreeMatchesPlaylistOrder() throws {
        try writeFile("zzz.mod", marker: 0x50)
        try writeFile("Beta/b.mod", marker: 0x51)
        try writeFile("Alpha/a2.mod", marker: 0x52)
        try writeFile("Alpha/a10.mod", marker: 0x53)
        try writeFile("Alpha/Inner/deep.mod", marker: 0x54)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()

        let tree = library.folderTree()
        XCTAssertEqual(tree.subfolders.map(\.name), ["Alpha", "Beta"])
        XCTAssertEqual(tree.files.map(\.displayName), ["zzz.mod"])
        XCTAssertEqual(tree.subfolders[0].files.map(\.displayName), ["a2.mod", "a10.mod"])
        XCTAssertEqual(tree.subfolders[0].subfolders[0].path, "Alpha/Inner")

        // Anzeige- und Abspielreihenfolge sind dieselbe Tiefensuche.
        let flat = PlaylistScanner.flattenedFiles(tree).map(\.displayName)
        XCTAssertEqual(flat, ["deep.mod", "a2.mod", "a10.mod", "b.mod", "zzz.mod"])
    }

    // MARK: - Loeschen

    func testRemoveDropsFileIndexEntryAndEmptyFolders() throws {
        try writeFile("Ordner/nur-hier.mod", marker: 0x60)
        try writeFile("bleibt.mod", marker: 0x61)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()

        let item = try XCTUnwrap(library.item(withRelativePath: "Ordner/nur-hier.mod"))
        try library.remove(item)

        XCTAssertNil(library.item(withRelativePath: "Ordner/nur-hier.mod"))
        XCTAssertEqual(library.index.items.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("Ordner").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rootURL.appendingPathComponent("bleibt.mod").path))
        // Die Wurzel selbst bleibt stehen.
        XCTAssertTrue(FileManager.default.fileExists(atPath: rootURL.path))
    }

    func testRemoveAllReportsUnreadableRootAndPreservesKnownItems() throws {
        try writeFile("keep.mod", marker: 0x70)
        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: rootURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rootURL.path) }
        if (try? FileManager.default.contentsOfDirectory(atPath: rootURL.path)) != nil {
            throw XCTSkip("Dateirechte greifen in dieser Umgebung nicht")
        }
        XCTAssertThrowsError(try library.removeAll())
        XCTAssertNotNil(library.item(withRelativePath: "keep.mod"))
    }

    func testRemoveAllEmptiesRootAndIndex() throws {
        try writeFile("Ordner/a.mod", marker: 0x70)
        try writeFile("b.mod", marker: 0x71)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        try library.removeAll()

        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rootURL.path), [])
    }

    // MARK: - Zuruecksetzen

    func testResetWipesLibraryIsIdempotentAndAllowsNewImport() throws {
        try writeFile("Ordner/a.mod", marker: 0x80)
        try writeFile("Ordner/tief/b.mod", marker: 0x81)
        try writeFile("c.mod", marker: 0x82)

        let cacheDir = workDir.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try Data([0x00]).write(to: cacheDir.appendingPathComponent("extrakt.tmp"))

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        XCTAssertEqual(library.index.items.count, 3)

        var favoritesCleared = false
        let report = try LibraryReset.reset(
            library: library,
            temporaryDirectories: [cacheDir],
            options: LibraryReset.Options(removeIndex: true, clearFavorites: true),
            favoritesCleaner: { favoritesCleared = true })

        // 3 Moduldateien + 1 Cache-Datei, dazu die beiden Ordner.
        XCTAssertEqual(report.removedFiles, 4)
        XCTAssertEqual(report.removedDirectories, 2)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertTrue(favoritesCleared)
        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexURL.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rootURL.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cacheDir.path), [])

        // Zweiter Aufruf: nichts mehr da, trotzdem kein Fehler.
        let again = try LibraryReset.reset(
            library: library, temporaryDirectories: [cacheDir])
        XCTAssertEqual(again.removedFiles, 0)
        XCTAssertEqual(again.removedDirectories, 0)
        XCTAssertTrue(again.failures.isEmpty)

        // Und danach laesst sich wieder befuellen.
        let source = workDir.appendingPathComponent("Neu/Sammlung", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(repeating: 0x90, count: 32).write(to: source.appendingPathComponent("frisch.mod"))

        let importer = LibraryImporter(library: library)
        let importReport = try importer.importContents(of: [source])
        XCTAssertEqual(importReport.imported, ["Sammlung/frisch.mod"])
        XCTAssertEqual(modulesOnDisk(), ["Sammlung/frisch.mod"])
    }

    // Scheitert das Loeschen teilweise, wird der Index aus dem verbliebenen
    // Bestand neu aufgebaut statt geleert — die Oberflaeche zeigte sonst eine
    // leere Bibliothek, obwohl Dateien real erhalten blieben.
    func testResetWithUndeletableContentRebuildsIndexFromRemainder() throws {
        try writeFile("Ordner/a.mod", marker: 0x85)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        XCTAssertEqual(library.index.items.count, 1)

        // Den Unterordner schreibschuetzen: sein Inhalt (a.mod) laesst sich
        // dann nicht loeschen, und damit auch der Ordner selbst nicht.
        let locked = rootURL.appendingPathComponent("Ordner", isDirectory: true)
        let probe = locked.appendingPathComponent("__probe__.tmp")
        try Data([0x01]).write(to: probe)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }
        // Als root (z.B. CI-Container) greifen Dateirechte nicht: laesst sich
        // die Probe trotz Schreibschutz loeschen, ist der Fall nicht pruefbar.
        if (try? FileManager.default.removeItem(at: probe)) != nil {
            throw XCTSkip("Dateirechte greifen in dieser Umgebung nicht (root?)")
        }

        let report = try LibraryReset.reset(library: library)

        XCTAssertFalse(report.failures.isEmpty)
        // Der Index spiegelt den realen Restbestand, nicht eine leere Bibliothek.
        XCTAssertNotNil(library.item(withRelativePath: "Ordner/a.mod"))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: rootURL.appendingPathComponent("Ordner/a.mod").path))
    }

    // Der Verzeichnis-Enumerator laesst sich gar nicht erst anlegen. Frueher
    // besuchte die Schleife dann keine einzige Datei, der Lauf galt trotzdem
    // als vollstaendig — und der Loeschabgleich entfernte JEDEN bekannten
    // Eintrag, obwohl der Bestand unveraendert auf der Platte lag.
    //
    // Nur auf Apple-Plattformen: Unter Linux (Swift 6) ist auch die
    // URL-Variante von `enumerator` eine Extension-Methode und laesst sich
    // nicht ueberschreiben — der Praeparat-FileManager ist dort nicht baubar
    // (belegt: Compile-Fehler im Linux-CI-Lauf vom 2026-08-07).
    #if canImport(Darwin)
    func testMissingEnumeratorKeepsIndexAndIsReportedAsIncomplete() throws {
        try writeFile("a.mod", marker: 0x60)
        try writeFile("b.mod", marker: 0x61)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        XCTAssertEqual(library.index.items.count, 2)

        // Zweite Bibliothek auf denselben Pfaden, aber mit einem FileManager,
        // der keinen Enumerator herausgibt.
        let blind = MusicLibrary(rootURL: rootURL, indexURL: indexURL, fileManager: EnumeratorlessFileManager())
        try blind.load()
        XCTAssertEqual(blind.index.items.count, 2)

        let report = try blind.rescan()

        XCTAssertNotNil(report.enumerationError)
        XCTAssertFalse(report.isComplete)
        XCTAssertTrue(report.removed.isEmpty, "ohne Enumerator darf nichts als geloescht gelten")
        XCTAssertEqual(blind.index.items.count, 2)
    }
    #endif

    // Laesst sich schon die Bibliothekswurzel nicht auflisten, ist der Reset
    // nicht vollstaendig. Frueher blieb `failures` leer, der Index wurde
    // geleert und der Wiederaufbau unterblieb — Bericht und Oberflaeche
    // meldeten einen sauberen Reset, waehrend real jede Datei liegen blieb.
    func testResetReportsUnlistableLibraryRootAndKeepsIndex() throws {
        try writeFile("a.mod", marker: 0x86)

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()
        XCTAssertEqual(library.index.items.count, 1)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: rootURL.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: rootURL.path)
        }
        // Als root (z.B. CI-Container) greifen Dateirechte nicht.
        if (try? FileManager.default.contentsOfDirectory(atPath: rootURL.path)) != nil {
            throw XCTSkip("Dateirechte greifen in dieser Umgebung nicht (root?)")
        }

        let report = try LibraryReset.reset(library: library)

        XCTAssertFalse(report.failures.isEmpty, "unlesbare Wurzel muss im Bericht stehen")
        XCTAssertEqual(report.removedFiles, 0)
        XCTAssertFalse(report.archivesComplete,
                       "unvollstaendiger Rescan darf die bekannte Archivliste nicht ersetzen")
        XCTAssertNotNil(report.enumerationError,
                        "der verschluckte Rescan-Fehler muss bis zum Aufrufer gelangen")
        XCTAssertNotNil(library.item(withRelativePath: "a.mod"),
                        "der bekannte Bestand darf nicht verschwinden")
    }

    // Scheitert NUR eine Temp-/Cache-Bereinigung, ist die Bibliothek trotzdem
    // leer: Dann gilt die Option „Indexdatei loeschen" unveraendert. Frueher
    // baute ein sachfremder Temp-Fehler den Index neu auf und legte die gerade
    // geloeschte Indexdatei wieder an.
    func testTemporaryDirectoryFailureStillRemovesIndexFile() throws {
        try writeFile("a.mod", marker: 0x87)

        let cacheDir = workDir.appendingPathComponent("Caches", isDirectory: true)
        let lockedCache = cacheDir.appendingPathComponent("fest", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedCache, withIntermediateDirectories: true)
        try Data([0x02]).write(to: lockedCache.appendingPathComponent("drin.tmp"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: lockedCache.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: lockedCache.path)
        }
        let probe = lockedCache.appendingPathComponent("drin.tmp")
        if (try? FileManager.default.removeItem(at: probe)) != nil {
            throw XCTSkip("Dateirechte greifen in dieser Umgebung nicht (root?)")
        }

        let library = makeLibrary()
        try library.load()
        _ = try library.rescan()

        let report = try LibraryReset.reset(
            library: library,
            temporaryDirectories: [cacheDir],
            options: LibraryReset.Options(removeIndex: true))

        XCTAssertFalse(report.failures.isEmpty, "der Temp-Fehler gehoert in den Bericht")
        XCTAssertTrue(library.index.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: indexURL.path),
                       "die Indexdatei muss trotz Temp-Fehler geloescht bleiben")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rootURL.path), [])
    }

    // MARK: - Unveraendert-Heuristik

    // Abgleich (`rescan`) und Dedupe (`LibraryImporter`) entscheiden mit
    // derselben Regel, ob eine Datei neu gehasht werden muss. Sie lag frueher
    // doppelt vor; liefen die Fassungen auseinander, haette derselbe Bestand je
    // nach Weg als geaendert oder als unveraendert gegolten.
    func testMatchesFileOnDiskRule() {
        let indexed = Date(timeIntervalSince1970: 1_000_000)
        let item = LibraryItem(
            relativePath: "a/b.mod", displayName: "b.mod", fileSize: 4096,
            contentHash: "abc", addedAt: indexed, modifiedAt: indexed)

        XCTAssertTrue(item.matchesFileOnDisk(size: 4096, modifiedAt: indexed))
        // Ganze Sekunden mancher Dateisysteme: unter 1 s gilt als gleich.
        XCTAssertTrue(item.matchesFileOnDisk(size: 4096, modifiedAt: indexed.addingTimeInterval(0.9)))
        XCTAssertFalse(item.matchesFileOnDisk(size: 4096, modifiedAt: indexed.addingTimeInterval(1.1)))
        XCTAssertFalse(item.matchesFileOnDisk(size: 4097, modifiedAt: indexed))

        // Unbekannte Merkmale zaehlen als veraendert — lieber einmal zu viel
        // hashen als eine Aenderung verschlucken.
        XCTAssertFalse(item.matchesFileOnDisk(size: nil, modifiedAt: indexed))
        XCTAssertFalse(item.matchesFileOnDisk(size: 4096, modifiedAt: nil))

        // Ein alter Indexeintrag ohne modifiedAt muss einmal neu gehasht werden.
        let legacy = LibraryItem(
            relativePath: "a/b.mod", displayName: "b.mod", fileSize: 4096,
            contentHash: "abc", addedAt: indexed, modifiedAt: nil)
        XCTAssertFalse(legacy.matchesFileOnDisk(size: 4096, modifiedAt: indexed))

        // Eine 0-Byte-Datei mit unlesbarer Groessenangabe darf nicht als
        // unveraendert durchgehen.
        let empty = LibraryItem(
            relativePath: "leer.mod", displayName: "leer.mod", fileSize: 0,
            contentHash: "d41d8", addedAt: indexed, modifiedAt: indexed)
        XCTAssertFalse(empty.matchesFileOnDisk(size: nil, modifiedAt: indexed))
    }

    // MARK: - Fingerabdruck

    func testFingerprintIsStableAndContentSensitive() throws {
        let a = workDir.appendingPathComponent("a.bin")
        let b = workDir.appendingPathComponent("b.bin")
        let c = workDir.appendingPathComponent("c.bin")
        // Groesser als ein Leseblock, damit auch der Blockuebergang mitlaeuft.
        let bytes = Data((0..<(300 * 1024)).map { UInt8($0 % 251) })
        try bytes.write(to: a)
        try bytes.write(to: b)
        var changed = bytes
        changed[123_456] = changed[123_456] &+ 1
        try changed.write(to: c)

        let first = try ContentHasher.fingerprint(of: a)
        let second = try ContentHasher.fingerprint(of: b)
        let third = try ContentHasher.fingerprint(of: c)

        XCTAssertEqual(first.hash, second.hash)
        XCTAssertEqual(first.size, Int64(bytes.count))
        XCTAssertNotEqual(first.hash, third.hash)
        XCTAssertEqual(first.hash.count, 32)

        // Leere Datei: kein Sonderfall, nur ein anderer Wert.
        let empty = workDir.appendingPathComponent("leer.bin")
        try Data().write(to: empty)
        let emptyPrint = try ContentHasher.fingerprint(of: empty)
        XCTAssertEqual(emptyPrint.size, 0)
        XCTAssertNotEqual(emptyPrint.hash, first.hash)
    }
}

// FileManager, der nie einen Verzeichnis-Enumerator herausgibt. Genau das kann
// real passieren (fehlende Rechte, verschwundenes Verzeichnis); mit Rechten
// allein laesst sich der Fall nicht zuverlaessig erzwingen.
//
// Die URL-Variante von `enumerator` liegt in einer Swift-Erweiterung und ist
// deshalb nicht ueberschreibbar. Auf Apple-Plattformen ist die eigentliche
// Methode die von Objective-C geerbte
// `enumeratorAtURL:includingPropertiesForKeys:options:errorHandler:` — genau
// die wird hier per Selektor ersetzt, und die Erweiterung ruft sie auf. Unter
// Linux (Swift 6) gibt es keinen solchen Unterbau, dort ist der Praeparat-
// FileManager nicht baubar; der zugehoerige Test ist auf Apple-Plattformen
// begrenzt.
#if canImport(Darwin)
private final class EnumeratorlessFileManager: FileManager {
    override func __enumerator(
        at url: URL,
        includingPropertiesForKeys keys: [URLResourceKey]?,
        options mask: FileManager.DirectoryEnumerationOptions = [],
        errorHandler handler: ((URL, any Error) -> Bool)? = nil
    ) -> FileManager.DirectoryEnumerator? {
        nil
    }
}
#endif
