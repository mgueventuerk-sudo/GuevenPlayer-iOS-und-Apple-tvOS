import Foundation

/// Eine Sendung eines Senders, die im Fenster beginnt.
struct TonightSlot: Sendable, Equatable {
    var channelID: String
    var groupKey: String
    var title: String
    var start: Date
    var end: Date
}

/// „Heute Abend für dich“ (Port von TonightPlan.kt): reine Auswahl ohne Store. Nur Sender, die der Nutzer schaut oder
/// als Favorit markiert hat; je Sender die früheste Sendung; sortiert nach Zeit wie ein Abendprogramm.
enum TonightPlan {
    static let window: TimeInterval = 5 * 3600
    static let eveningStartHour = 18
    static let minDuration: TimeInterval = 10 * 60
    static let maxPicks = 12
    static let favoriteBonus = 15

    /// Ab 18 Uhr, nie in der Vergangenheit.
    static func range(now: Date, calendar: Calendar = .current) -> (from: Date, to: Date) {
        let evening = calendar.date(bySettingHour: eveningStartHour, minute: 0, second: 0, of: now) ?? now
        let from = max(now, evening)
        return (from, from.addingTimeInterval(window))
    }

    /// `habitOrder`: Sender-IDs, häufigster/jüngster zuerst.
    static func pick(from: Date, to: Date, habitOrder: [String], favorites: Set<String>, slots: [TonightSlot]) -> [TonightSlot] {
        var habit: [String: Int] = [:]
        for (index, id) in habitOrder.enumerated() where habit[id] == nil { habit[id] = habitOrder.count - index }
        func score(_ id: String) -> Int { (habit[id] ?? 0) + (favorites.contains(id) ? favoriteBonus : 0) }

        let inWindow = slots.filter {
            !$0.title.trimmingCharacters(in: .whitespaces).isEmpty && $0.start >= from && $0.start < to && $0.end.timeIntervalSince($0.start) >= minDuration
        }
        var groups: [String: [TonightSlot]] = [:]
        for slot in inWindow { groups[slot.groupKey.isEmpty ? slot.channelID : slot.groupKey, default: []].append(slot) }

        var ranked: [(slot: TonightSlot, score: Int)] = []
        for group in groups.values {
            let best = group.map { score($0.channelID) }.max() ?? 0
            guard best > 0 else { continue }
            let first = group.min { a, b in
                if a.start != b.start { return a.start < b.start }
                let sa = score(a.channelID), sb = score(b.channelID)
                if sa != sb { return sa > sb }
                return a.channelID < b.channelID
            }!
            ranked.append((first, best))
        }
        let top = ranked.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.slot.start != b.slot.start { return a.slot.start < b.slot.start }
            return a.slot.channelID < b.slot.channelID
        }.prefix(maxPicks).map(\.slot)
        return top.sorted { $0.start != $1.start ? $0.start < $1.start : $0.channelID < $1.channelID }
    }
}
