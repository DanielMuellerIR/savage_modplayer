import Foundation

/// Sprachwahl für Meldungen außerhalb der SwiftUI- und Qt-Ansichten.
public enum PresentationLanguage: String, Sendable {
    case de, en

    public static let current: Self = {
        let environment = ProcessInfo.processInfo.environment
        let bundleLocalizations: [String]?
        #if canImport(Darwin)
        // Gebündelte Apps folgen derselben Sprache wie SwiftUI und AppKit.
        let bundle = Bundle.main
        bundleLocalizations = ["app", "appex"].contains(bundle.bundleURL.pathExtension)
            ? bundle.preferredLocalizations
            : nil
        #else
        bundleLocalizations = nil
        #endif
        #if os(Linux) || os(Windows)
        let useDesktopLanguageOverride = true
        #else
        let useDesktopLanguageOverride = false
        #endif
        return resolve(
            environment: environment,
            preferredLanguages: Locale.preferredLanguages,
            bundleLocalizations: bundleLocalizations,
            useDesktopLanguageOverride: useDesktopLanguageOverride)
    }()

    static func resolve(
        environment: [String: String],
        preferredLanguages: [String],
        bundleLocalizations: [String]? = nil,
        useDesktopLanguageOverride: Bool = false
    ) -> Self {
        if let language = bundleLocalizations?.first.flatMap(Self.fromLocale) {
            return language
        }
        if useDesktopLanguageOverride,
           let value = environment["SAVAGE_DESKTOP_LANGUAGE"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let language = Self(rawValue: value) {
            return language
        }
        let effectiveLocale = ["LC_ALL", "LC_MESSAGES", "LANG"].lazy
            .compactMap { environment[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        if let effectiveLocale, isCLocale(effectiveLocale) {
            return .en
        }
        // GNU gettext wertet LANGUAGE nur außerhalb der C-/POSIX-Locale aus.
        if let languageList = environment["LANGUAGE"] {
            for rawEntry in languageList.split(separator: ":") {
                let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
                if entry.isEmpty { continue }
                if isCLocale(entry) { return .en }
                if let language = fromLocale(entry) { return language }
            }
        }
        if let effectiveLocale {
            return fromLocale(effectiveLocale) ?? .en
        }
        return preferredLanguages.lazy.compactMap(Self.fromLocale).first ?? .en
    }

    private static func isCLocale(_ locale: String) -> Bool {
        guard let base = locale.lowercased().split(whereSeparator: { "-_.@".contains($0) }).first else {
            return false
        }
        return base == "c" || base == "posix"
    }

    private static func fromLocale(_ locale: String) -> Self? {
        let language = locale.lowercased().split(whereSeparator: { "-_.@".contains($0) }).first
        return language.flatMap { Self(rawValue: String($0)) }
    }

    public func text(_ german: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        self == .de ? german() : english()
    }
}
