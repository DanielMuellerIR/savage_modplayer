import Foundation

/// Sprachwahl für Meldungen außerhalb der SwiftUI- und Qt-Ansichten.
public enum PresentationLanguage: String, Sendable {
    case de, en

    public static let current: Self = {
        let environment = ProcessInfo.processInfo.environment
        #if canImport(Darwin)
        // Gebündelte Apps folgen derselben Sprache wie SwiftUI und AppKit.
        let bundle = Bundle.main
        if ["app", "appex"].contains(bundle.bundleURL.pathExtension),
           let language = bundle.preferredLocalizations.first.flatMap(Self.fromLocale) {
            return language
        }
        #endif
        #if os(Linux)
        // Qt gibt die für die Oberfläche gewählte Sprache an die Engine weiter.
        if let value = environment["SAVAGE_DESKTOP_LANGUAGE"], let language = Self(rawValue: value) {
            return language
        }
        #endif
        for key in ["LC_ALL", "LC_MESSAGES", "LANG"] {
            if let value = environment[key], !value.isEmpty {
                return fromLocale(value) ?? .en
            }
        }
        return Locale.preferredLanguages.lazy.compactMap(Self.fromLocale).first ?? .en
    }()

    private static func fromLocale(_ locale: String) -> Self? {
        let language = locale.lowercased().split(whereSeparator: { "-_.@".contains($0) }).first
        return language.flatMap { Self(rawValue: String($0)) }
    }

    public func text(_ german: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
        self == .de ? german() : english()
    }
}
