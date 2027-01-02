import UIKit

/// Watches decorated controllers' isMaximized so a window
/// bar appears the moment an app shrinks to a window.
final class MaximizedObserver: NSObject {
    static let shared = MaximizedObserver()

    override func observeValue(
        forKeyPath keyPath: String?, of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?) {
        guard keyPath == "isMaximized",
              let controller = object as? NSObject,
              (change?[.newKey] as? Bool) == false
        else { return }
        DispatchQueue.main.async {
            guard let entry = RunningApps.shared.liveEntries()
                .first(where: {
                    CardSwitcher.controller(of: $0.view)
                        === controller
                }) else { return }
            _ = controller.perform(NSSelectorFromString(
                "updateVerticalConstraints"))
            CardSwitcher.styleBarNow(entry)
            // CardSwitcher.lastZAction =
            //     "bar-now " + entry.name + " "
            //     + CardSwitcher.timeStamp()
        }
    }
}
