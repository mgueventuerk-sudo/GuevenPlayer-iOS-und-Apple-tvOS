import Foundation

/// Einstellungen von „Alle Zugänge“ (Android `CombinedConfig`): Rangfolge und Ausschluss von Zugängen.
enum CombinedConfig {
    /// Rang je Zugang (0 = zuerst): erst die gewählte Rangfolge, dann übrige Zugänge in Reihenfolge ihres Auftretens.
    static func ranks(order: [UUID], present: [UUID]) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        let known = Set(present)
        for id in order where known.contains(id) && out[id] == nil { out[id] = out.count }
        for id in present where out[id] == nil { out[id] = out.count }
        return out
    }

    /// Zugangs-IDs in Rangfolge (für Anzeige und Quellen-Wechsel).
    static func ranked(order: [UUID], all: [UUID]) -> [UUID] {
        ranks(order: order, present: all).sorted { $0.value < $1.value }.map(\.key)
    }

    /// Den zweiten Zugang der Rangfolge nach vorn (Android `moveAccountUp` für Index 1).
    static func movedForward(_ id: UUID, order: [UUID], all: [UUID]) -> [UUID] {
        var list = ranked(order: order, all: all)
        if let i = list.firstIndex(of: id), i > 0 { list.insert(list.remove(at: i), at: i - 1) }
        return list
    }
}
