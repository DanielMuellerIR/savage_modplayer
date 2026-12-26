import Foundation
#if os(Windows)
import ucrt
import WinSDK
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Reserviert stdout für JSONL. Ausgaben des Cores gehen danach an stderr.
/// Die CRT-Deskriptoren sind auf Windows keine Foundation-Dateihandles.
final class DesktopPipe {
    private let descriptor: Int32

    init?() {
        #if os(Windows)
        guard _setmode(0, _O_BINARY) >= 0, _setmode(1, _O_BINARY) >= 0 else { return nil }
        descriptor = _dup(1)
        guard descriptor >= 0, _dup2(2, 1) >= 0,
              SetStdHandle(STD_OUTPUT_HANDLE, GetStdHandle(STD_ERROR_HANDLE)) else { return nil }
        #else
        descriptor = dup(STDOUT_FILENO)
        guard descriptor >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else { return nil }
        #endif
    }

    deinit {
        #if os(Windows)
        _ = _close(descriptor)
        #else
        _ = close(descriptor)
        #endif
    }

    // Der Aufrufer serialisiert die Meldungen auf dem MainActor. Das Schreiben
    // läuft außerhalb des Audiothreads, auch bei einer langsamen Oberfläche.
    func send(_ line: Data) {
        line.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let length = min(65_536, bytes.count - offset)
                #if os(Windows)
                let count = Int(_write(descriptor, start.advanced(by: offset), UInt32(length)))
                #else
                let count = write(descriptor, start.advanced(by: offset), length)
                #endif
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                offset += count
            }
        }
    }

    // Ein blockierendes Lesen darf weder den MainActor noch einen Thread des
    // kooperativen Swift-Pools belegen. Immer erst den letzten Block abarbeiten.
    private static func readChunk() async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var chunk = [UInt8](repeating: 0, count: 65_536)
                while true {
                    #if os(Windows)
                    let count = Int(_read(0, &chunk, UInt32(chunk.count)))
                    #else
                    let count = read(STDIN_FILENO, &chunk, chunk.count)
                    #endif
                    if count < 0 && errno == EINTR { continue }
                    continuation.resume(returning: count > 0 ? Data(chunk.prefix(count)) : nil)
                    return
                }
            }
        }
    }

    static func receive(_ handle: @Sendable (DesktopRequest) async -> Void) async {
        let decoder = JSONDecoder()
        let limit = 32 * 1024 * 1024
        var line = Data()
        var oversized = false
        while let chunk = await readChunk() {
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
                if !oversized {
                    if end - start <= limit - line.count { line.append(chunk[start..<end]) }
                    else { oversized = true }
                }
                if end == chunk.endIndex { break }
                if !oversized, let request = try? decoder.decode(DesktopRequest.self, from: line) {
                    await handle(request)
                }
                oversized = false
                line.removeAll(keepingCapacity: line.count < 65_536)
                start = end + 1
            }
        }
        // Auch die letzte Eingabe ohne abschließendes LF gilt als vollständige Zeile.
        if !oversized, !line.isEmpty, let request = try? decoder.decode(DesktopRequest.self, from: line) {
            await handle(request)
        }
    }
}
