#if os(Windows)
import Foundation
import XCTest
@testable import SavageModPlayerCore

final class WindowsFileTests: XCTestCase {
    func testNativeAndQtPathsKeepHostAndLiteralCharacters() throws {
        for input in [#"\\server\media\A #100%\日本語.mod"#, "//server/media/A #100%/日本語.mod",
                      #"\\?\UNC\server\media\A #100%\日本語.mod"#] {
            let url = WindowsFileOperations.url(filePath: input)
            XCTAssertEqual(url.host, "server")
            XCTAssertEqual(try WindowsFileOperations.fileSystemPath(url), #"\\server\media\A #100%\日本語.mod"#)
            XCTAssertEqual(try WindowsFileOperations.standardizedURL(url).host, "server")
        }
        let drive = WindowsFileOperations.url(filePath: #"\\?\D:\A\..\B\Ä #.xm"#)
        XCTAssertEqual(try WindowsFileOperations.fileSystemPath(drive), #"D:\B\Ä #.xm"#)
    }

    func testRejectsDeviceNamespacesAndAlternateStreams() {
        for path in [#"\\.\PhysicalDrive0"#, #"\\?\GLOBALROOT\Device\HarddiskVolume1"#,
                     #"C:\file.it:stream"#, #"\\server\pipe\name"#, #"C:\..\track.mod"#] {
            let url = WindowsFileOperations.url(filePath: path)
            XCTAssertThrowsError(try WindowsFileOperations.fileSystemPath(url), path)
        }
    }

    func testExclusiveCreateAndPublishPreserveExistingOutput() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try WindowsFileOperations.createDirectoryExclusive(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("Ä #100%.wav")
        let replacement = directory.appendingPathComponent("new.wav")
        try WindowsFileOperations.createExclusive(Data([1]), at: original)
        try WindowsFileOperations.createExclusive(Data([2]), at: replacement)
        XCTAssertThrowsError(try WindowsFileOperations.createExclusive(Data([3]), at: original))
        XCTAssertThrowsError(try WindowsFileOperations.publish(replacement, to: original))
        XCTAssertEqual(try Data(contentsOf: original), Data([1]))
        let first = try XCTUnwrap(WindowsFileOperations.regularFileStamp(at: original))
        try WindowsFileOperations.removeFile(at: original)
        try WindowsFileOperations.createExclusive(Data([3, 4]), at: original)
        XCTAssertThrowsError(try WindowsFileOperations.publish(replacement, to: original, matching: first))
        XCTAssertEqual(try Data(contentsOf: original), Data([3, 4]))
        let current = try XCTUnwrap(WindowsFileOperations.regularFileStamp(at: original))
        try WindowsFileOperations.publish(replacement, to: original, matching: current)
        XCTAssertEqual(try Data(contentsOf: original), Data([2]))
        XCTAssertFalse(try WindowsFileOperations.entryExists(at: replacement))
    }
}
#endif
