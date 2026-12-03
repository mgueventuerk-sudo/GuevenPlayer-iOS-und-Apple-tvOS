import Foundation

/// Portiert von Android `SportEventFilter`/`SportGroups`/`formatCountdown`/`StationReport`.
/// Rein funktional (feste Zeitpunkte, Zeitzone als Parameter) und damit ohne Gerät testbar.
enum SportGroups {
    static let soccer = "Fußball", fight = "Kampfsport", motor = "Motorsport", us = "US-Sport", tennis = "Tennis", other = "Weitere Sportarten"
    static let order = [soccer, fight, motor, us, tennis, other]

    static func of(sport: String) -> String {
        switch sport.lowercased() {
        case "soccer": return soccer
        case "mma", "boxing": return fight
        case "racing", "motogp": return motor
        case "football", "basketball", "hockey": return us
        case "tennis": return tennis
        default: return other
        }
    }

    /// Nach Sportart in fester Reihenfolge; innerhalb einer Sportart bleibt die Eingabereihenfolge.
    static func split<T>(_ items: [T], sport: (T) -> String) -> [(group: String, items: [T])] {
        let by = Dictionary(grouping: items) { of(sport: sport($0)) }
        return order.compactMap { g in by[g].map { (g, $0) } }
    }
}

enum UpcomingGroup: String, CaseIterable { case today = "Heute", tomorrow = "Morgen", thisWeek = "Diese Woche" }

struct SportGroupEvents<T> { let sport: String; let events: [T] }
struct SportSection<T> { let key: String; let title: String; let live: Bool; let groups: [SportGroupEvents<T>] }

struct SportBoard<T> {
    let live: [T]
    let upcoming: [UpcomingGroup: [T]]
    let sportOf: (T) -> String

    var isEmpty: Bool { live.isEmpty && upcoming.values.allSatisfy(\.isEmpty) }
    var all: [T] { live + UpcomingGroup.allCases.flatMap { upcoming[$0] ?? [] } }
    /// Mehr als eine Sportart → Unterüberschriften.
    var mixed: Bool { Set(all.map { SportGroups.of(sport: sportOf($0)) }).count > 1 }

    func sections() -> [SportSection<T>] {
        let by = mixed
        func groups(_ list: [T]) -> [SportGroupEvents<T>] {
            by ? SportGroups.split(list, sport: sportOf).map { SportGroupEvents(sport: $0.group, events: $0.items) } : [SportGroupEvents(sport: "", events: list)]
        }
        var out: [SportSection<T>] = []
        if !live.isEmpty { out.append(SportSection(key: "live", title: "Jetzt live", live: true, groups: groups(live))) }
        for g in UpcomingGroup.allCases {
            let list = upcoming[g] ?? []
            if !list.isEmpty { out.append(SportSection(key: g.rawValue, title: g.rawValue, live: false, groups: groups(list))) }
        }
        return out
    }

    var firstFocus: T? { sections().first?.groups.first?.events.first }
}

extension SportEvent {
    /// Sportart im Android-Schlüssel (soccer, mma, racing, football, tennis, sonst die Quelle): ESPN liefert als „sport“ den Liga-Slug („ger.1“).
    var kind: String {
        switch canonicalSportGroup(sport: sport, league: league) {
        case "soccer": return "soccer"
        case "fighting": return sport.lowercased() == "boxing" ? "boxing" : "mma"
        case "motorsport": return "racing"
        case "us-sports": return sport.lowercased() == "basketball" ? "basketball" : "football"
        case "tennis": return "tennis"
        default: return sport.lowercased()
        }
    }
}

enum SportEventState { case pre, inProgress, post, unknown }

enum SportEventFilter {
    static let preRoll: TimeInterval = 15 * 60
    static let postRoll: TimeInterval = 15 * 60
    static let horizon: TimeInterval = 7 * 24 * 3600
    /// Ein laut Quelle laufendes Spiel gilt höchstens so lange nach Start als live (hängender Status).
    static let maxLive: TimeInterval = 8 * 3600

    /// ESPN-/Sportmonks-Statustexte → Zustand. „Post“ hat Vorrang vor allem anderen.
    static func state(of status: String) -> SportEventState {
        let s = status.lowercased()
        if ["final", "full time", "full-time", "finished", "ended", "post", "postponed", "canceled", "cancelled", "abandoned", "ft", "aet"].contains(where: { s == $0 || s.contains($0) && $0.count > 3 }) { return .post }
        if s.contains("live") || s.contains("in progress") || s.contains("halftime") || s.contains("half time") || s.contains("1st") || s.contains("2nd") || s == "in" { return .inProgress }
        if s.contains("scheduled") || s.contains("pre") || s.contains("not started") || s == "ns" { return .pre }
        return .unknown
    }

    static func defaultDuration(sport: String) -> TimeInterval {
        switch sport.lowercased() {
        case "soccer": return 120 * 60
        case "mma": return 300 * 60
        case "racing": return 150 * 60
        default: return 180 * 60
        }
    }

    static func estimatedEnd(_ e: SportEvent) -> Date { e.end ?? e.start.addingTimeInterval(defaultDuration(sport: e.kind)) }

    static func isLive(_ e: SportEvent, now: Date) -> Bool {
        switch state(of: e.status) {
        case .post: return false
        case .inProgress: return now.timeIntervalSince(e.start) < maxLive
        default: return now >= e.start.addingTimeInterval(-preRoll) && now <= estimatedEnd(e).addingTimeInterval(postRoll)
        }
    }

    static func isUpcoming(_ e: SportEvent, now: Date) -> Bool {
        state(of: e.status) != .post && e.start > now && e.start <= now.addingTimeInterval(horizon)
    }

    static func categorize<T>(_ items: [T], now: Date, calendar: Calendar = .current, event: @escaping (T) -> SportEvent) -> SportBoard<T> {
        let live = items.filter { isLive(event($0), now: now) }.sorted { event($0).start < event($1).start }
        let liveIDs = Set(live.map { event($0).id })
        let today = calendar.startOfDay(for: now)
        var upcoming: [UpcomingGroup: [T]] = [:]
        for item in items.filter({ !liveIDs.contains(event($0).id) && isUpcoming(event($0), now: now) }).sorted(by: { event($0).start < event($1).start }) {
            let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: event(item).start)).day ?? 0
            upcoming[days == 0 ? .today : days == 1 ? .tomorrow : .thisWeek, default: []].append(item)
        }
        return SportBoard(live: live, upcoming: upcoming, sportOf: { event($0).kind })
    }
}

/// „in 2 Tagen“ · „in 5 Std“ (ab 3 Std) · „in 2 Std 12 Min“ · unter 1 h „in 23:05“ · danach „jetzt“.
func formatCountdown(start: Date, now: Date) -> String {
    let left = Int(start.timeIntervalSince(now))
    if left <= 0 { return "jetzt" }
    let totalMin = left / 60
    let days = totalMin / 1440, hours = (totalMin / 60) % 24, minutes = totalMin % 60
    if days > 0 { return days == 1 ? "in 1 Tag" : "in \(days) Tagen" }
    if hours >= 3 { return "in \(hours) Std" }
    if hours > 0 { return "in \(hours) Std \(minutes) Min" }
    return String(format: "in %d:%02d", left / 60, left % 60)
}

/// Diagnose der Online-Quelle (Bzzoiro): Spiele mit Sender, zugeordnete, fehlende Namen.
struct StationReport: Equatable {
    static let maxNames = 8
    var events: Int
    var matched: Int
    var missing: [String]

    func text() -> String {
        if events == 0 { return "Bzzoiro-Senderliste: noch kein Spiel mit Sender (Bzzoiro trägt Sender oft erst kurz vorher ein)" }
        var out = "Bzzoiro-Senderliste: \(events) \(events == 1 ? "Spiel" : "Spiele") mit Sender, \(matched) zugeordnet"
        if !missing.isEmpty {
            out += "\nNicht gefunden: " + missing.prefix(Self.maxNames).map { "‚\(Self.label($0))‘" }.joined(separator: ", ")
            if missing.count > Self.maxNames { out += " und \(missing.count - Self.maxNames) weitere" }
        }
        return out
    }

    static func distinctNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// „TR| beIN SPORTS 1“ → „beIN SPORTS 1 (TR)“.
    static func label(_ name: String) -> String {
        guard let r = name.range(of: #"^([A-Z]{2})\| (.+)$"#, options: .regularExpression) else { return name }
        let s = String(name[r]); return "\(s.dropFirst(4)) (\(s.prefix(2)))"
    }
}
