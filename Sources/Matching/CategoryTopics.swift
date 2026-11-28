import Foundation

// Port von data/combined/CategoryTopics.kt und data/importer/ChannelGrouping.kt.

/// Gruppierungsdaten eines Senders, schon beim Import berechnet: Varianten wie "ZDF UHD", "ZDF FHD", "ZDF HD"
/// bekommen denselben `key`, `rank` sortiert sie nach Qualität (kleiner = besser).
struct ChannelGrouping: Hashable, Sendable {
    let key: String
    let rank: Int

    /// `categoryCountry` hilft, wenn der Sendername selbst kein Land nennt.
    static func of(_ name: String, categoryCountry: String?) -> ChannelGrouping {
        let info = MediaTitle.parse(name)
        let country = CountryDetector.detect(name) ?? categoryCountry
        return ChannelGrouping(key: MediaTitle.groupKey(info.title, country: country), rank: MediaTitle.qualityRank(info.badges))
    }
}

/// Ordnet Gruppen verschiedener Anbieter einheitlich ein: Land + Thema. „DE | Sport“, „GERMANY SPORTS HD“ und
/// „Deutschland ▸ Sport“ werden zu „Deutschland · Sport“. Das Thema kommt über Stichwörter in mehreren Sprachen.
/// Gruppen ohne erkennbares Thema werden nur mit gleich benannten Gruppen anderer Zugänge zusammengelegt.
enum CategoryTopics {
    /// Reihenfolge = Prüfreihenfolge (wie in der Android-App).
    enum Topic: String, CaseIterable, Sendable {
        case general = "GENERAL", entertainment = "ENTERTAINMENT", sport = "SPORT", news = "NEWS", kids = "KIDS"
        case docu = "DOCU", music = "MUSIC", religion = "RELIGION", regional = "REGIONAL", adult = "ADULT"
        case action = "ACTION", comedy = "COMEDY", drama = "DRAMA", horror = "HORROR", thriller = "THRILLER"
        case crime = "CRIME", animation = "ANIMATION", scifi = "SCIFI", romance = "ROMANCE", family = "FAMILY"
        case war = "WAR", history = "HISTORY", western = "WESTERN", adventure = "ADVENTURE", netflix = "NETFLIX"
        case amazon = "AMAZON", disney = "DISNEY", apple = "APPLE", sky = "SKY", uhd = "UHD"
        // Zuletzt geprüft: Nur wenn keine andere Rubrik passt, ist „Neue Filme“ eine Neuheiten-Gruppe.
        case new = "NEW"

        var label: String {
            switch self {
            case .general: "Vollprogramm"
            case .entertainment: "Unterhaltung"
            case .sport: "Sport"
            case .news: "Nachrichten"
            case .kids: "Kinder"
            case .docu: "Doku"
            case .music: "Musik"
            case .religion: "Religion"
            case .regional: "Regional"
            case .adult: "Erwachsene"
            case .action: "Action"
            case .comedy: "Komödie"
            case .drama: "Drama"
            case .horror: "Horror"
            case .thriller: "Thriller"
            case .crime: "Krimi"
            case .animation: "Animation"
            case .scifi: "Science-Fiction"
            case .romance: "Romantik"
            case .family: "Familie"
            case .war: "Krieg"
            case .history: "Geschichte"
            case .western: "Western"
            case .adventure: "Abenteuer"
            case .netflix: "Netflix"
            case .amazon: "Prime Video"
            case .disney: "Disney+"
            case .apple: "Apple TV+"
            case .sky: "Sky"
            case .uhd: "4K / UHD"
            case .new: "Neuheiten"
            }
        }

        var words: [String] {
            switch self {
            case .general: ["vollprogramm", "general", "genel", "ulusal", "national", "allgemein", "generalist", "hauptsender"]
            case .entertainment: ["unterhaltung", "entertainment", "eglence", "divertissement", "intrattenimento"]
            case .sport: ["sport", "sports", "spor", "deportes", "desporto", "رياضة", "football", "fussball", "futbol"]
            case .news: ["news", "nachrichten", "haber", "noticias", "actualite", "notizie", "أخبار"]
            case .kids: ["kids", "kinder", "cocuk", "enfants", "infantil", "cartoon", "bambini", "أطفال"]
            case .docu: ["doku", "documentary", "documentaries", "dokumentation", "belgesel", "documentaire", "documental", "وثائقي"]
            case .music: ["music", "musik", "muzik", "musique", "musica", "موسيقى"]
            case .religion: ["religion", "religious", "islam", "islamic", "quran", "christian", "dini", "ديني"]
            case .regional: ["regional", "lokal", "local", "regionale"]
            case .adult: ["adult", "adults", "xxx", "erotik", "erotic"]
            case .action: ["action", "aksiyon"]
            case .comedy: ["komodie", "comedy", "komedi", "comedie", "commedia"]
            case .drama: ["drama", "dram"]
            case .horror: ["horror", "korku"]
            case .thriller: ["thriller", "gerilim"]
            case .crime: ["krimi", "crime", "suc", "polizia"]
            case .animation: ["animation", "animiert", "animasyon", "anime", "zeichentrick"]
            case .scifi: ["scifi", "sci fi", "science fiction", "sciencefiction", "bilim kurgu", "fantasy"]
            case .romance: ["romantik", "romance", "romantic"]
            case .family: ["familie", "family", "aile", "famille"]
            case .war: ["krieg", "war", "savas"]
            case .history: ["geschichte", "history", "historie", "tarih"]
            case .western: ["western"]
            case .adventure: ["abenteuer", "adventure", "macera"]
            case .netflix: ["netflix"]
            case .amazon: ["amazon", "prime video", "primevideo"]
            case .disney: ["disney"]
            case .apple: ["apple tv", "appletv"]
            case .sky: ["sky"]
            case .uhd: ["4k", "uhd", "2160p"]
            case .new: ["neu", "neue", "neuheiten", "new", "yeni", "nouveau", "nouveautes", "nuevo", "nuevos"]
            }
        }
    }

    /// Feste Anzeigereihenfolge innerhalb eines Landes: erst Neuheiten und Senderarten, dann Genres, dann
    /// Streamingdienste und 4K; Erwachsene immer am Ende. Gruppen ohne Rubrik stehen nach den Rubriken.
    private static let displayOrder: [Topic] = [
        .new, .general, .entertainment, .news, .sport, .kids, .family, .docu,
        .history, .music, .regional, .religion,
        .action, .adventure, .animation, .crime, .drama, .horror, .comedy, .romance,
        .scifi, .thriller, .war, .western,
        .netflix, .amazon, .disney, .apple, .sky, .uhd,
    ]

    /// Rang für die Anzeige: Rubriken in `displayOrder`, dann Gruppen ohne Rubrik, Erwachsene zuletzt.
    static func displayRank(_ topic: Topic?) -> Int {
        guard let topic else { return displayOrder.count }
        if topic == .adult { return displayOrder.count + 1 }
        return displayOrder.firstIndex(of: topic) ?? -1
    }

    private static let minPrefix = 4
    private static let separators = NSRegularExpression.make("[^\\p{L}\\p{N}+]+")
    /// Alles außer Buchstaben, Ziffern und den in Namen üblichen Zeichen gilt als Verzierung (✪, |, ▸, ★, •, [ ] …).
    private static let decoration = NSRegularExpression.make("[^\\p{L}\\p{N}\\-&+'./ ]")
    private static let maxAbbreviation = 3

    struct Classified: Hashable, Sendable {
        let key: String
        let country: String?
        let topic: Topic?
        let label: String
    }

    /// `type` = LIVE/MOVIE/SERIES – Gruppen werden nur innerhalb derselben Art zusammengelegt.
    static func classify(_ type: String, _ name: String) -> Classified {
        let country = CountryDetector.detect(name)
        var lower = TextFold.plain(name).lowercased()
        for (a, b) in [("ä", "a"), ("ö", "o"), ("ü", "u"), ("ş", "s"), ("ç", "c"), ("ğ", "g"), ("ı", "i")] {
            lower = lower.replacingOccurrences(of: a, with: b)
        }
        let folded = " " + separators.replace(in: lower, with: " ") + " "
        // Ganzes Wort oder Wortanfang („Sports“ → Sport), aber nicht mitten im Wort („Transport“).
        let topic = Topic.allCases.first { t in
            t.words.contains { w in folded.contains(" \(w) ") || (w.count >= minPrefix && folded.contains(" \(w)")) }
        }
        let countryLabel = country.map { CountryDetector.info($0).label }
        if let topic {
            return Classified(
                key: "\(type)|\(country ?? "")|\(topic.rawValue)", country: country, topic: topic,
                label: [countryLabel, topic.label].compactMap { $0 }.joined(separator: " · ")
            )
        }
        // Länderangaben gehören zum Land, nicht zum Namen („DE | Eigene“ = „DE: Eigene“ = „Eigene [DE]“).
        var rest = folded.trimmingCharacters(in: .whitespaces).split(separator: " ", omittingEmptySubsequences: true)
            .map(String.init).filter { CountryDetector.codeFor($0) == nil }.joined()
        if rest.trimmingCharacters(in: .whitespaces).isEmpty { rest = NameNormalizer.normalize(name) }
        return Classified(key: "\(type)|\(country ?? "")|n:\(rest)", country: country, topic: nil, label: labelWithoutTopic(name, country, countryLabel))
    }

    /// Einheitlicher Name für Gruppen ohne Rubrik: „Land · Name“ wie bei den Rubriken. Länderkürzel und Zierzeichen
    /// des Anbieters fallen weg („|DE| ✪ FILME 2025“ → „Deutschland · Filme 2025“), Großbuchstaben-Wörter werden normal
    /// geschrieben, Abkürzungen bis drei Zeichen (TV, UHD, VIP) bleiben.
    static func labelWithoutTopic(_ name: String, _ country: String?, _ countryLabel: String?) -> String {
        let trimSet = CharacterSet(charactersIn: "-/.+&'")
        let words = decoration.replace(in: name, with: " ").split(separator: " ", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: trimSet) }
            .filter { w in !w.trimmingCharacters(in: .whitespaces).isEmpty && !(country != nil && CountryDetector.codeFor(w) == country) }
        let cleaned = words.map(titleCase).joined(separator: " ")
        let joined = [countryLabel, cleaned.isEmpty ? nil : cleaned].compactMap { $0 }.joined(separator: " · ")
        return joined.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : joined
    }

    private static func titleCase(_ word: String) -> String {
        let letters = String(word.unicodeScalars.filter { $0.isLetterChar }.map(Character.init))
        if letters.count <= maxAbbreviation || letters != letters.uppercased() { return word }
        return word.split(separator: "-", omittingEmptySubsequences: false).map { part in
            let l = part.lowercased()
            return l.prefix(1).uppercased() + l.dropFirst()
        }.joined(separator: "-")
    }
}
