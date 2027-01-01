import ObjectiveC
import UIKit
import UIKit.UIGestureRecognizerSubclass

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

@_silgen_name("LCEdgeDockSelfPath")
private func lcEdgeDockSelfPath() -> UnsafePointer<CChar>?

/// Copy this dylib next to UIAddOns into Tweaks/global (and
/// the app-group equivalent for shared apps) so guest
/// processes load it for thumbnail capture. Guests never
/// load UIAddOns; without the mirror, capture code silently
/// never runs and card thumbnails stay stale.
private func mirrorToGlobalTweaks(selfPath: String) {
    guard !selfPath.isEmpty else {
        // CardSwitcher.mirrorStatus = "mirror nopath"
        return
    }
    let source = URL(fileURLWithPath: selfPath)
    var destinations: [URL] = []
    if selfPath.contains("/UIAddOns/") {
        destinations.append(URL(fileURLWithPath:
            selfPath.replacingOccurrences(
                of: "/UIAddOns/", with: "/global/")))
    }
    if let group = ThumbnailStore.appGroupPath() {
        destinations.append(group.appendingPathComponent(
            "LiveContainer/Tweaks/global/"
                + source.lastPathComponent))
    }
    guard let sourceData = try? Data(contentsOf: source)
    else {
        // CardSwitcher.mirrorStatus = "mirror unreadable"
        return
    }
    var results: [String] = []
    for destination in destinations
    where destination.path != selfPath {
        if let existing = try? Data(contentsOf: destination),
           existing == sourceData {
            results.append("same")
            continue
        }
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try sourceData.write(to: destination,
                                 options: .atomic)
            results.append("ok")
        } catch {
            results.append("fail")
        }
    }
    // CardSwitcher.mirrorStatus =
    //     "mirror " + results.joined(separator: ",")
    _ = results
}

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
        let selfPath = lcEdgeDockSelfPath()
            .map { String(cString: $0) } ?? ""
        if isGuest {
            // Multitask guest: snapshot our own window for the
            // host-side card switcher, nothing else. Guests
            // only load Tweaks/global, never UIAddOns, so this
            // runs from the mirrored copy.
            ThumbnailCapture.shared.start()
            SwipeUpGuest.install()
        } else if selfPath.contains("/Tweaks/global/") {
            // Mirrored copy loaded into the host as a global
            // tweak: stay inert. The UIAddOns copy is the host
            // instance, always the freshly installed version,
            // so updates need one LC restart, not two.
            return
        } else {
            mirrorToGlobalTweaks(selfPath: selfPath)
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

    /// Promote the visible full-screen app with the highest
    /// z-order. Re-entering an already-running app does not
    /// always go through addRunningApp, so registration order
    /// alone leaves its card in the old position.
    func frontFullscreenUUID() -> String? {
        func zOrder(_ entry: RunningAppEntry) -> Int {
            guard let view = entry.view, !view.isHidden,
                  view.alpha > 0.01, view.window != nil
            else { return -1 }
            return view.superview?.subviews
                .firstIndex(of: view) ?? -1
        }
        guard let front = liveEntries()
            .filter({ entry in
                entry.view.map {
                    !$0.isHidden && CardSwitcher.isMaximized($0)
                } ?? false
            })
            .max(by: { zOrder($0) < zOrder($1) }),
            zOrder(front) >= 0
        else { return nil }
        return front.uuid
    }

    @discardableResult
    func promoteFrontFullscreen() -> String? {
        guard let uuid = frontFullscreenUUID() else {
            return nil
        }
        promote(uuid: uuid)
        return uuid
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
        guard Self.isCompatible() else { return }
        started = true
        guard let manager = Self.dockManager() else { return }
        self.manager = manager
        Self.collapse(manager)
        Self.installHooks(on: type(of: manager))
        CloseHook.manager = manager
        CloseHook.install()
        BarHook.install()
        SnapHook.install()
        FloatingOrb.shared.start(manager: manager)
        SwipeUpTest.install(manager: manager)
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

    /// The plugin drives upstream internals by name; a missing
    /// key would crash via KVC. Check first and stay inert on
    /// incompatible LiveContainer versions.
    private static func isCompatible() -> Bool {
        let mgr = ["MultitaskDockManager",
                   "LiveContainerSwiftUI.MultitaskDockManager"]
            .lazy.compactMap { NSClassFromString($0) }.first
        guard let mgr,
              mgr.responds(to: NSSelectorFromString("shared"))
        else {
            NSLog("[LCAB] incompatible: no MultitaskDockManager")
            return false
        }
        var missing = ["isCollapsed", "addRunningApp:appUUID:view:",
                       "removeRunningApp:"]
            .filter { !mgr.instancesRespond(
                to: NSSelectorFromString($0)) }
        if let cls = NSClassFromString(
            "DecoratedAppSceneViewController") {
            missing += ["appSceneVC", "navigationBar", "isMaximized",
                        "originalFrame", "dataUUID",
                        "isAppTerminationRequested", "maximizeWindow",
                        "closeWindow", "updateVerticalConstraints",
                        "appSceneVCAppDidExit:"]
                .filter { !cls.instancesRespond(
                    to: NSSelectorFromString($0)) }
        } else {
            missing.append("DecoratedAppSceneViewController")
        }
        if !missing.isEmpty {
            NSLog("[LCAB] incompatible: %@",
                  missing.joined(separator: ", "))
        }
        return missing.isEmpty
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
        if let entry = RunningApps.shared.liveEntries()
            .first(where: { $0.uuid == appUUID }) {
            CardSwitcher.styleBarNow(entry)
        }
        EdgeDockAutoCollapse.collapse(manager)
    }

    @objc func ed_removeRunningApp(_ appUUID: String) {
        let manager = self as NSObject
        RunningApps.shared.unregister(uuid: appUUID)
        // Every close path (card, official button, crash) ends
        // here; clear per-app state so a reopened container
        // (same UUID) starts clean.
        CardSwitcher.forget(appUUID)
        FloatingOrb.shared.forget(appUUID)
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


/// Upstream updateVerticalConstraints animates the window
/// bar height over 0.3s; shrinking to a window never calls
/// it, so the bar only appears when our tick calls it --
/// delayed and sliding down. Run it without animation.
enum BarHook {
    private static var installed = false

    static func install() {
        let sel = NSSelectorFromString("updateVerticalConstraints")
        guard !installed,
              let cls = NSClassFromString(
                "DecoratedAppSceneViewController"),
              let m = class_getInstanceMethod(cls, sel) else {
            NSLog("[LCAB] BarHook skipped")
            return
        }
        installed = true
        typealias Fn = @convention(c) (AnyObject, Selector) -> Void
        let original = unsafeBitCast(
            method_getImplementation(m), to: Fn.self)
        let block: @convention(block) (AnyObject) -> Void = { me in
            UIView.performWithoutAnimation {
                original(me, sel)
            }
        }
        method_setImplementation(
            m, imp_implementationWithBlock(block))
    }
}


/// Edge snap: after upstream's drag handling, when the pan
/// ends near a screen edge, settle the window against it.
enum SnapHook {
    private static var installed = false

    static func install() {
        let sel = NSSelectorFromString("moveWindow:")
        guard !installed,
              let cls = NSClassFromString(
                "DecoratedAppSceneViewController"),
              let m = class_getInstanceMethod(cls, sel) else {
            NSLog("[LCAB] SnapHook skipped")
            return
        }
        installed = true
        typealias Fn = @convention(c)
            (AnyObject, Selector, AnyObject) -> Void
        let original = unsafeBitCast(
            method_getImplementation(m), to: Fn.self)
        let block: @convention(block)
            (AnyObject, AnyObject) -> Void = { me, gesture in
            original(me, sel, gesture)
            if let pan = gesture as? UIPanGestureRecognizer,
               pan.state == .ended,
               let controller = me as? NSObject {
                CardSwitcher.snapToEdge(controller)
            }
        }
        method_setImplementation(
            m, imp_implementationWithBlock(block))
    }
}

/// Entry mode: strip is the stable primary entry; swipe-up is
/// an optional experimental shortcut, off by default. In
/// strip-only mode no gesture deferral is declared, so going
/// Home stays a single swipe.
enum EntryMode: Int {
    case strip, gesture
    static var current: EntryMode {
        get {
            EntryMode(rawValue: UserDefaults.standard
                .integer(forKey: "LCAB.entryMode")) ?? .strip
        }
        set {
            UserDefaults.standard.set(
                newValue.rawValue, forKey: "LCAB.entryMode")
        }
    }
}

/// Swipe-up: defer the bottom system
/// gesture while a multitask app is fullscreen, and catch the
/// deferred edge pan to open the card switcher. Diagnostic is
/// surfaced in the strip settings panel footer: query count,
/// last returned edges, root controller class, last edge pan.
enum SwipeUpTest {
    static var diag = "swipe: not installed"
    private static var installed = false
    private static var queries = 0
    private static var lastReturn = "-"
    private static var notifies = 0
    private static var lastActive: Bool?
    private static var lastGuestOn: Bool?
    private static var suppressed = false
    private static var deferBottom = false
    private static var lastToggleAt: CFTimeInterval = 0
    private static var manager: NSObject?
    private static var resignObservers: [NSObjectProtocol] = []
    static let notificationName = "com.jhon.lcab.swipeup"

    private static func refreshDiag() {
        diag = "v0.9.11 mode=\(EntryMode.current.rawValue) "
            + "act=\(lastActive.map { $0 ? "1" : "0" } ?? "-") "
            + "q\(queries) ret=\(lastReturn) ntf=\(notifies)"
    }

    /// Frontmost running app by z-order, not list order.
    static func frontIsFullscreen() -> Bool {
        let front = RunningApps.shared.liveEntries()
            .compactMap { e -> (UIView, Int)? in
                guard let v = e.view, !v.isHidden,
                      v.alpha > 0.01, v.window != nil,
                      let i = v.superview?.subviews
                        .firstIndex(of: v)
                else { return nil }
                return (v, i)
            }
            .max { $0.1 < $1.1 }?.0
        guard let front else { return false }
        return CardSwitcher.isMaximized(front)
    }

    static func noteToggle() {
        lastToggleAt = CACurrentMediaTime()
    }

    /// From a guest: only a full-screen front app may
    /// trigger, so a floating window's bottom edge cannot.
    static func fire() {
        guard frontIsFullscreen() else { return }
        open()
    }

    /// From LC's own window: only with nothing full screen.
    static func fireFromHost() {
        guard !frontIsFullscreen() else { return }
        open()
    }

    static var canSwipeFromHost: Bool {
        EntryMode.current == .gesture
            && !CardSwitcher.shared.isOpen
            && !frontIsFullscreen()
            && !RunningApps.shared.liveEntries().isEmpty
    }

    private static func open() {
        guard EntryMode.current != .strip,
              let manager,
              CACurrentMediaTime() - lastToggleAt > GestureParams.hostValue("cool"),
              UIApplication.shared.applicationState == .active,
              !CardSwitcher.shared.isOpen,
              !RunningApps.shared.liveEntries().isEmpty
        else { return }
        notifies += 1
        noteToggle()
        refreshDiag()
        CardSwitcher.shared.show(manager: manager)
        armResignRollback()
    }

    /// If the system also took this swipe, LC resigns active;
    /// close internal cards instead of leaving both layers.
    private static func armResignRollback() {
        clearResignObservers()
        let names: [NSNotification.Name] = [
            UIApplication.willResignActiveNotification,
            UIScene.willDeactivateNotification,
        ]
        for name in names {
            resignObservers.append(
                NotificationCenter.default.addObserver(
                    forName: name, object: nil, queue: .main
                ) { _ in
                    AutoTune.noteFalse()
                    CardSwitcher.shared.dismiss(animated: false)
                    clearResignObservers()
                })
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + GestureParams.hostValue("rollback")) {
            clearResignObservers()
        }
    }

    private static func clearResignObservers() {
        for o in resignObservers {
            NotificationCenter.default.removeObserver(o)
        }
        resignObservers = []
    }

    /// Toggle deferral off then on to reset the system's
    /// one-shot deferred state after a trigger.
    static func resetDeferral() {
        guard EntryMode.current != .strip else { return }
        suppressed = true
        refresh(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + GestureParams.hostValue("reset")) {
            suppressed = false
            refresh(force: true)
        }
    }

    private static var guestOn: Bool {
        EntryMode.current == .gesture && frontIsFullscreen()
    }

    private static func postMode() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(
                (notificationName + (guestOn
                    ? ".mode.on" : ".mode.off")) as CFString),
            nil, nil, true)
    }

    /// Recompute cached deferral; notify system and guests
    /// only on change (or when forced).
    static func refresh(force: Bool = false) {
        guard installed,
              let scene = UIApplication.shared.connectedScenes.first
                as? UIWindowScene,
              let window = scene.windows.first,
              let root = window.rootViewController
        else { return }
        SwipeUpHost.shared.attach(to: window)
        // Full-screen app, or LC home with running apps.
        let active = EntryMode.current != .strip
            && !CardSwitcher.shared.isOpen
            && !RunningApps.shared.liveEntries().isEmpty
        deferBottom = active
        let guest = guestOn
        if force || active != lastActive || guest != lastGuestOn {
            lastActive = active
            lastGuestOn = guest
            root.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
            postMode()
            refreshDiag()
        }
    }

    static func install(manager: NSObject) {
        guard !installed else { return }
        installed = true
        self.manager = manager
        let selector = NSSelectorFromString(
            "preferredScreenEdgesDeferringSystemGestures")
        var classes: [AnyClass] = [UIViewController.self]
        if let scene = UIApplication.shared.connectedScenes.first
            as? UIWindowScene,
           let root = scene.windows.first?.rootViewController,
           type(of: root) !== UIViewController.self {
            classes.append(type(of: root))
        }
        for cls in classes {
            guard let method = class_getInstanceMethod(cls, selector)
            else { continue }
            // Getter only reads the cached value.
            let replacement: @convention(block)
                (AnyObject) -> UIRectEdge = { _ in
                queries += 1
                let active = !suppressed && deferBottom
                lastReturn = active ? "bottom" : "none"
                return active ? .bottom : []
            }
            if cls === UIViewController.self {
                method_setImplementation(
                    method, imp_implementationWithBlock(replacement))
            } else {
                class_replaceMethod(
                    cls, selector,
                    imp_implementationWithBlock(replacement),
                    method_getTypeEncoding(method))
            }
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async { SwipeUpTest.fire() }
            },
            notificationName as CFString,
            nil, .deliverImmediately)
        // New guests ask for the current mode.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    SwipeUpTest.postMode()
                    GestureParams.publishAll()
                }
            },
            (notificationName + ".hello") as CFString,
            nil, .deliverImmediately)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    Calibration.receive()
                }
            },
            "com.jhon.lcab.calib" as CFString,
            nil, .deliverImmediately)
        GestureParams.publishAll()
        refresh(force: true)
        refreshDiag()
    }
}

/// Host side: swipe up on LC's own screen when no app is
/// full screen. Same zone as the guest; it overlaps LC's tab
/// bar, whose taps still pass because nothing is delayed.
final class SwipeUpHost: NSObject, UIGestureRecognizerDelegate {
    static let shared = SwipeUpHost()
    private weak var touch: UITouch?
    private var fired = false

    func attach(to window: UIWindow) {
        guard window.gestureRecognizers?.contains(where: {
            $0.delegate === self
        }) != true else { return }
        // No hold timeout: LC's touches are not held back, so
        // there is no reason to give up on a slow start.
        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(handle(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        // Never hold back LC's touches before recognition.
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        window.addGestureRecognizer(pan)
    }

    func gestureRecognizer(
        _ g: UIGestureRecognizer, shouldReceive touch: UITouch
    ) -> Bool {
        guard SwipeUpTest.canSwipeFromHost,
              let window = g.view as? UIWindow,
              touch.location(in: window).y >= window.bounds.height
                - CGFloat(GestureParams.hostValue("zone"))
        else { return false }
        self.touch = touch
        return true
    }

    func gestureRecognizer(
        _ g: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    func gestureRecognizerShouldBegin(
        _ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer
        else { return true }
        let t = pan.translation(in: pan.view)
        return t.y < 0 && abs(t.y) > abs(t.x)
            * CGFloat(GestureParams.hostValue("ratio"))
    }

    @objc private func handle(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began {
            fired = false
            // Stop a list or button from also acting on it.
            for g in touch?.gestureRecognizers ?? []
            where g !== pan && g.isEnabled
                && SwipeUpGuestTarget.isGuestRecognizer(g) {
                g.isEnabled = false
                g.isEnabled = true
            }
        }
        let t = pan.translation(in: pan.view)
        let v = pan.velocity(in: pan.view).y
        let hit = (pan.state == .changed
                && t.y < -CGFloat(
                    GestureParams.effectiveHostValue("dist")))
            || (pan.state == .ended
                && (t.y < -CGFloat(
                        GestureParams.hostValue("fallback"))
                    || v < -CGFloat(
                        GestureParams.hostValue("vel"))))
        if hit, !fired {
            fired = true
            SwipeUpTest.fireFromHost()
        }
    }
}

/// Guest side: multitask guest touches go to the guest
/// process, so the swipe is caught here (this copy runs from
/// Tweaks/global) and forwarded to the host. One window-level
/// pan only; no overlay view, so tab-bar taps are untouched.
enum SwipeUpGuest {
    private static var installed = false
    static var modeOn = false

    static func install() {
        guard !installed else { return }
        installed = true
        attach(retries: 20)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    SwipeUpGuest.modeOn = true
                }
            },
            (SwipeUpTest.notificationName + ".mode.on")
                as CFString,
            nil, .deliverImmediately)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    SwipeUpGuest.modeOn = false
                }
            },
            (SwipeUpTest.notificationName + ".mode.off")
                as CFString,
            nil, .deliverImmediately)
        NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification,
            object: nil, queue: .main
        ) { note in
            if let window = note.object as? UIWindow {
                add(to: window)
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { _ in hello() }
        hello()
    }

    private static func hello() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(
                (SwipeUpTest.notificationName + ".hello")
                    as CFString),
            nil, nil, true)
    }

    private static func add(to window: UIWindow) {
        if NSStringFromClass(type(of: window))
            .contains("Keyboard") { return }
        let exists = window.gestureRecognizers?.contains {
            $0.delegate === SwipeUpGuestTarget.shared
        } ?? false
        guard !exists else { return }
        let pan = SwipeUpRecognizer(
            target: SwipeUpGuestTarget.shared,
            action: #selector(SwipeUpGuestTarget.handleZone(_:)))
        pan.delegate = SwipeUpGuestTarget.shared
        pan.onFail = { rec in
            SwipeUpGuestTarget.shared.noteFailure(rec)
        }
        window.addGestureRecognizer(pan)
    }

    private static func attach(retries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
            if windows.isEmpty, retries > 0 {
                attach(retries: retries - 1)
                return
            }
            for window in windows { add(to: window) }
        }
    }
}

final class SwipeUpGuestTarget: NSObject,
    UIGestureRecognizerDelegate {
    static let shared = SwipeUpGuestTarget()
    static var zoneHeight: CGFloat { CGFloat(GestureParams.value("zone")) }
    private var fired = false
    private weak var touch: UITouch?
    private var calibStart: CGFloat = 0
    private var calibPeakVel: CGFloat = 0
    private var calibFireTravel: CGFloat = 0
    private override init() { super.init() }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    func gestureRecognizer(
        _ g: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        guard SwipeUpGuest.modeOn,
              let w = g.view as? UIWindow,
              !NSStringFromClass(type(of: w)).contains("Keyboard")
        else { return false }
        guard touch.location(in: w).y
            >= w.bounds.height - Self.zoneHeight
        else { return false }
        if g.numberOfTouches == 0 {
            self.touch = touch
            calibStart = w.bounds.height
                - touch.location(in: w).y
            calibPeakVel = 0
            calibFireTravel = 0
        }
        return true
    }

    @objc func handleZone(_ rec: SwipeUpRecognizer) {
        calibPeakVel = min(calibPeakVel, rec.peakVelY)
        if rec.state == .began {
            fired = false
            stealTouch(from: rec)
        }
        // .began means the trigger distance was reached;
        // .ended without .began means the release fallback
        // (distance or velocity) judged it a swipe.
        if (rec.state == .began || rec.state == .ended),
           !fired {
            fired = true
            calibFireTravel = -rec.move.y
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(
                    SwipeUpTest.notificationName as CFString),
                nil, nil, true)
        }
        if rec.state == .ended || rec.state == .cancelled {
            sendSample(rec, fired: fired)
        }
    }

    /// Failed recognizers never call the action, so the
    /// calibration sample for a missed swipe comes here.
    /// Plain bottom-bar taps (no upward travel) are not
    /// swipe attempts and are not recorded.
    func noteFailure(_ rec: SwipeUpRecognizer) {
        guard -rec.move.y >= 4 else { return }
        calibPeakVel = min(calibPeakVel, rec.peakVelY)
        sendSample(rec, fired: false)
    }

    private func sendSample(_ rec: SwipeUpRecognizer,
                            fired: Bool) {
        let t = rec.move
        Calibration.send(
            start: calibStart,
            travel: fired ? calibFireTravel : -t.y,
            vel: calibPeakVel,
            ratio: abs(t.x) > 1
                ? abs(t.y) / abs(t.x) : 9,
            fired: fired)
    }

    /// Cancel guest recognizers on this touch so tab bars and
    /// scroll views don't act on the swipe. System gestures
    /// are never touched.
    private func stealTouch(from mine: UIGestureRecognizer) {
        for g in touch?.gestureRecognizers ?? []
        where g !== mine && Self.isGuestRecognizer(g)
            && g.isEnabled {
            g.isEnabled = false
            g.isEnabled = true
        }
    }

    static func isGuestRecognizer(
        _ g: UIGestureRecognizer
    ) -> Bool {
        let name = NSStringFromClass(type(of: g))
        if name.hasPrefix("_UISystemGesture")
            || name.contains("Gate")
            || name.contains("ScreenEdge")
            || name.contains("Remote") {
            return false
        }
        return !(g.view is UIWindow)
    }
}


/// Zone pan that briefly holds touches (like scroll view
/// delaysContentTouches) so tab-bar press animations don't
/// play before the swipe is recognized. Times out to failure,
/// handing the touch back to the guest.
/// Observe-only swipe recognizer: touches are never
/// delayed and no other recognizer waits for a verdict.
/// The guest app sees the touch normally until the swipe
/// reaches the trigger distance; only then does this
/// recognize, which cancels the app's touch
/// (cancelsTouchesInView) and steals its recognizers.
/// A slow start no longer voids the touch.
final class SwipeUpRecognizer: UIGestureRecognizer {
    var onFail: ((SwipeUpRecognizer) -> Void)?
    private(set) var move = CGPoint.zero
    private(set) var peakVelY: CGFloat = 0
    private var start = CGPoint.zero
    private var began: TimeInterval = 0
    private var lastPoint = CGPoint.zero
    private var lastTime: TimeInterval = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        cancelsTouchesInView = true
    }

    override func canBePrevented(
        by g: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(
        _ g: UIGestureRecognizer) -> Bool { false }

    private func v(_ k: String) -> CGFloat {
        CGFloat(GestureParams.value(k))
    }
    private var upward: Bool {
        -move.y > abs(move.x) * v("ratio")
    }

    private func track(_ t: UITouch) {
        let p = t.location(in: view)
        move = CGPoint(x: p.x - start.x, y: p.y - start.y)
        let dt = t.timestamp - lastTime
        if dt > 0.001 {
            peakVelY = min(peakVelY,
                           (p.y - lastPoint.y) / CGFloat(dt))
        }
        lastPoint = p
        lastTime = t.timestamp
    }

    private func fail() {
        state = .failed
        onFail?(self)
    }

    override func touchesBegan(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        guard state == .possible,
              event.touches(for: self)?.count == 1,
              let t = touches.first
        else { fail(); return }
        start = t.location(in: view)
        began = t.timestamp
        lastPoint = start
        lastTime = t.timestamp
        move = .zero
        peakVelY = 0
    }

    override func touchesMoved(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        guard let t = touches.first else { return }
        track(t)
        if state != .possible { state = .changed; return }
        if move.y > v("dfail")
            || t.timestamp - began > 0.4
            || (abs(move.x) > v("hfail")
                && abs(move.x) > abs(move.y)) {
            fail()
        } else if -move.y >= v("dist"), upward {
            state = .began
        }
    }

    override func touchesEnded(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        guard state == .possible, let t = touches.first
        else { state = .ended; return }
        track(t)
        // Instantaneous release velocity from the last two
        // samples, not the whole-swipe average.
        if upward,
           -move.y >= v("fallback") || -peakVelY > v("vel") {
            state = .ended
        } else {
            fail()
        }
    }

    override func touchesCancelled(
        _ touches: Set<UITouch>, with event: UIEvent
    ) {
        if state == .possible { fail() }
        else { state = .cancelled }
    }

    override func reset() {
        super.reset()
        move = .zero
        peakVelY = 0
    }
}
