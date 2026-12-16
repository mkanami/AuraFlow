import Foundation

/// Observes whether an object is released without the test retaining it.
final class WeakReference<Object: AnyObject> {
    weak var object: Object?
    init(_ object: Object?) { self.object = object }
}
