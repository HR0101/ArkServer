// ArkServerTests/PlaybackShortcutConflictTests.swift

import Testing
@testable import ArkServer

struct PlaybackShortcutConflictTests {
    @Test func canonicalScopedBindingsHaveZeroIntraScopeConflicts() {
        let bindings = PlaybackShortcutConflictAudit.canonicalScopedBindings()
        let conflicts = PlaybackShortcutConflictAudit.findConflicts(in: bindings)
        #expect(conflicts.isEmpty)
    }

    @Test func duplicateKeyWithoutModifierInSameScopeIsReported() {
        let colliding = [
            ScopedShortcutBinding(scope: .multiVideo, key: "m", actionID: "multiToggleMuteAll", displayLabel: "M"),
            ScopedShortcutBinding(scope: .multiVideo, key: "m", actionID: "multiToggleAudioConsole", displayLabel: "M")
        ]
        let conflicts = PlaybackShortcutConflictAudit.findConflicts(in: colliding)
        #expect(conflicts.count == 1)
        #expect(conflicts[0].scope == .multiVideo)
        #expect(conflicts[0].keySignature == "m")
        #expect(conflicts[0].conflictingActionIDs == ["multiToggleMuteAll", "multiToggleAudioConsole"])
    }
}
