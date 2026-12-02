import Foundation
import Testing
@testable import AtlasCore

struct WelcomeTourRecordTests {
    @Test(arguments: [
        // saved, hasSavedState, isAutomated, opens
        (nil, false, false, true),          // a first launch
        (nil, true, false, false),          // an update from a version without the tour
        (.pending, true, false, true),      // quit part-way through; the first scan has saved state since
        (.seen, true, false, false),
        (.seen, false, false, false),       // state deleted, but the tour was seen
        (nil, false, true, false),          // screenshots and timing runs
        (.pending, false, true, false)
    ] as [(WelcomeTourRecord?, Bool, Bool, Bool)])
    func opensOnlyOnAFirstLaunch(saved: WelcomeTourRecord?, hasSavedState: Bool, isAutomated: Bool, opens: Bool) {
        #expect(WelcomeTourRecord.opensAtLaunch(saved: saved, hasSavedState: hasSavedState, isAutomated: isAutomated) == opens)
    }

    @Test func aLibraryHasSavedStateAfterItsFirstScan() async throws {
        let test = try TestHome()
        try test.makeSkill(at: ".claude/skills/example")
        #expect(!test.library.hasSavedState)
        _ = await test.library.scan()
        #expect(test.library.hasSavedState)
    }

    @Test func anEmptyStateFolderIsNotSavedState() throws {
        let test = try TestHome()
        try FileManager.default.createDirectory(at: test.home.appending(path: "atlas-state"), withIntermediateDirectories: true)
        #expect(!test.library.hasSavedState)
    }
}
