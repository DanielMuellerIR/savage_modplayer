import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct LibraryFileStamp: Codable, Equatable, Sendable {
    let size: Int64
    let device: UInt64
    let inode: UInt64
    #if os(Windows)
    let inodeHigh: UInt64?
    #endif
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
}

enum LibraryFileReadError: Error { case unavailable, oversized }

final class LibraryFileReader {
    let stamp: LibraryFileStamp
    #if os(Windows)
    private let handle: WindowsFileHandle
    #else
    private let handle: FileHandle
    #endif

    init(_ url: URL) throws {
        guard url.isFileURL else { throw LibraryFileReadError.unavailable }
        #if os(Windows)
        do {
            let (opened, value) = try WindowsFileOperations.openStampedFile(url, rejectReparsePoints: false)
            guard value.size >= 0 else { throw LibraryFileReadError.unavailable }
            // FILETIME zählt 100-ns-Intervalle seit 1601-01-01. Der Index speichert Unix-Zeit.
            stamp = LibraryFileStamp(size: value.size, device: value.volume, inode: value.idLow,
                                     inodeHigh: value.idHigh == 0 ? nil : value.idHigh,
                                     modifiedSeconds: value.modifiedTicks / 10_000_000 - 11_644_473_600,
                                     modifiedNanoseconds: value.modifiedTicks % 10_000_000 * 100)
            handle = opened
        } catch { throw LibraryFileReadError.unavailable }
        #else
        // Erst den offenen Deskriptor pruefen. O_NONBLOCK verhindert, dass ein
        // ausgetauschtes Modul als FIFO den gesamten Index dauerhaft anhaelt.
        let descriptor = url.withUnsafeFileSystemRepresentation { name -> Int32 in
            guard let name else { return -1 }
            return open(name, O_RDONLY | O_NONBLOCK)
        }
        guard descriptor >= 0 else { throw LibraryFileReadError.unavailable }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            #if canImport(Darwin)
            _ = Darwin.close(descriptor)
            #else
            _ = Glibc.close(descriptor)
            #endif
            throw LibraryFileReadError.unavailable
        }
        #if canImport(Darwin)
        let modified = info.st_mtimespec
        #else
        let modified = info.st_mtim
        #endif
        stamp = LibraryFileStamp(size: Int64(info.st_size), device: UInt64(truncatingIfNeeded: info.st_dev),
                                  inode: UInt64(info.st_ino), modifiedSeconds: Int64(modified.tv_sec),
                                  modifiedNanoseconds: Int64(modified.tv_nsec))
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        #endif
    }

    func close() { try? handle.close() }

    func read(limit: Int, isCancelled: () -> Bool = { false }) throws -> Data {
        var data = Data()
        while data.count <= limit {
            guard !isCancelled() else { throw CancellationError() }
            guard let chunk = try handle.read(upToCount: min(limit - data.count, 256 * 1024 - 1) + 1), !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= limit else { throw LibraryFileReadError.oversized }
        return data
    }
}
