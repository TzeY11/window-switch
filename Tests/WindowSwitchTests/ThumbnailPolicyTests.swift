import Testing
@testable import WindowSwitch

@Test func idleSnapshotsNeverRequestMoreCaptures() {
    var policy = ThumbnailPolicy()
    #expect(policy.update(visible: [1, 2, 3], focus: 1) == [1, 2, 3])
    for _ in 0..<1200 {
        #expect(policy.update(visible: [1, 2, 3], focus: 1).isEmpty)
    }
}

@Test func focusAndWindowChangesOnlyRefreshAffectedWindows() {
    var policy = ThumbnailPolicy()
    _ = policy.update(visible: [1, 2, 3], focus: 1)
    #expect(policy.update(visible: [1, 2, 3], focus: 2) == [1])
    #expect(policy.update(visible: [1, 3, 4], focus: 4) == [4])
    #expect(policy.update(visible: [1, 3], focus: nil).isEmpty)
    #expect(policy.update(visible: [1, 2, 3], focus: 2) == [2])
}

@Test func spaceChangeDoesNotRecaptureHiddenWindows() {
    var policy = ThumbnailPolicy()
    _ = policy.update(visible: [1, 2], focus: 1)
    #expect(policy.update(visible: [3, 4], focus: 3) == [3, 4])
    #expect(policy.update(visible: [], focus: nil).isEmpty)
    #expect(policy.update(visible: [1, 2], focus: 1) == [1, 2])
}
