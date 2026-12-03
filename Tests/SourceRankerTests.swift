import XCTest
#if os(tvOS)
@testable import GuevenPlayerTV
#else
@testable import GuevenPlayer
#endif

// Port von SourceRankerTest (Android).
final class SourceRankerTests: XCTestCase {
    private let a1 = UUID(), a2 = UUID(), a3 = UUID(), a4 = UUID()
    private let rankOf = ["4K": 0, "FHD": 1, "HD": 2, "SD": 3]

    private func c(_ id: String, _ account: UUID, _ quality: String?, _ lang: String? = nil) -> SourceRanker.Candidate<String> {
        SourceRanker.Candidate(item: id, id: id, account: account, quality: quality, qualityRank: quality.flatMap { rankOf[$0] } ?? 2, language: lang)
    }

    private func langRank(_ preferred: [String]) -> (String?) -> Int {
        { lang in
            guard let lang else { return preferred.count }
            return preferred.firstIndex(of: lang.lowercased()) ?? preferred.count + 1
        }
    }

    func testNextEpisodeStaysOnPreviousAccount() {
        var ctx = SourceRanker.Context(); ctx.preferredAccount = a1
        XCTAssertEqual(SourceRanker.rank([c("en-fhd", a2, "FHD"), c("de-hd", a1, "HD")], ctx), ["de-hd", "en-fhd"])
    }

    func testOnlyLanguagesDropsForeignButNeverAll() {
        let all = [c("en", a2, "4K", "us"), c("de", a1, "HD", "de"), c("unknown", a3, "FHD")]
        let kept = SourceRanker.onlyLanguages(all) { $0 == "us" }
        XCTAssertEqual(kept.map(\.id), ["de", "unknown"])
        let onlyEn = [c("en", a2, "FHD", "us")]
        XCTAssertEqual(SourceRanker.onlyLanguages(onlyEn) { $0 == "us" }.map(\.id), ["en"])
    }

    func testSecondLanguageRanksAfterDefault() {
        var ctx = SourceRanker.Context(); ctx.languageRank = langRank(["de", "tr"])
        XCTAssertEqual(SourceRanker.rank([c("en", a3, "FHD", "uk"), c("tr", a2, "FHD", "tr"), c("de", a1, "HD", "de")], ctx), ["de", "tr", "en"])
    }

    func testHealthBeatsQuality() {
        var ctx = SourceRanker.Context(); ctx.rememberedID = "fhd"; ctx.health = { $0 == "fhd" ? 1 : 0 }
        XCTAssertEqual(SourceRanker.rank([c("fhd", a1, "FHD"), c("hd", a2, "HD"), c("sd", a3, "SD")], ctx), ["hd", "sd", "fhd"])
    }

    func testDeviceThenFreeThenQualityThenFreestThenOrder() {
        var ctx = SourceRanker.Context(); ctx.supports4K = false
        let free: [UUID: Int] = [a2: 1, a3: 2, a4: 1]
        ctx.freeSlots = { free[$0] }
        let out = SourceRanker.rank([c("a-4k", a1, "4K"), c("b-fhd", a2, "FHD"), c("c-fhd", a3, "FHD"), c("d-hd", a4, "HD")], ctx)
        XCTAssertEqual(out, ["c-fhd", "b-fhd", "d-hd", "a-4k"])
    }

    func testFullAccountGoesBackAndLanguageCounts() {
        var ctx = SourceRanker.Context(); ctx.isFull = { $0 == self.a1 }; ctx.languageRank = langRank(["de"])
        XCTAssertEqual(SourceRanker.rank([c("full", a1, "FHD", "de"), c("en", a2, "FHD", "en"), c("de", a3, "HD", "de")], ctx), ["de", "en", "full"])
    }

    func testTieBreakUsesAccountRankAfterFreest() {
        var ctx = SourceRanker.Context(); ctx.accountRank = { $0 == self.a2 ? 0 : 1 }
        XCTAssertEqual(SourceRanker.rank([c("x", a1, "HD"), c("y", a2, "HD")], ctx), ["y", "x"])
    }

    func testRememberedWinsOverQualityButNotOverDevice() {
        var ctx = SourceRanker.Context(); ctx.rememberedID = "hd"; ctx.supports4K = true
        XCTAssertEqual(SourceRanker.rank([c("fhd", a1, "FHD"), c("hd", a2, "HD")], ctx), ["hd", "fhd"])
        ctx.rememberedID = "k4"; ctx.supports4K = false
        XCTAssertEqual(SourceRanker.rank([c("k4", a1, "4K"), c("hd", a2, "HD")], ctx), ["hd", "k4"])
    }

    func testUnreliableAccountGoesBehindEqualQuality() {
        var ctx = SourceRanker.Context(); ctx.unreliable = { $0 == self.a1 }
        XCTAssertEqual(SourceRanker.rank([c("x", a1, "HD"), c("y", a2, "HD")], ctx), ["y", "x"])
    }

    func testStableForCompleteTies() {
        let ctx = SourceRanker.Context()
        XCTAssertEqual(SourceRanker.rank([c("1", a1, "HD"), c("2", a1, "HD"), c("3", a1, "HD")], ctx), ["1", "2", "3"])
    }

    func testNoCandidateIsLost() {
        let ctx = SourceRanker.Context()
        XCTAssertEqual(SourceRanker.rank([c("a", a1, "4K"), c("b", a2, nil)], ctx).count, 2)
        XCTAssertEqual(SourceRanker.rank([SourceRanker.Candidate<String>](), ctx), [])
    }
}
