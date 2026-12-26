#if os(Windows)
import CArchive
import Foundation

/// Libarchive verwendet denselben geprüften Handle bis zum Ende. Die
/// Pufferadresse bleibt für libarchive bis zum nächsten Callback gültig.
private final class Windows7zInput {
    let file: WindowsFileHandle
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 65_536, alignment: 1)

    init(file: WindowsFileHandle) { self.file = file }
    deinit { buffer.deallocate() }
}

extension PlaylistScanner {
    // Für 7z verwenden wir unter Windows libarchive direkt. Die Bibliothek
    // dekodiert ausschließlich Daten. Die Zielpfade bestimmt der ZIP-Leser.
    static func unpackWindows7z(
        _ archive: URL, into destination: URL, limits: ArchiveUnpackLimits, isCancelled: () -> Bool
    ) throws -> ArchiveUnpackResult {
        let invalid = ArchiveError.unsupportedFormat(archive.lastPathComponent)
        guard !isCancelled() else { throw ArchiveError.cancelled }
        var locale = SavageArchiveLocale()
        guard savage_archive_begin_utf8_locale(&locale) != 0 else { throw invalid }
        defer { savage_archive_end_utf8_locale(&locale) }
        guard let file = try? WindowsFileOperations.openRegularFile(archive),
              let reader = archive_read_new() else { throw invalid }
        let input = Windows7zInput(file: file)
        defer { withExtendedLifetime(input) { _ = archive_read_free(reader) } }
        guard archive_read_support_format_7zip(reader) == ARCHIVE_OK,
              archive_read_set_callback_data(reader, Unmanaged.passUnretained(input).toOpaque()) == ARCHIVE_OK,
              archive_read_set_read_callback(reader, { _, context, data in
                  guard let context, let data else { return -1 }
                  let input = Unmanaged<Windows7zInput>.fromOpaque(context).takeUnretainedValue()
                  guard let count = try? input.file.read(into: input.buffer) else { return -1 }
                  data.pointee = UnsafeRawPointer(input.buffer.baseAddress)
                  return la_ssize_t(count)
              }) == ARCHIVE_OK,
              archive_read_set_seek_callback(reader, { _, context, offset, origin in
                  guard let context else { return Int64(ARCHIVE_FATAL) }
                  let input = Unmanaged<Windows7zInput>.fromOpaque(context).takeUnretainedValue()
                  guard let position = try? input.file.seek(origin: origin, distance: offset),
                        let result = Int64(exactly: position) else { return Int64(ARCHIVE_FATAL) }
                  return result
              }) == ARCHIVE_OK,
              archive_read_open1(reader) == ARCHIVE_OK else { throw invalid }

        let root = try WindowsFileOperations.standardizedURL(destination, isDirectory: true)
        try WindowsFileOperations.createDirectories(at: root)
        var targets = Set<String>()
        var count = 0, total: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if isCancelled() { throw ArchiveError.cancelled }
            var item: OpaquePointer?
            let status = archive_read_next_header(reader, &item)
            if status == ARCHIVE_EOF { break }
            guard status == ARCHIVE_OK, let item, let rawName = archive_entry_pathname_w(item) else { throw invalid }
            count += 1
            guard count <= limits.maxEntries else { throw ArchiveError.tooManyEntries }
            let name = String(decodingCString: rawName, as: UTF16.self)
            let parts = try ZipArchiveReader.safeRelativeComponents(for: name)
            let canonicalTarget = parts.map { $0.precomposedStringWithCanonicalMapping.lowercased() }.joined(separator: "/")
            guard targets.insert(canonicalTarget).inserted else {
                throw ZipArchiveError.duplicateEntryPath(name)
            }
            switch savage_archive_kind(item) {
            case 2: continue
            case 1: break
            default: throw ZipArchiveError.unsafeEntryPath(name)
            }
            let size = archive_entry_size(item)
            guard size >= 0, size <= limits.maxUncompressedBytes - total,
                  size <= ZipArchiveReader.Limits.default.maxEntryUncompressedBytes else {
                throw ArchiveError.archiveTooLarge
            }
            let candidate = URL(fileURLWithPath: name)
            let target = try (isModFile(candidate) || isArchive(candidate))
                ? ZipArchiveReader.prepareTargetURL(root: root, components: parts, name: name) : nil
            let output: WindowsFileHandle?
            do { output = try target.map { try WindowsFileOperations.createExclusiveFile(at: $0) } }
            catch CocoaError.fileWriteFileExists { throw ZipArchiveError.duplicateEntryPath(name) }
            var complete = false
            defer {
                try? output?.close()
                if !complete, let target { try? WindowsFileOperations.removeFile(at: target) }
            }
            var written: Int64 = 0
            while true {
                if isCancelled() { throw ArchiveError.cancelled }
                let length = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                guard length >= 0 else { throw invalid }
                if length == 0 { break }
                written += Int64(length)
                guard written <= size else { throw ArchiveError.archiveTooLarge }
                try output?.write(contentsOf: Data(buffer.prefix(Int(length))))
            }
            guard written == size else { throw invalid }
            try output?.close()
            complete = true
            total += written
        }
        return ArchiveUnpackResult(unsupportedEntries: 0, totalUncompressedBytes: total, entryCount: count)
    }

    // Nur Tests, die externe Archive mit bsdtar erzeugen, benötigen das Werkzeug.
    public static var bsdtarURL: URL? { nil }
}
#endif
