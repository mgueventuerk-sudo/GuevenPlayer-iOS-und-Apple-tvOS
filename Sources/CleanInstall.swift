import Foundation
import Security

/// Saubere Deinstallation: Der Schlüsselbund überlebt das Löschen der App (Apple-Verhalten), Dateien und UserDefaults nicht.
/// Beim ersten Start einer Neuinstallation (keine Installationsmarke UND keine lokalen Daten) werden deshalb alle
/// Schlüsselbund-Einträge der App gelöscht – übrig gebliebene Passwörter/PIN eines früheren Installs tauchen nie wieder auf.
/// Bestehende Nutzer (Update): lokale Daten vorhanden → nur Marke setzen, nichts löschen.
enum CleanInstall {
    static let markerKey = "install.marker.v1"

    /// Liefert true, wenn der Schlüsselbund geleert wurde.
    @discardableResult
    static func run(defaults: UserDefaults = .standard, hasLocalData: () -> Bool, wipe: () -> Void = wipeKeychain) -> Bool {
        guard defaults.object(forKey: markerKey) == nil else { return false }
        defaults.set(true, forKey: markerKey)
        guard !hasLocalData() else { return false }
        wipe()
        return true
    }

    /// Gibt es Bestand dieser App (Zugänge)? Dann ist es ein Update, keine Neuinstallation.
    static func appHasLocalData(folder: URL) -> Bool {
        let fm = FileManager.default
        return ["accounts.json", "settings.json", "channels.json"].contains { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    static func wipeKeychain() {
        for cls in [kSecClassGenericPassword, kSecClassInternetPassword, kSecClassKey, kSecClassCertificate, kSecClassIdentity] {
            SecItemDelete([kSecClass as String: cls] as CFDictionary)
        }
    }
}
