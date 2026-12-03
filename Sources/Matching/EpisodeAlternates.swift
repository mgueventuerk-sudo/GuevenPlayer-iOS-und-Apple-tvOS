import Foundation

/// Gleiche Folge (Staffel + Nummer) in den Folgenlisten anderer Zugänge. Je Liste höchstens ein Treffer, Reihenfolge der Listen bleibt.
enum EpisodeAlternates {
    static func match(season: Int, episode: Int, in lists: [[Episode]]) -> [Episode] {
        lists.compactMap { list in list.first { $0.season == season && $0.episode == episode } }
    }
}
