import ObjectiveC
import UIKit

// LCEdgeDock v0.2 — auto-collapse the official multitask dock.
//
// Scope (2026-12-23, replacing the original sidebar design): when a
// multitask app opens, LiveContainer's own dock (right side) and
// window bar (top) should start collapsed, leaving only the small
// blue expand button. Official LiveContainer has no setting for
// this: `MultitaskDockManager.isCollapsed` defaults to false and is
// never persisted (upstream issue #1785 asks for exactly this).
//
// No replica UI is needed. This dylib runs only in the
// LiveContainer host process and drives the official state:
//   * preset `isCollapsed = true` on the shared dock manager;
//   * hook `addRunningApp:appUUID:view:` (called once per multitask
//     window creation) to re-collapse before each new app opens,
//     then `notifyDockCollapseChanged` so maximized windows hide
//     their window bar (`hideWindowBar = isCollapsed && isMaximized`
//     in DecoratedAppSceneViewController).
// The user can still expand the dock manually at any time; it only
// re-collapses when another multitask app is opened. Guest
// processes (classic and LiveProcess) return immediately.

@_cdecl("LCEdgeDockStart")
public func lcEdgeDockStart() {
    DispatchQueue.main.async {
        EdgeDockAutoCollapse.shared.start()
    }
}

final class EdgeDockAutoCollapse {
    static let shared = EdgeDockAutoCollapse()

    private var started = false
    private var manager: NSObject?

    private init() {}

    func start() {
        guard !started, Self.isHostProcess() else { return }
        started = true
        guard let manager = Self.dockManager() else { return }
        self.manager = manager
        Self.collapse(manager)
        Self.installHook(on: type(of: manager))
    }

    /// Host process only: classic guests share the host bundle ID
    /// but have HOME redirected into the guest container, and
    /// multitask guests run in LiveProcess with LP_HOME_PATH set.
    private static func isHostProcess() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard env["LP_HOME_PATH"] == nil else { return false }
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        guard bundleID.lowercased().contains("livecontainer") else {
            return false
        }
        if let home = env["HOME"], let lcHome = env["LC_HOME_PATH"] {
            return home == lcHome
        }
        return true
    }

    private static func dockManager() -> NSObject? {
        for className in ["MultitaskDockManager",
                          "LiveContainerSwiftUI.MultitaskDockManager"] {
            guard let cls = NSClassFromString(className) else { continue }
            let selector = NSSelectorFromString("shared")
            guard let method = class_getClassMethod(cls, selector) else {
                continue
            }
            typealias IMP = @convention(c) (AnyClass, Selector)
                -> Unmanaged<AnyObject>?
            let imp = unsafeBitCast(
                method_getImplementation(method), to: IMP.self)
            if let object = imp(cls, selector)?.takeUnretainedValue()
                as? NSObject {
                return object
            }
        }
        return nil
    }

    static func collapse(_ manager: NSObject) {
        manager.setValue(true, forKey: "isCollapsed")
        notify(manager)
        // The window may maximize / lay out after the dock state
        // changes; re-notify once so the window bar catches up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            manager.setValue(true, forKey: "isCollapsed")
            notify(manager)
        }
    }

    private static func notify(_ manager: NSObject) {
        let selector = NSSelectorFromString("notifyDockCollapseChanged")
        guard manager.responds(to: selector) else { return }
        _ = manager.perform(selector)
    }

    private static func installHook(on managerClass: AnyClass) {
        let originalSelector = NSSelectorFromString(
            "addRunningApp:appUUID:view:")
        let hookSelector = NSSelectorFromString(
            "ed_addRunningApp:appUUID:view:")
        guard let originalMethod = class_getInstanceMethod(
                managerClass, originalSelector),
              let hookMethod = class_getInstanceMethod(
                EdgeDockHook.self, hookSelector) else { return }
        class_addMethod(
            managerClass, hookSelector,
            method_getImplementation(hookMethod),
            method_getTypeEncoding(originalMethod))
        guard let addedMethod = class_getInstanceMethod(
            managerClass, hookSelector) else { return }
        method_exchangeImplementations(originalMethod, addedMethod)
    }
}

/// Hook implementations, transplanted onto MultitaskDockManager via
/// method swizzling; `self` inside is the dock manager instance.
final class EdgeDockHook: NSObject {
    @objc func ed_addRunningApp(_ appName: String,
                                appUUID: String,
                                view: UIView?) {
        let manager = self as NSObject
        // Collapse before the original runs so the dock's first
        // frame for this app is already the collapsed button.
        manager.setValue(true, forKey: "isCollapsed")

        // After the exchange, the hook selector holds the original
        // implementation.
        let originalSelector = NSSelectorFromString(
            "ed_addRunningApp:appUUID:view:")
        if let method = class_getInstanceMethod(
            type(of: manager), originalSelector) {
            typealias IMP = @convention(c) (
                AnyObject, Selector, NSString, NSString, UIView?) -> Void
            let imp = unsafeBitCast(
                method_getImplementation(method), to: IMP.self)
            imp(manager, originalSelector,
                appName as NSString, appUUID as NSString, view)
        }

        EdgeDockAutoCollapse.collapse(manager)
    }
}
