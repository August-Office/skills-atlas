import Foundation
import Testing
@testable import AtlasCore

struct ReleaseNotesTests {
    static let sample = """
    # Changelog

    Not a note.

    ## [Unreleased]

    ## [0.3.0] - 2026-12-09

    ### Added

    - **One** thing
      on two lines.
    - Another with `code`.

    ### Fixed

    ## [0.2.0] - 2026-12-02

    ### Changed

    - Older.
    """

    @Test func readsVersionsGroupsAndWrappedBullets() {
        let releases = ReleaseNotes.parse(Self.sample)
        #expect(releases.map(\.version) == ["0.3.0", "0.2.0"])
        #expect(releases.map(\.date) == ["2026-12-09", "2026-12-02"])
        #expect(releases[0].groups == [.init(title: "Added", items: ["**One** thing on two lines.", "Another with `code`."])])
    }

    @Test func showsOnlyVersionsAfterTheSeenOneAndNoneAfterTheRunningOne() {
        let releases = ReleaseNotes.parse(Self.sample)
        #expect(ReleaseNotes.since("0.2.0", through: "0.3.0", in: releases).map(\.version) == ["0.3.0"])
        #expect(ReleaseNotes.since("0.1.0", through: "0.3.0", in: releases).map(\.version) == ["0.3.0", "0.2.0"])
        #expect(ReleaseNotes.since("0.1.0", through: "0.2.0", in: releases).map(\.version) == ["0.2.0"])
        #expect(ReleaseNotes.since("0.3.0", through: "0.3.0", in: releases).isEmpty)
    }

    @Test(arguments: [
        // saved, current, tourSeen, isAutomated, since
        (nil, "0.3.0", true, false, "0.2.0"),        // updated from 0.2.0, which saved nothing
        (nil, "0.3.0", false, false, nil),           // a first launch, or the tour opens instead
        ("0.3.0", "0.3.0", true, false, nil),
        ("0.3.0", "0.4.0", true, false, "0.3.0"),
        ("0.3.0-beta.1", "0.3.0", true, false, "0.3.0-beta.1"),
        ("0.4.0", "0.3.0", true, false, nil),        // went back to an older version
        ("0.3.0", nil, true, false, nil),            // not a packaged app
        ("0.3.0", "0.4.0", true, true, nil)          // screenshots and timing runs
    ] as [(String?, String?, Bool, Bool, String?)])
    func opensOnceAfterAnUpdate(saved: String?, current: String?, tourSeen: Bool, isAutomated: Bool, since: String?) {
        #expect(WhatsNewRecord.showsChangesSince(saved: saved, current: current, tourSeen: tourSeen, isAutomated: isAutomated) == since)
    }

    @Test func savesTheNewestVersionSeen() {
        #expect(WhatsNewRecord.saving(saved: nil, current: "0.3.0") == "0.3.0")
        #expect(WhatsNewRecord.saving(saved: "0.2.0", current: "0.3.0") == "0.3.0")
        #expect(WhatsNewRecord.saving(saved: "0.4.0", current: "0.3.0") == "0.4.0")
        #expect(WhatsNewRecord.saving(saved: "0.2.0", current: nil) == "0.2.0")
    }

    /// The real changelog parses, and no highlight is left behind under a version that never shipped.
    @Test func theChangelogAndTheHighlightsAgree() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let releases = ReleaseNotes.parse(try String(contentsOf: root.appending(path: "CHANGELOG.md"), encoding: .utf8))
        let newest = try #require(releases.compactMap(\.version).compactMap(SemanticVersion.init).first)
        for version in ReleaseHighlights.all.keys where !releases.contains(where: { $0.version == version }) {
            #expect(try #require(SemanticVersion(version)).compare(newest) == .orderedDescending, "\(version) isn't in CHANGELOG.md")
        }
        for release in releases { #expect(release.groups.allSatisfy { ["Added", "Changed", "Deprecated", "Removed", "Fixed", "Security"].contains($0.title) }, "\(release.id)") }
    }
}
