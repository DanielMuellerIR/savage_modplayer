import XCTest
@testable import SavageModPlayerCore

final class PresentationLanguageTests: XCTestCase {
    func testBundleLocalizationTakesPrecedenceOverEnvironment() {
        let resolved = PresentationLanguage.resolve(
            environment: ["LC_ALL": "de_DE.UTF-8", "LANGUAGE": "de:en"],
            preferredLanguages: ["de-DE"],
            bundleLocalizations: ["en"],
            useDesktopLanguageOverride: true)
        XCTAssertEqual(resolved, .en)
    }

    func testDesktopLanguageOverrideAppliesOnlyWhenEnabled() {
        let env = ["SAVAGE_DESKTOP_LANGUAGE": "de", "LC_ALL": "en_US.UTF-8"]
        XCTAssertEqual(
            PresentationLanguage.resolve(environment: env, preferredLanguages: ["en"], useDesktopLanguageOverride: true),
            .de)
        XCTAssertEqual(
            PresentationLanguage.resolve(environment: env, preferredLanguages: ["en"], useDesktopLanguageOverride: false),
            .en)
    }

    func testGnuLanguagePriorityListOverridesNonCLocale() {
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: ["LANG": "en_US.UTF-8", "LANGUAGE": "fr:de:en"],
                preferredLanguages: ["en"]),
            .de)
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: ["LANG": "de_DE.UTF-8", "LANGUAGE": ":fr:en_GB:de"],
                preferredLanguages: ["de"]),
            .en)
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: ["LANGUAGE": "de_AT:en"],
                preferredLanguages: ["en"]),
            .de)
    }

    func testGnuLanguageStopsAtCOrPosixAndFallsBackWhenUnsupported() {
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: ["LANG": "de_DE.UTF-8", "LANGUAGE": "fr:C:de"],
                preferredLanguages: ["de"]),
            .en)
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: ["LANG": "de_DE.UTF-8", "LANGUAGE": "fr:POSIX:de"],
                preferredLanguages: ["de"]),
            .en)
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: ["LANG": "de_DE.UTF-8", "LANGUAGE": "fr:es"],
                preferredLanguages: ["en"]),
            .de)
    }

    func testCLocaleIgnoresGnuLanguage() {
        for locale in ["C", "POSIX", "C.UTF-8", "C.utf8"] {
            XCTAssertEqual(
                PresentationLanguage.resolve(
                    environment: ["LC_ALL": locale, "LANGUAGE": "de:en"],
                    preferredLanguages: ["de"]),
                .en,
                "Expected \(locale) to ignore LANGUAGE")
        }
    }

    func testFallbackOrderWhenLanguageUnset() {
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: ["LC_MESSAGES": "de_CH.UTF-8", "LANG": "en_US.UTF-8"],
                preferredLanguages: ["en"]),
            .de)
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: [:],
                preferredLanguages: ["fr-FR", "de-DE"]),
            .de)
        XCTAssertEqual(
            PresentationLanguage.resolve(
                environment: [:],
                preferredLanguages: ["ja-JP"]),
            .en)
    }
}
