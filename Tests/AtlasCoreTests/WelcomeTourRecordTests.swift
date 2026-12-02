import Testing
@testable import AtlasCore

struct WelcomeTourRecordTests {
    @Test(arguments: [
        // saved, isAutomated, opens
        (nil, false, true),         // a first launch, or the first one after an update
        (.pending, false, true),    // quit or left part-way through
        (.seen, false, false),
        (nil, true, false),         // screenshots and timing runs
        (.pending, true, false)
    ] as [(WelcomeTourRecord?, Bool, Bool)])
    func opensOnceForEveryone(saved: WelcomeTourRecord?, isAutomated: Bool, opens: Bool) {
        #expect(WelcomeTourRecord.opensAtLaunch(saved: saved, isAutomated: isAutomated) == opens)
    }
}
