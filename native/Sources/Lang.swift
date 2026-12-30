import Foundation

enum Lang {
    static var isEnglish: Bool { UserDefaults.standard.string(forKey: "lang") == "en" }
}
/// Picks the Arabic or English text for the language chosen in settings.
func L(_ ar: String, _ en: String) -> String { Lang.isEnglish ? en : ar }
