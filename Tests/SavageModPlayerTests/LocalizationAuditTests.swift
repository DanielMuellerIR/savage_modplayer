#if canImport(Darwin)
import Foundation
import XCTest

final class LocalizationAuditTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadStrings(relativePath: String) throws -> [String: String] {
        let url = Self.repoRoot.appendingPathComponent(relativePath)
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let dictionary = plist as? [String: String] else {
            XCTFail("\(relativePath) is not a valid strings dictionary")
            return [:]
        }
        return dictionary
    }

    func testMacOSLocalizableStringsParityAndMetadataTranslation() throws {
        let de = try loadStrings(relativePath: "macos/Resources/de.lproj/Localizable.strings")
        let en = try loadStrings(relativePath: "macos/Resources/en.lproj/Localizable.strings")
        XCTAssertEqual(Set(de.keys), Set(en.keys), "DE and EN Localizable.strings keys must match")
        XCTAssertEqual(en["Metadaten: %lld/%lld"], "Metadata: %lld/%lld")
        XCTAssertEqual(de["Metadaten: %lld/%lld"], "Metadaten: %lld/%lld")
        XCTAssertEqual(en["Nicht gesetzt"], "Not set")
        XCTAssertEqual(de["Nicht gesetzt"], "Nicht gesetzt")
        let removedIOSKeys = [
            "common.cancel", "import.pending.unpack", "library.filters.format",
            "library.filters.selection", "library.sort.format", "playlists.title",
            "playlists.tracks", "settings.clock.ntsc", "settings.clock.pal",
            "settings.led", "settings.stereo", "settings.volume",
        ]
        for key in removedIOSKeys {
            XCTAssertNil(en[key], "Unused iOS key \(key) should not remain in macOS en.lproj")
            XCTAssertNil(de[key], "Unused iOS key \(key) should not remain in macOS de.lproj")
        }
    }

    func testLinuxCatalogMetadataOnlyTranslation() throws {
        let url = Self.repoRoot.appendingPathComponent("linux/gui/translations/savage_en.ts")
        let xml = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(
            xml.contains("<source>Nur Metadaten</source>\n            <translation>Metadata only</translation>"),
            "Nur Metadaten must translate to Metadata only in savage_en.ts")
        XCTAssertFalse(
            xml.contains("External MIDI or plug-in path"),
            "Wrong translation for Nur Metadaten must stay removed")
    }

    func testMacOSInfoPlistStringsExistInBothLanguages() throws {
        let de = try loadStrings(relativePath: "macos/Resources/de.lproj/InfoPlist.strings")
        let en = try loadStrings(relativePath: "macos/Resources/en.lproj/InfoPlist.strings")
        XCTAssertFalse(de.isEmpty)
        XCTAssertEqual(Set(de.keys), Set(en.keys), "DE and EN InfoPlist.strings keys must match")
        XCTAssertEqual(en["Savage Mod Player Collection"], "Savage Mod Player Collection")
        XCTAssertEqual(de["Savage Mod Player Collection"], "Sammlung für Savage Mod Player")
    }

    func testQuickLookStringsParity() throws {
        let de = try loadStrings(relativePath: "quicklook/Resources/de.lproj/Localizable.strings")
        let en = try loadStrings(relativePath: "quicklook/Resources/en.lproj/Localizable.strings")
        XCTAssertFalse(de.isEmpty)
        XCTAssertEqual(Set(de.keys), Set(en.keys), "DE and EN Quick Look strings keys must match")
        XCTAssertEqual(de["Mehrkanal-MOD"], "Mehrkanal-MOD")
        XCTAssertEqual(en["Mehrkanal-MOD"], "Multichannel MOD")
    }
}
#endif
