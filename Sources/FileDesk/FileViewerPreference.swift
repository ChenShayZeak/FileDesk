import Foundation

enum FileViewerPreference {
    private static let key = "NSFileViewer" as CFString
    private static let previousKey = "previousSystemFileViewer"

    static var current: String? {
        CFPreferencesCopyValue(key, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }

    static var isEnabled: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        return current == id
    }

    static func setEnabled(_ enabled: Bool, for id: String, preferences: UserDefaults) -> Bool {
        let before = current
        guard (before == id) != enabled else { return true }
        let replacement = enabled ? id : preferences.string(forKey: previousKey)
        CFPreferencesSetValue(key, replacement as CFString?, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              current == replacement else { return false }
        if enabled { preferences.set(before, forKey: previousKey) }
        else { preferences.removeObject(forKey: previousKey) }
        return true
    }
}
