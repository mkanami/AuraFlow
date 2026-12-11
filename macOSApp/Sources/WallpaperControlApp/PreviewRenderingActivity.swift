import Combine
import Foundation

/// Window movement must not publish changes through the application model.
/// The video pauses while the window moves or changes size; audio keeps its
/// independent clock.
///
/// Effects hold their last frame only while the window moves. A frozen frame
/// keeps the old size's geometry, so while the window is resized or zoomed
/// the effects keep rendering and follow its new size.
@MainActor
final class PreviewRenderingActivity {
    enum Reason: Hashable { case windowDrag, windowResize }
    private var reasons: Set<Reason> = []
    let changes = PassthroughSubject<Bool, Never>()
    let effectsChanges = PassthroughSubject<Bool, Never>()
    var isSuspended: Bool { !reasons.isEmpty }
    var freezesEffects: Bool { reasons.contains(.windowDrag) }

    func set(_ reason: Reason, active: Bool) {
        let wasSuspended = isSuspended, wasFreezingEffects = freezesEffects
        if active { reasons.insert(reason) } else { reasons.remove(reason) }
        if wasSuspended != isSuspended { changes.send(isSuspended) }
        if wasFreezingEffects != freezesEffects { effectsChanges.send(freezesEffects) }
    }
}
