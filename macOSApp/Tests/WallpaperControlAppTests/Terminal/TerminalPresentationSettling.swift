import Testing
@testable import AuraTerminalWallpaperAgent

/// Waits until a Lock Screen presentation has handled everything a test just
/// sent it.
///
/// Notification handlers hop to the main actor in a Task, so a few yields let
/// them enqueue their request. Preparation then runs in the presentation
/// queue, and a native or injected preparer can suspend off the main actor:
/// under a full parallel run it can return after any fixed number of yields.
/// The wait therefore ends only when the queue is idle, or when `holding`
/// reports that the test reached a preparation it deliberately suspends.
@MainActor func terminalSettlePresentation(
    _ presentation: TerminalLockScreenPresentation,
    holding: () -> Bool = { false },
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    await terminalYieldToMainActorTasks()
    let settled = (try? await terminalEventually {
        holding() || presentation.presentationQueueIsIdle
    }) ?? false
    #expect(settled, "The Lock Screen presentation queue did not settle", sourceLocation: sourceLocation)
    // Completion callbacks of the last preparation can schedule one more
    // main-actor hop, such as starting the saver after a confirmed lock.
    await terminalYieldToMainActorTasks()
}

@MainActor func terminalYieldToMainActorTasks() async {
    for _ in 0..<20 { await Task.yield() }
}
