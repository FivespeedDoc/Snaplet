import Foundation
import os

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, chinese = "zh-Hans", english = "en"
    var id: String { rawValue }

    func usesEnglish(preferredLanguages: [String]) -> Bool {
        switch self {
        case .chinese: return false
        case .english: return true
        case .system:
            for tag in preferredLanguages {
                let code = tag.prefix(while: { $0 != "-" && $0 != "_" }).lowercased()
                if code == "zh" { return false }
                if code == "en" { return true }
            }
            return true
        }
    }
}

// Non-UI work also produces localized errors. Avoid reading defaults per string.
enum L10n {
    static let didChange = Notification.Name("SnapletLanguageDidChange")
    static let key = "interfaceLanguage"
    static var preference: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey:key) ?? "") ?? .system
    }
    private static let language = OSAllocatedUnfairLock(initialState: preference.usesEnglish(preferredLanguages:Locale.preferredLanguages))
    static var english: Bool { language.withLock { $0 } }
    @MainActor static func apply(_ choice:AppLanguage) {
        let useEnglish = choice.usesEnglish(preferredLanguages:Locale.preferredLanguages)
        language.withLock { $0 = useEnglish }
        NotificationCenter.default.post(name:didChange, object:nil)
    }
    static var locale: Locale { Locale(identifier:english ? "en" : "zh-Hans") }
}

func L(_ chinese:String, _ english:String) -> String {
    L10n.english ? english : chinese
}
