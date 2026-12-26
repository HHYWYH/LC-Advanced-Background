import ObjectiveC
import UIKit

// LC高级后台 (LCEdgeDock) — auto-collapse the official multitask dock, and
// replace its expanded state with a card-style app switcher.
//
// Scope (2026-12-23): when a multitask app opens, LiveContainer's
// own dock (right side) and window bar (top) start collapsed,
// leaving only the small blue expand button. Official
// LiveContainer has no setting for this: `MultitaskDockManager.
// isCollapsed` defaults to false and is never persisted (upstream
// issue #1785). Tapping the blue button normally expands the dock
// into a column of icons that can switch/minimize but never close
// apps; LCEdgeDock intercepts that tap and shows iOS-style cards
// instead (tap to switch, swipe up / ✕ to close, clear-all).
//
// Everything runs in the LiveContainer host process only, driving
// official state via runtime hooks:
//   * preset `isCollapsed = true` on the shared dock manager;
//   * hook `addRunningApp:appUUID:view:` to re-collapse before each
//     new app opens and to register the window for the switcher;
//   * hook `removeRunningApp:` to unregister closed windows;
//   * hook `appSceneVCAppDidExit:` to skip the CurlUp exit
//     animation for manual closes.
// Multitask guests only capture thumbnails; classic guests
// return immediately.

@_cdecl("LCEdgeDockStart")
public func lcEdgeDockStart() {
    DispatchQueue.main.async {
        let env = ProcessInfo.processInfo.environment
        let home = env["HOME"] ?? ""
        // Guest signals: LiveProcess env, tweak-loader env, or a
        // container HOME (Data/Application/<uuid>). LP_HOME_PATH
        // alone proved unreliable (diagnostics: no guest status).
        // Host HOME is .../Containers/Data/Application/<uuid>
        // too, and LC_GLOBAL_TWEAKS_FOLDER is set in the host as
        // well — build 15 misdetected the host as a guest and
        // the whole plugin went inert. Reliable signal: the
        // main bundle is LiveContainer itself only in the host;
        // in a guest it is the guest app's bundle.
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let isGuest = !bundleID.lowercased()
            .contains("livecontainer")
            || home.contains("/LiveContainer/Data/")
        if isGuest {
            // Multitask guest: snapshot our own window for the
            // host-side card switcher, nothing else.
        ThumbnailCapture.shared.start()
        } else {
            EdgeDockAutoCollapse.shared.start()
        }
    }
}

/// One running multitask window, as registered with the dock.
final class RunningAppEntry {
    let name: String
    let uuid: String
    weak var view: UIView?

    init(name: String, uuid: String, view: UIView?) {
        self.name = name
        self.uuid = uuid
        self.view = view
    }
}

/// Registry of running multitask windows, maintained from the
/// dock's add/remove hooks. Oldest first.
final class RunningApps {
    static let shared = RunningApps()
    private(set) var entries: [RunningAppEntry] = []

    private init() {}

    func register(name: String, uuid: String, view: UIView?) {
        entries.removeAll { $0.uuid == uuid }
        entries.append(RunningAppEntry(name: name, uuid: uuid, view: view))
    }

    /// Move to most-recent position (liveEntries is reversed).
    func promote(uuid: String) {
        guard let index = entries.firstIndex(
            where: { $0.uuid == uuid }) else { return }
        entries.append(entries.remove(at: index))
    }

    func unregister(uuid: String) {
        entries.removeAll { $0.uuid == uuid }
    }

    /// Entries whose window view is still alive, most recent first.
    func liveEntries() -> [RunningAppEntry] {
        entries.removeAll { $0.view == nil }
        return entries.reversed()
    }
}

final class EdgeDockAutoCollapse: NSObject {
    static let shared = EdgeDockAutoCollapse()

    private var started = false
    private var waiting = false
    private var retrying = false
    private var manager: NSObject?

    private override init() { super.init() }

    // Upstream MultitaskDockManager init force-unwraps
    // keyWindow!.rootViewController!.view.subviews.first!, and its
    // keyWindow is (connectedScenes.first as? UIWindowScene)?
    // .windows.first — NOT UIWindowScene.keyWindow. Keep this
    // check identical to upstream; do not "fix" it to keyWindow.
    // Background launches (e.g. locked Refresh All) have no such
    // hierarchy yet, so touching `shared` there traps (brk 1).
    private static var isUIReady: Bool {
        let app = UIApplication.shared
        guard app.applicationState != .background,
              let scene = app.connectedScenes.first as? UIWindowScene
        else { return false }
        return scene.windows.first?.rootViewController?
            .view.subviews.first != nil
    }

    func start() {
        guard !started, Self.isHostProcess() else { return }
        guard Self.isUIReady else {
            waitForUI()
            return
        }
        started = true
        guard let manager = Self.dockManager() else { return }
        self.manager = manager
        Self.collapse(manager)
        Self.installHooks(on: type(of: manager))
        CloseHook.manager = manager
        CloseHook.install()
        Self.mirrorToGroup()
        FloatingOrb.shared.start(manager: manager)
    }

    private func waitForUI() {
        guard !waiting else { return }
        waiting = true
        for name in [UIApplication.didBecomeActiveNotification,
                     UIScene.didActivateNotification] {
            NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in self?.retry(20) }
        }
        retry(20)   // foreground cold start may lag a beat
    }

    private func retry(_ left: Int) {
        guard !retrying, !started else { return }
        retrying = true
        step(left)
    }

    private func step(_ left: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            if !self.started, Self.isUIReady { self.start() }
            if self.started || left == 0 {
                self.retrying = false
            } else {
                self.step(left - 1)
            }
        }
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

    /// Shared apps load tweaks from the App Group Tweaks folder,
    /// private ones from Documents/Tweaks. Mirror ourselves into
    /// the group folder so shared guests load us too. Removing
    /// the plugin must delete this copy as well (see README).
    private static func mirrorToGroup() {
        var info = Dl_info()
        let fm = FileManager.default
        guard let group = ThumbnailStore.appGroupPath(),
              dladdr(#dsohandle, &info) != 0,
              let p = info.dli_fname else { return }
        let src = String(cString: p)
        let dir = group.appendingPathComponent(
            "LiveContainer/Tweaks", isDirectory: true)
        let dst = dir.appendingPathComponent(
            "LCAdvancedBackground.dylib").path
        guard src != dst,
              !fm.contentsEqual(atPath: src, andPath: dst)
        else { return }
        try? fm.createDirectory(at: dir,
                                withIntermediateDirectories: true)
        // Write to a temp file first, then atomically replace,
        // so a kill mid-copy cannot leave a truncated dylib in
        // the shared folder. The .tmp suffix keeps it from
        // being loaded as a tweak.
        let tmp = dst + ".tmp"
        try? fm.removeItem(atPath: tmp)
        do { try fm.copyItem(atPath: src, toPath: tmp) }
        catch { return }
        if rename(tmp, dst) != 0 {
            try? fm.removeItem(atPath: tmp)
        }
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

    static func notify(_ manager: NSObject) {
        let selector = NSSelectorFromString("notifyDockCollapseChanged")
        guard manager.responds(to: selector) else { return }
        _ = manager.perform(selector)
    }

    private static func installHooks(on managerClass: AnyClass) {
        swizzle(managerClass,
                original: "addRunningApp:appUUID:view:",
                hook: "ed_addRunningApp:appUUID:view:")
        swizzle(managerClass,
                original: "removeRunningApp:",
                hook: "ed_removeRunningApp:")
    }

    private static func swizzle(_ managerClass: AnyClass,
                                original: String,
                                hook: String) {
        let originalSelector = NSSelectorFromString(original)
        let hookSelector = NSSelectorFromString(hook)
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
/// After each exchange, the `ed_` selector holds the original
/// implementation.
final class EdgeDockHook: NSObject {
    @objc func ed_addRunningApp(_ appName: String,
                                appUUID: String,
                                view: UIView?) {
        let manager = self as NSObject
        RunningApps.shared.register(name: appName, uuid: appUUID, view: view)
        // Official chrome never appears: hide the dock view before
        // its first display and the window bar of the new window.
        FloatingOrb.dockView(of: manager)?.isHidden = true
        if let view {
            let delegateSelector = NSSelectorFromString("_viewDelegate")
            if view.responds(to: delegateSelector),
               let controller = view.perform(delegateSelector)?
                   .takeUnretainedValue() as? NSObject,
               let navigationBar = controller.value(
                   forKey: "navigationBar") as? UIView {
                navigationBar.isHidden = true
            }
        }
        // Collapse before the original runs so the dock's first
        // frame for this app is already the collapsed button.
        manager.setValue(true, forKey: "isCollapsed")
        callOriginalAdd(manager, appName, appUUID, view)
        EdgeDockAutoCollapse.collapse(manager)
    }

    @objc func ed_removeRunningApp(_ appUUID: String) {
        let manager = self as NSObject
        RunningApps.shared.unregister(uuid: appUUID)
        let selector = NSSelectorFromString("ed_removeRunningApp:")
        guard let method = class_getInstanceMethod(
            type(of: manager), selector) else { return }
        typealias IMP = @convention(c) (AnyObject, Selector, NSString) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: IMP.self)
        imp(manager, selector, appUUID as NSString)
    }

    private func callOriginalAdd(_ manager: NSObject,
                                 _ appName: String,
                                 _ appUUID: String,
                                 _ view: UIView?) {
        let selector = NSSelectorFromString("ed_addRunningApp:appUUID:view:")
        guard let method = class_getInstanceMethod(
            type(of: manager), selector) else { return }
        typealias IMP = @convention(c) (
            AnyObject, Selector, NSString, NSString, UIView?) -> Void
        let imp = unsafeBitCast(method_getImplementation(method), to: IMP.self)
        imp(manager, selector, appName as NSString, appUUID as NSString, view)
    }
}

/// The exit CurlUp lives in appSceneVCAppDidExit: (ObjC), so it
/// can be hooked: run the original without animation, official
/// cleanup unchanged.
enum CloseHook {
    static weak var manager: NSObject?
    private static var installed = false

    static func install() {
        let sel = NSSelectorFromString("appSceneVCAppDidExit:")
        guard !installed,
              let cls = NSClassFromString(
                "DecoratedAppSceneViewController"),
              let m = class_getInstanceMethod(cls, sel) else {
            NSLog("[LCAB] CloseHook skipped")
            return
        }
        installed = true
        typealias Fn = @convention(c) (AnyObject, Selector,
                                       AnyObject?) -> Void
        let original = unsafeBitCast(
            method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject?)
            -> Void = { me, vc in
            // Every manual close sets isAppTerminationRequested
            // upstream; handle those ourselves to skip CurlUp.
            guard let c = me as? UIViewController,
                  c.value(forKey: "isAppTerminationRequested")
                      as? Bool == true,
                  let uuid = (c.value(forKey: "dataUUID")
                      as? String)
                      ?? (c.value(forKey: "dataUUID") as? UUID)?
                          .uuidString
            else { original(me, sel, vc); return }
            c.view.isHidden = true
            _ = manager?.perform(
                NSSelectorFromString("removeRunningApp:"),
                with: uuid)
            c.view.removeFromSuperview()
            ThumbnailStore.delete(uuid: uuid)
            SwitcherCardView.snapshots[uuid] = nil
        }
        method_setImplementation(
            m, imp_implementationWithBlock(block))
    }
}
