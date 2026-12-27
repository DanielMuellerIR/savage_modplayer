#if os(Windows)
import CWinFiles
import Foundation

public struct WindowsFileStamp: Equatable, Sendable {
    let size: Int64
    let volume: UInt64
    let idLow: UInt64
    let idHigh: UInt64
    let modifiedTicks: Int64
    let createdTicks: Int64

    fileprivate init(_ value: SWFStamp) {
        size = value.size
        volume = value.volume
        idLow = value.id_low
        idHigh = value.id_high
        createdTicks = value.created_ticks
        modifiedTicks = value.modified_ticks
    }
}

public final class WindowsFileHandle {
    private var handle: SWFHandle?

    fileprivate init(_ handle: SWFHandle) { self.handle = handle }

    deinit { try? close() }

    public func read(upToCount count: Int) throws -> Data? {
        guard UInt32(exactly: count) != nil else { throw CocoaError(.fileReadUnknown) }
        if count == 0 { return Data() }
        var data = Data(count: count)
        let actual = try data.withUnsafeMutableBytes { try read(into: $0) }
        if actual == 0 { return nil }
        data.count = actual
        return data
    }

    func read(into bytes: UnsafeMutableRawBufferPointer) throws -> Int {
        guard let handle, let length = UInt32(exactly: bytes.count) else { throw CocoaError(.fileReadUnknown) }
        var actual: UInt32 = 0
        try WindowsFileOperations.check(swf_read(handle, bytes.baseAddress, length, &actual))
        return Int(actual)
    }

    public func write(contentsOf data: Data) throws {
        guard let handle else { throw CocoaError(.fileWriteUnknown) }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < bytes.count {
                let size = min(bytes.count - offset, 16 * 1024 * 1024)
                try WindowsFileOperations.check(swf_write(handle, bytes.baseAddress?.advanced(by: offset), UInt32(size)))
                offset += size
            }
        }
    }

    public func seek(toOffset offset: UInt64) throws {
        guard let position = Int64(exactly: offset) else { throw CocoaError(.fileReadUnknown) }
        _ = try seek(origin: Int32(SWF_FROM_BEGIN), distance: position)
    }

    public func seekToEnd() throws -> UInt64 { try seek(origin: Int32(SWF_FROM_END), distance: 0) }
    public func offset() throws -> UInt64 { try seek(origin: Int32(SWF_FROM_CURRENT), distance: 0) }

    /// Win32 und die C-Laufzeit verwenden dieselben drei Seek-Ursprünge.
    func seek(origin: Int32, distance: Int64) throws -> UInt64 {
        guard let handle else { throw CocoaError(.fileReadUnknown) }
        var position: UInt64 = 0
        try WindowsFileOperations.check(swf_seek(handle, origin, distance, &position))
        return position
    }

    public func synchronize() throws {
        guard let handle else { throw CocoaError(.fileWriteUnknown) }
        try WindowsFileOperations.check(swf_flush(handle))
    }

    public func close() throws {
        guard let handle else { return }
        self.handle = nil
        try WindowsFileOperations.check(swf_close(handle))
    }
}

public enum WindowsFileOperations {
    private struct Path {
        let root: String
        let components: [String]
        var extended: String { root + components.joined(separator: "\\") }

        init(_ url: URL) throws {
            guard url.isFileURL, let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            var path = parts.path.replacingOccurrences(of: "\\", with: "/")
            if let host = parts.host, !host.isEmpty {
                path = "//" + host + path
            }
            if path.hasPrefix("///") { path.removeFirst() }
            if path.uppercased().hasPrefix("//?/UNC/") { path = "//" + path.dropFirst(8) }
            else if path.hasPrefix("//?/") { path = String(path.dropFirst(4)) }
            guard !path.contains("\0") else { throw CocoaError(.fileReadInvalidFileName) }
            var names = path.split(separator: "/").map(String.init)
            if path.hasPrefix("//") {
                guard names.count >= 2, names[0] != ".", names[0] != "..", names[1] != ".", names[1] != "..",
                      !names[0].contains(":"), !names[1].contains(":"),
                      !["PIPE", "MAILSLOT"].contains(names[1].uppercased()) else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                root = "\\\\?\\UNC\\" + names[0] + "\\" + names[1] + "\\"
                names.removeFirst(2)
            } else {
                guard let drive = names.first, drive.utf8.count == 2, drive.last == ":", let letter = drive.utf8.first,
                      (65...90).contains(letter) || (97...122).contains(letter) else {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                root = "\\\\?\\" + drive + "\\"
                names.removeFirst()
            }
            var components: [String] = []
            for name in names {
                if name == "." { continue }
                if name == ".." {
                    guard !components.isEmpty else { throw CocoaError(.fileReadInvalidFileName) }
                    components.removeLast()
                } else {
                    guard !name.contains(":") else { throw CocoaError(.fileReadInvalidFileName) }
                    components.append(name)
                }
            }
            self.components = components
        }
    }

    // UNC-Server müssen als URL-Host erhalten bleiben. Das gilt auch für Pfade,
    // die Qt mit Schrägstrichen liefert, und für erweiterte Win32-Pfade.
    public static func url(filePath: String, isDirectory: Bool = false) -> URL {
        var path = filePath.replacingOccurrences(of: "\\", with: "/")
        if path.uppercased().hasPrefix("//?/UNC/") { path = "//" + path.dropFirst(8) }
        else if path.hasPrefix("//?/") {
            let drivePath = path.dropFirst(4)
            guard drivePath.utf8.dropFirst().first == 58,
                  drivePath.utf8.dropFirst(2).first == 47 else { return URL(string: "invalid:windows-path")! }
            path = String(drivePath)
        } else if path.hasPrefix("//./") { return URL(string: "invalid:windows-path")! }
        if path.hasPrefix("//"), let separator = path.dropFirst(2).firstIndex(of: "/") {
            var parts = URLComponents()
            parts.scheme = "file"
            parts.host = String(path[path.index(path.startIndex, offsetBy: 2)..<separator])
            parts.path = String(path[separator...])
            if isDirectory && !parts.path.hasSuffix("/") { parts.path += "/" }
            if let url = parts.url { return url }
        }
        let bytes = Array(path.utf8.prefix(3))
        if bytes.count == 3, bytes[1] == 58, bytes[2] == 47 {
            var parts = URLComponents()
            parts.scheme = "file"
            parts.host = ""
            parts.path = "/" + path
            if isDirectory && !parts.path.hasSuffix("/") { parts.path += "/" }
            if let url = parts.url { return url }
        }
        return URL(fileURLWithPath: path, isDirectory: isDirectory)
    }

    public static func standardizedURL(_ url: URL, isDirectory: Bool? = nil) throws -> URL {
        try self.url(filePath: Path(url).extended, isDirectory: isDirectory ?? url.hasDirectoryPath)
    }

    /// Win32-Pfad für APIs, die einen Pfad-String statt einer Datei-URL erwarten.
    public static func fileSystemPath(_ url: URL, extended: Bool = false) throws -> String {
        let path = try Path(url).extended
        if extended { return path }
        if path.hasPrefix("\\\\?\\UNC\\") { return "\\\\" + path.dropFirst(8) }
        return String(path.dropFirst(4))
    }

    static func resolvedURL(_ url: URL) -> URL {
        (try? existingURL(url)) ?? (try? standardizedURL(url)) ?? url
    }

    static func existingURL(_ url: URL) throws -> URL {
        try withWidePath(Path(url).extended) { input in
            func resolve(capacity: Int) throws -> (length: Int, path: String?) {
                try withUnsafeTemporaryAllocation(of: UInt16.self, capacity: capacity) { buffer in
                    var length: UInt32 = 0
                    try check(swf_resolve(input, buffer.baseAddress, UInt32(capacity), &length))
                    guard length < capacity else { return (Int(length), nil) }
                    return (Int(length), String(decoding: buffer.prefix(Int(length)), as: UTF16.self))
                }
            }
            let first = try resolve(capacity: 512)
            let resolved: String?
            if let path = first.path { resolved = path }
            else if first.length <= 32_768 { resolved = try resolve(capacity: first.length).path }
            else { resolved = nil }
            guard let resolved else { throw CocoaError(.fileReadInvalidFileName) }
            return self.url(filePath: resolved, isDirectory: url.hasDirectoryPath)
        }
    }

    static func relativePath(of url: URL, under root: URL) throws -> String? {
        let source = try Path(url)
        let base = try Path(root)
        guard source.root.caseInsensitiveCompare(base.root) == .orderedSame,
              source.components.count > base.components.count,
              zip(source.components, base.components).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame }) else { return nil }
        return source.components.dropFirst(base.components.count).joined(separator: "/")
    }

    static func canonicalKey(_ url: URL) throws -> String {
        try Path(url).extended.lowercased()
    }

    private static func withWidePath<T>(_ path: String, _ body: (UnsafePointer<UInt16>) throws -> T) rethrows -> T {
        try (Array(path.utf16) + [0]).withUnsafeBufferPointer { try body($0.baseAddress!) }
    }

    static func check(_ code: UInt32) throws {
        guard code != 0 else { return }
        switch swf_error_kind(code) {
        case Int32(SWF_ERROR_MISSING): throw CocoaError(.fileNoSuchFile)
        case Int32(SWF_ERROR_EXISTS): throw CocoaError(.fileWriteFileExists)
        default: throw NSError(domain: "Win32ErrorDomain", code: Int(code))
        }
    }

    private static func entryKind(_ path: String) throws -> Int32? {
        var kind: Int32 = 0
        let code = withWidePath(path) { swf_entry_kind($0, &kind) }
        if swf_error_kind(code) == Int32(SWF_ERROR_MISSING) { return nil }
        try check(code)
        return kind
    }

    public static func entryExists(at url: URL) throws -> Bool {
        try entryKind(Path(url).extended) != nil
    }

    public static func isDirectory(at url: URL, followingLinks: Bool = false) throws -> Bool {
        let kind = try entryKind(Path(url).extended)
        if followingLinks, kind == Int32(SWF_ENTRY_REPARSE_POINT) {
            return try entryKind(Path(resolvedURL(url)).extended) == Int32(SWF_ENTRY_DIRECTORY)
        }
        return kind == Int32(SWF_ENTRY_DIRECTORY)
    }

    static func validateEntry(at url: URL, isDirectory: Bool) throws {
        guard let actual = try entryKind(Path(url).extended) else { return }
        let expected = isDirectory ? SWF_ENTRY_DIRECTORY : SWF_ENTRY_FILE
        guard actual == Int32(expected) else { throw CocoaError(.fileWriteNoPermission) }
    }

    public static func rejectReparsePoints(in url: URL) throws {
        let path = try Path(url)
        var current = path.root
        for component in path.components {
            current += component
            guard let kind = try entryKind(current) else { return }
            guard kind != Int32(SWF_ENTRY_REPARSE_POINT) else { throw CocoaError(.fileReadInvalidFileName) }
            current += "\\"
        }
    }

    static func openStampedFile(_ url: URL, rejectReparsePoints: Bool) throws -> (WindowsFileHandle, WindowsFileStamp) {
        var raw: SWFHandle?
        var stamp = SWFStamp()
        let code = try withWidePath(Path(url).extended) {
            swf_open_regular($0, rejectReparsePoints ? 1 : 0, &raw, &stamp)
        }
        try check(code)
        guard let raw else { throw CocoaError(.fileReadUnknown) }
        return (WindowsFileHandle(raw), WindowsFileStamp(stamp))
    }

    public static func openRegularFile(_ url: URL, rejectReparsePoints: Bool = true) throws -> WindowsFileHandle {
        try openStampedFile(url, rejectReparsePoints: rejectReparsePoints).0
    }

    public static func regularFileStamp(at url: URL) throws -> WindowsFileStamp? {
        do {
            let (handle, stamp) = try openStampedFile(url, rejectReparsePoints: true)
            try handle.close()
            return stamp
        } catch CocoaError.fileNoSuchFile { return nil }
    }

    public static func createExclusiveFile(at url: URL) throws -> WindowsFileHandle {
        var raw: SWFHandle?
        try check(withWidePath(Path(url).extended) { swf_create_exclusive($0, &raw) })
        guard let raw else { throw CocoaError(.fileWriteUnknown) }
        return WindowsFileHandle(raw)
    }

    public static func createExclusive(_ data: Data, at url: URL) throws {
        let handle = try createExclusiveFile(at: url)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            try? removeFile(at: url)
            throw error
        }
    }

    public static func createDirectoryExclusive(at url: URL) throws {
        try check(withWidePath(Path(url).extended) { swf_create_directory_exclusive($0) })
    }

    static func createDirectories(at url: URL) throws {
        let path = try Path(url)
        var current = path.root
        for component in path.components {
            current += component
            let result = withWidePath(current) { swf_create_directory_exclusive($0) }
            if result != 0 {
                guard swf_error_kind(result) == Int32(SWF_ERROR_EXISTS),
                      try entryKind(current) == Int32(SWF_ENTRY_DIRECTORY) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            current += "\\"
        }
    }

    public static func removeFile(at url: URL) throws {
        try check(withWidePath(Path(url).extended) { swf_remove_file($0) })
    }

    /// Prüfen, sichern und entfernen immer am selben Dateihandle. Auch bei einer
    /// Kollision während des Wechsels wird kein neuer Zielname überschrieben.
    public static func publish(_ source: URL, to destination: URL, matching expected: WindowsFileStamp) throws {
        func openForRename(_ url: URL) throws -> (SWFHandle, WindowsFileStamp) {
            var handle: SWFHandle?
            var stamp = SWFStamp()
            try check(withWidePath(Path(url).extended) { swf_open_for_rename($0, &handle, &stamp) })
            guard let handle else { throw CocoaError(.fileWriteUnknown) }
            return (handle, WindowsFileStamp(stamp))
        }
        let (replacement, _) = try openForRename(source)
        defer { _ = swf_close(replacement) }
        let (original, actual) = try openForRename(destination)
        defer { _ = swf_close(original) }
        guard actual == expected, actual.idLow != 0 || actual.idHigh != 0 else {
            throw CocoaError(.fileWriteFileExists)
        }
        let target = try Path(destination).extended
        let backup = destination.deletingLastPathComponent().appendingPathComponent("Savage-Backup-\(UUID()).wav")
        let backupPath = try fileSystemPath(backup)
        try check(withWidePath(Path(backup).extended) { swf_rename_exclusive(original, $0) })
        let result = withWidePath(target) { swf_rename_exclusive(replacement, $0) }
        if result != 0 {
            if withWidePath(target, { swf_rename_exclusive(original, $0) }) == 0 { try check(result) }
        } else if swf_delete_open_file(original) == 0 { return }
        let detail = result == 0
            ? PresentationLanguage.current.text("Export gespeichert. Sicherung bleibt unter", "Export saved. Backup retained at")
            : PresentationLanguage.current.text("Ziel belegt. Original gesichert unter", "Destination busy. Original saved at")
        throw NSError(domain: "SavageDesktop", code: 3, userInfo: [NSLocalizedDescriptionKey: "\(detail) \(backupPath)"])
    }

    public static func publish(_ source: URL, to destination: URL, replacing: Bool = false) throws {
        let from = try Path(source).extended
        let to = try Path(destination).extended
        try check(withWidePath(from) { fromName in
            withWidePath(to) { toName in swf_publish(fromName, toName, replacing ? 1 : 0) }
        })
    }

    static func writeAtomically(_ data: Data, to destination: URL) throws {
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".savage-\(UUID().uuidString).tmp")
        try createExclusive(data, at: staging)
        defer { try? removeFile(at: staging) }
        try publish(staging, to: destination, replacing: true)
    }

    static func withJournalLock<T>(at url: URL, _ body: () throws -> T) throws -> T {
        var raw: SWFHandle?
        let code = try withWidePath(Path(url).extended) { swf_lock($0, &raw) }
        if swf_error_kind(code) == Int32(SWF_ERROR_BUSY) { throw CollectionExchangePersistenceError.busy }
        guard code == 0, let raw else { throw CollectionExchangePersistenceError.unreadable }
        defer { swf_unlock(raw) }
        return try body()
    }
}
#endif
