import Foundation

/// Trefferquote je Quelle und Zeitfenster-Gedächtnis (Android: SourceStats). Alles bleibt auf dem Gerät.
final class SourceStats: @unchecked Sendable {
    struct Guess: Sendable { let source: MatchSource; let playlist: String; let hit: Bool }

    static let minSamples = 5
    static let slotMin = 2
    static let slotGridMin = 15
    static let exploreEvery = 8
    static let weakMax = 0.2
    private static let sep = "\u{1F}"
    private static let rate = "r:", slot = "s:", done = "d:", wrong = "w:"
    private static let keep: TimeInterval = 7 * 24 * 3600

    private let lock = NSLock()
    private let defaults: UserDefaults?
    private let prefix = "sourcestats."
    private var counts: [String: (Int, Int)] = [:]
    private var slots: [String: Int] = [:]
    private var learned = Set<String>()
    private var missed = Set<String>()

    init(defaults: UserDefaults? = nil, now: Date = Date()) {
        self.defaults = defaults
        guard let defaults else { return }
        var stale: [String] = []
        for (full, value) in defaults.dictionaryRepresentation() where full.hasPrefix(prefix) {
            let key = String(full.dropFirst(prefix.count))
            if key.hasPrefix(Self.rate), let s = value as? String {
                let p = s.split(separator: "/")
                if p.count == 2 { counts[String(key.dropFirst(2))] = (Int(p[0]) ?? 0, Int(p[1]) ?? 0) }
            } else if key.hasPrefix(Self.slot), let n = value as? Int {
                slots[String(key.dropFirst(2))] = n
            } else if key.hasPrefix(Self.done) || key.hasPrefix(Self.wrong) {
                let t = (value as? Double) ?? 0
                if t > now.timeIntervalSince1970 - Self.keep {
                    if key.hasPrefix(Self.done) { learned.insert(String(key.dropFirst(2))) } else { missed.insert(String(key.dropFirst(2))) }
                } else { stale.append(full) }
            }
        }
        stale.forEach { defaults.removeObject(forKey: $0) }
    }

    private func put(_ key: String, _ value: Any) { defaults?.set(value, forKey: prefix + key) }

    func learn(eventID: String, league: String, start: Date, provenStation: String?, guesses: [Guess]) {
        lock.lock(); defer { lock.unlock() }
        guard learned.insert(eventID).inserted else { return }
        put(Self.done + eventID, start.timeIntervalSince1970)
        for g in guesses {
            if missed.contains(missKey(eventID, g.source, g.playlist)) { continue }
            let key = rateKey(g.source, league, g.playlist)
            let (h, t) = counts[key] ?? (0, 0)
            let next = (h + (g.hit ? 1 : 0), t + 1)
            counts[key] = next
            put(Self.rate + key, "\(next.0)/\(next.1)")
        }
        guard let provenStation else { return }
        let s = slotKey(league, start) + Self.sep + provenStation
        let n = (slots[s] ?? 0) + 1
        slots[s] = n
        put(Self.slot + s, n)
    }

    /// „Falscher Sender“: die nennende Quelle hat sich geirrt – ein Fehlschlag je Spiel und Quelle.
    func learnMiss(eventID: String, league: String, source: MatchSource, playlist: String, at: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        if learned.contains(eventID) { return }
        let marker = missKey(eventID, source, playlist)
        guard missed.insert(marker).inserted else { return }
        put(Self.wrong + marker, at.timeIntervalSince1970)
        let key = rateKey(source, league, playlist)
        let (h, t) = counts[key] ?? (0, 0)
        counts[key] = (h, t + 1)
        put(Self.rate + key, "\(h)/\(t + 1)")
    }

    func sample(source: MatchSource, league: String, playlist: String) -> (hits: Int, total: Int)? {
        lock.lock(); defer { lock.unlock() }
        return counts[rateKey(source, league, playlist)].map { (hits: $0.0, total: $0.1) }
    }

    func overallSample(_ source: MatchSource) -> (hits: Int, total: Int)? {
        lock.lock(); defer { lock.unlock() }
        let p = "\(source.name)\(Self.sep)"
        let r = counts.filter { $0.key.hasPrefix(p) }.values.reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
        return r.1 > 0 ? (hits: r.0, total: r.1) : nil
    }

    func overallPercent(_ source: MatchSource) -> Int? {
        guard let s = overallSample(source), s.total >= Self.minSamples else { return nil }
        return s.hits * 100 / s.total
    }

    func shouldSkip(source: MatchSource, league: String, playlist: String, eventID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let (h, t) = counts[rateKey(source, league, playlist)], t >= Self.minSamples else { return false }
        let hopeless = h == 0 || Self.wilsonUpper(hits: h, total: t) < Self.weakMax
        return hopeless && !explores(eventID: eventID, source: source, playlist: playlist)
    }

    /// Stabiler Hash (FNV-1a) statt String.hashValue, das pro Start zufällig ist.
    func explores(eventID: String, source: MatchSource, playlist: String) -> Bool {
        var h: UInt64 = 14695981039346656037
        for b in "\(eventID)\(Self.sep)\(source.name)\(Self.sep)\(playlist)".utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h % UInt64(Self.exploreEvery) == 0
    }

    func slotStations(league: String, start: Date) -> [String] {
        lock.lock(); defer { lock.unlock() }
        let p = slotKey(league, start) + Self.sep
        return slots.filter { $0.key.hasPrefix(p) && $0.value >= Self.slotMin }
            .sorted { $0.value > $1.value }.map { String($0.key.dropFirst(p.count)) }
    }

    private func rateKey(_ s: MatchSource, _ league: String, _ pl: String) -> String { "\(s.name)\(Self.sep)\(league)\(Self.sep)\(pl)" }
    private func missKey(_ e: String, _ s: MatchSource, _ pl: String) -> String { "\(e)\(Self.sep)\(s.name)\(Self.sep)\(pl)" }

    private func slotKey(_ league: String, _ start: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.zone(of: league)
        let c = cal.dateComponents([.weekday, .hour, .minute], from: start)
        let minute = (c.minute ?? 0) / Self.slotGridMin * Self.slotGridMin
        return "\(league)\(Self.sep)\(c.weekday ?? 0)\(Self.sep)\(c.hour ?? 0):\(minute)"
    }

    private static let zones: [String: String] = [
        "eng": "Europe/London", "sco": "Europe/London", "esp": "Europe/Madrid", "ita": "Europe/Rome",
        "fra": "Europe/Paris", "ned": "Europe/Amsterdam", "por": "Europe/Lisbon", "tur": "Europe/Istanbul",
        "usa": "America/New_York", "bra": "America/Sao_Paulo", "mex": "America/Mexico_City",
        "ger": "Europe/Berlin", "aut": "Europe/Vienna", "sui": "Europe/Zurich", "bel": "Europe/Brussels",
        "pol": "Europe/Warsaw",
    ]

    static func zone(of league: String) -> TimeZone {
        let tail = league.split(separator: "/").last.map(String.init) ?? league
        let country = (tail.split(separator: ".").first.map(String.init) ?? tail).lowercased()
        return TimeZone(identifier: zones[country] ?? "Europe/Berlin") ?? .current
    }

    static func wilsonUpper(hits: Int, total: Int) -> Double {
        if total <= 0 { return 1 }
        let n = Double(total), p = Double(hits) / n, z2 = 1.96 * 1.96
        let d = 1 + z2 / n
        let center = (p + z2 / (2 * n)) / d
        let margin = 1.96 / d * (p * (1 - p) / n + z2 / (4 * n * n)).squareRoot()
        return min(1, max(0, center + margin))
    }
}

extension MatchSource {
    /// Stabiler Schlüsselname für die Statistik.
    var name: String { String(describing: self) }
}
