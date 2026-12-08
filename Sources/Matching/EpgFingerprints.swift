import Foundation

/// Port von `EpgFingerprints` (CombinedRows.kt): Programm-Fingerabdruck je Sender (die nächsten drei Sendungen, Start auf
/// 5 Minuten gerundet) für Sender ohne Partner über Namen/EPG-ID; für Sender mit möglichem Partner die Titel der nächsten
/// Sendungen als sortierte Hashwerte. Teilen zwei Kandidaten keinen Titel, laufen dort verschiedene Programme.
enum EpgFingerprints {
    private static let windowSeconds: TimeInterval = 4 * 3600
    private static let roundSeconds: TimeInterval = 5 * 60
    private static let programCount = 3
    private static let titleCount = 8

    static func of(rows: [ChannelSourceRow], programs: [EpgProgram], now: Date) -> EpgPrints {
        guard !programs.isEmpty else { return EpgPrints() }
        let alone = unmatched(rows)
        // Zeilen je (Zugang, EPG-Schlüssel); Programme tragen ihre Zugangs-ID.
        var owners: [String: [ChannelSourceRow]] = [:]
        for r in rows where !r.epgKey.isEmpty { owners[r.playlistId + "\u{1}" + r.epgKey, default: []].append(r) }
        var slots: [String: [EpgProgram]] = [:]
        let from = now.addingTimeInterval(-windowSeconds / 2), to = now.addingTimeInterval(windowSeconds)
        for p in programs {
            guard let account = p.accountID, p.start >= from, p.start <= to else { continue }
            let key = account.uuidString + "\u{1}" + p.channelKey
            if owners[key] != nil { slots[key, default: []].append(p) }
        }
        var out = EpgPrints()
        for (key, list) in slots {
            let sorted = list.sorted { $0.start < $1.start }
            let upcoming = sorted.filter { $0.start >= now.addingTimeInterval(-roundSeconds) }
            let print: String? = upcoming.count >= programCount
                ? upcoming.prefix(programCount).map { "\(Int($0.start.timeIntervalSince1970 / roundSeconds)):\(SearchText.compact($0.title))" }.joined(separator: "|")
                : nil
            let names = Array(Set(sorted.prefix(titleCount).map { SearchText.compact($0.title) }.filter { $0.count >= 2 }.map(jvmHash))).sorted()
            for row in owners[key] ?? [] {
                if alone.contains(row.id) {
                    if let print { out.link[row.id] = print }
                } else if !names.isEmpty {
                    out.titles[row.id] = names
                }
            }
        }
        return out
    }

    /// Sender, deren EPG-ID und Name in keinem anderen Zugang vorkommen.
    static func unmatched(_ rows: [ChannelSourceRow]) -> Set<String> {
        func keys(_ r: ChannelSourceRow) -> [String] {
            MatchKeys.epgKeys(r.epgChannelId) + (MatchKeys.channelName(r.groupKey, rawName: r.name).map { [MatchKeys.withoutCountry($0)] } ?? [])
        }
        var accountsPerKey: [String: Set<String>] = [:]
        for r in rows { for k in keys(r) { accountsPerKey[k, default: []].insert(r.playlistId) } }
        return Set(rows.filter { r in keys(r).allSatisfy { (accountsPerKey[$0]?.count ?? 0) <= 1 } }.map(\.id))
    }

    /// Wie `String.hashCode` der JVM: stabil über Prozesse, 32 Bit.
    static func jvmHash(_ s: String) -> Int32 {
        var h: Int32 = 0
        for u in s.utf16 { h = h &* 31 &+ Int32(u) }
        return h
    }
}
