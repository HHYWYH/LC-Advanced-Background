import ObjectiveC
import UIKit

// LCEdgeDock Phase 0 probe.
//
// Goal: verify the three-state model on a real device before any
// product code is written (see docs/DESIGN.md §9.2, S1–S6).
//
// Unlike the final design, the probe draws a handle in EVERY role
// (host = blue "A", classic guest = green "B", multitask guest =
// orange "C") so duplicates are visible instead of hidden. The
// panel shows the raw role signals and which LiveContainer
// internal classes/selectors exist in this process, can hide this
// instance's handle (to check whether another instance's handle is
// underneath), copy the diagnostics, and — in a classic guest —
// test the return-to-LiveContainer path.

@_cdecl("LCEdgeDockStart")
public func lcEdgeDockStart() {
    DispatchQueue.main.async {
        EdgeDockCoordinator.shared.start()
    }
}

// MARK: - Role detection (S1)

enum EdgeDockRole: String {
    case host = "A 本体"
    case classicGuest = "B 普通 guest"
    case multitaskGuest = "C 多任务 guest"
    case unknown = "? 未知"

    var letter: String {
        switch self {
        case .host: return "A"
        case .classicGuest: return "B"
        case .multitaskGuest: return "C"
        case .unknown: return "?"
        }
    }

    var color: UIColor {
        switch self {
        case .host: return .systemBlue
        case .classicGuest: return .systemGreen
        case .multitaskGuest: return .systemOrange
        case .unknown: return .systemRed
        }
    }
}

struct RoleSignals {
    var bundleID: String
    var processName: String
    var pid: Int32
    var homePath: String?
    var lcHomePath: String?
    var lpHomePath: String?
    var role: EdgeDockRole

    static func current() -> RoleSignals {
        let env = ProcessInfo.processInfo.environment
        let bundleID = Bundle.main.bundleIdentifier ?? "(nil)"
        let home = env["HOME"]
        let lcHome = env["LC_HOME_PATH"]
        let lpHome = env["LP_HOME_PATH"]

        let role: EdgeDockRole
        if lpHome != nil {
            // LiveProcess entry point sets LP_HOME_PATH; only
            // multitask guests run there.
            role = .multitaskGuest
        } else if bundleID.lowercased().contains("livecontainer"),
                  let home, let lcHome, home == lcHome {
            role = .host
        } else if let home, let lcHome, home != lcHome {
            role = .classicGuest
        } else if bundleID.lowercased().contains("livecontainer"),
                  lcHome == nil {
            // Host before LC sets LC_HOME_PATH, or a build that
            // does not set it in the host at all.
            role = .host
        } else {
            role = .unknown
        }

        return RoleSignals(
            bundleID: bundleID,
            processName: ProcessInfo.processInfo.processName,
            pid: ProcessInfo.processInfo.processIdentifier,
            homePath: home,
            lcHomePath: lcHome,
            lpHomePath: lpHome,
            role: role)
    }

    var summaryLines: [String] {
        func tail(_ path: String?) -> String {
            guard let path else { return "(无)" }
            return "…" + String(path.suffix(48))
        }
        return [
            "角色: \(role.rawValue)",
            "bundleID: \(bundleID)",
            "进程: \(processName) (pid \(pid))",
            "HOME: \(tail(homePath))",
            "LC_HOME_PATH: \(tail(lcHomePath))",
            "HOME == LC_HOME_PATH: \(homePath != nil && homePath == lcHomePath)",
            "LP_HOME_PATH: \(lpHomePath == nil ? "(无)" : tail(lpHomePath))",
        ]
    }
}

// MARK: - LiveContainer internal API probe (S4/S6)

enum LCProbe {
    private static let classChecks: [(String, [String])] = [
        ("LCSharedUtils", [
            "appGroupPath",
            "launchToGuestAppWithClassicMode:",
            "launchToGuestAppWithURL:",
            "getContainerUsingLCSchemeWithFolderName:",
        ]),
        ("LCUtils", [
            "launchMultitaskGuestApp:completionHandler:",
            "launchMultitaskGuestAppWithPIDCallback:pidCompletionHandler:",
            "liveProcessBundleIdentifier",
            "appGroupUserDefault",
        ]),
        ("MultitaskDockManager", ["shared", "apps"]),
        ("LiveContainerSwiftUI.MultitaskDockManager", ["shared", "apps"]),
        ("DecoratedAppSceneViewController", []),
        ("NSUserDefaults", ["lcAppGroupPath"]),
    ]

    private static let defaultsKeys = [
        "LCLoadTweaksToSelf",
        "LCMultitaskMode",
        "LCLaunchInMultitaskMode",
        "LCLaunchMultitaskMaximized",
        "LCMaxOneAppOnStage",
        "LCHideCollapsedDock",
        "LCDockWidth",
    ]

    static func classMethodExists(_ className: String,
                                  _ selectorName: String) -> Bool {
        guard let cls = NSClassFromString(className) else { return false }
        return class_getClassMethod(cls, NSSelectorFromString(selectorName)) != nil
    }

    static func classExists(_ className: String) -> Bool {
        NSClassFromString(className) != nil
    }

    /// Call a no-argument class method returning an object, via the
    /// ObjC runtime (same approach the source browser uses for
    /// `+[LCSharedUtils appGroupPath]`).
    static func callClassMethodObject(_ className: String,
                                      _ selectorName: String) -> AnyObject? {
        guard let cls = NSClassFromString(className) else { return nil }
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getClassMethod(cls, selector) else { return nil }
        typealias IMP = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let imp = unsafeBitCast(method_getImplementation(method), to: IMP.self)
        return imp(cls, selector)?.takeUnretainedValue()
    }

    /// Defaults shared by every role (host / classic guest /
    /// multitask guest). Standard defaults are per-process-container
    /// in guests, so handle side/position stored there would jump
    /// between states; the app-group defaults are the one store all
    /// three instances see. Falls back to standard when LC's
    /// internal API is unavailable.
    static func sharedDefaults() -> UserDefaults {
        if let group = callClassMethodObject(
            "LCUtils", "appGroupUserDefault") as? UserDefaults {
            return group
        }
        return .standard
    }

    static func appGroupPath() -> String? {
        for (cls, sel) in [("LCSharedUtils", "appGroupPath"),
                           ("NSUserDefaults", "lcAppGroupPath")] {
            guard let object = callClassMethodObject(cls, sel) else { continue }
            if let url = object as? URL { return url.path }
            if let path = object as? String, !path.isEmpty { return path }
        }
        return nil
    }

    static func summaryLines() -> [String] {
        var lines: [String] = ["", "— LC 内部类/方法探测 —"]
        for (className, selectors) in classChecks {
            let exists = classExists(className)
            lines.append("\(exists ? "✓" : "✗") \(className)")
            guard exists else { continue }
            for selector in selectors {
                let ok = classMethodExists(className, selector)
                lines.append("    \(ok ? "✓" : "✗") +\(selector)")
            }
        }

        lines.append("")
        lines.append("— 偏好键 (standard defaults) —")
        for key in defaultsKeys {
            let value = UserDefaults.standard.object(forKey: key)
            lines.append("\(key): \(value.map { "\($0)" } ?? "(无)")")
        }

        if let groupDefaults = callClassMethodObject("LCUtils", "appGroupUserDefault") as? UserDefaults {
            lines.append("")
            lines.append("— 偏好键 (app group defaults) —")
            for key in defaultsKeys {
                let value = groupDefaults.object(forKey: key)
                lines.append("\(key): \(value.map { "\($0)" } ?? "(无)")")
            }
        } else {
            lines.append("")
            lines.append("app group defaults: (LCUtils 不可用)")
        }

        lines.append("")
        lines.append("appGroupPath: \(appGroupPath() ?? "(解析失败)")")
        return lines
    }

    /// Write this instance's probe report into the app group so the
    /// host instance can list which guest instances are alive.
    /// Returns a human-readable result for the panel.
    static func writeProbeReport(signals: RoleSignals) -> String {
        guard let groupPath = appGroupPath() else {
            return "上报: appGroupPath 解析失败"
        }
        let dir = URL(fileURLWithPath: groupPath)
            .appendingPathComponent("LiveContainer/EdgeDock", isDirectory: true)
        let file = dir.appendingPathComponent(
            "probe-\(signals.role.letter)-\(signals.pid).json")
        let payload: [String: Any] = [
            "role": signals.role.rawValue,
            "bundleID": signals.bundleID,
            "pid": signals.pid,
            "updatedAt": Date().timeIntervalSince1970,
        ]
        do {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(
                withJSONObject: payload, options: [.sortedKeys])
            try data.write(to: file, options: [.atomic])
            return "上报: 已写入 \(file.lastPathComponent)"
        } catch {
            return "上报: 写入失败 \(error.localizedDescription)"
        }
    }

    static func probeReportList() -> [String] {
        guard let groupPath = appGroupPath() else { return [] }
        let dir = URL(fileURLWithPath: groupPath)
            .appendingPathComponent("LiveContainer/EdgeDock", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return [] }
        let names = files
            .filter { $0.lastPathComponent.hasPrefix("probe-") }
            .map { $0.lastPathComponent }
            .sorted()
        guard !names.isEmpty else { return [] }
        return ["", "— App Group 里的探针上报 —"] + names
    }

    /// Classic-guest return path: restart the process back into the
    /// LiveContainer UI. Returns a description of what was tried.
    static func returnToLiveContainer() -> String {
        if let cls = NSClassFromString("LCSharedUtils") {
            let selector = NSSelectorFromString("launchToGuestAppWithClassicMode:")
            if let method = class_getClassMethod(cls, selector) {
                typealias IMP = @convention(c) (AnyClass, Selector, Int) -> Void
                let imp = unsafeBitCast(method_getImplementation(method), to: IMP.self)
                imp(cls, selector, 0)
                return "已调用 LCSharedUtils launchToGuestAppWithClassicMode:0"
            }
        }
        if let url = URL(string: "livecontainer://livecontainer-launch?bundle-name=ui") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            return "内部方法不可用，已打开 livecontainer://…bundle-name=ui"
        }
        return "返回路径不可用"
    }
}

// MARK: - Passthrough window

final class EdgeDockWindow: UIWindow {
    weak var handleView: UIView?
    weak var panelView: UIView?
    var panelExpanded = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Collapsed: only the handle intercepts touches; everything
        // else passes through to the app below. Expanded: the panel
        // is modal — intercept everywhere so a tap outside the panel
        // can close it instead of leaking into the app.
        if panelExpanded {
            return super.hitTest(point, with: event)
        }
        if let handleView, handleView.frame.contains(point) {
            return super.hitTest(point, with: event)
        }
        return nil
    }
}

// MARK: - Coordinator

@MainActor
final class EdgeDockCoordinator {
    static let shared = EdgeDockCoordinator()

    private var started = false
    private var window: EdgeDockWindow?
    private var rootViewController: EdgeDockViewController?
    let signals = RoleSignals.current()

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(sceneBecameAvailable),
            name: UIScene.willConnectNotification, object: nil)
        center.addObserver(
            self, selector: #selector(sceneBecameAvailable),
            name: UIScene.didActivateNotification, object: nil)
        attachIfPossible()
    }

    @objc private func sceneBecameAvailable() {
        attachIfPossible()
    }

    private func attachIfPossible() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: {
            $0.activationState == .foregroundActive
        }) ?? scenes.first else { return }

        // Delay mounting so we do not fight the app's launch
        // animation / splash screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.window == nil else { return }
            let window = EdgeDockWindow(windowScene: scene)
            window.windowLevel = UIWindow.Level(rawValue: 1500)
            window.backgroundColor = .clear
            let root = EdgeDockViewController(signals: self.signals)
            root.edgeWindow = window
            window.rootViewController = root
            window.handleView = root.handleView
            window.panelView = root.panelView
            // Deliberately not makeKeyAndVisible: never steal key
            // window / first responder from the host app.
            window.isHidden = false
            self.window = window
            self.rootViewController = root
        }
    }
}

// MARK: - Handle + diagnostics panel

@MainActor
final class EdgeDockViewController: UIViewController,
    UIGestureRecognizerDelegate {
    let signals: RoleSignals
    weak var edgeWindow: EdgeDockWindow?

    let handleView = UIView()
    let panelView = UIVisualEffectView(
        effect: UIBlurEffect(style: .systemMaterial))
    private let handleLabel = UILabel()
    private let titleLabel = UILabel()
    private let diagnosticsView = UITextView()
    private let returnButton = UIButton(type: .system)
    private var expanded = false
    private var dragging = false
    private var returnArmed = false
    private var sideIsRight: Bool
    private var verticalRatio: Double

    private static let sideKey = "LCEdgeDockProbeSideRight"
    private static let ratioKey = "LCEdgeDockProbeVerticalRatio"
    private let handleWidth: CGFloat = 18
    private let handleHeight: CGFloat = 96

    init(signals: RoleSignals) {
        self.signals = signals
        let defaults = LCProbe.sharedDefaults()
        self.sideIsRight = defaults.object(forKey: Self.sideKey) == nil
            ? true : defaults.bool(forKey: Self.sideKey)
        let storedRatio = defaults.double(forKey: Self.ratioKey)
        self.verticalRatio = storedRatio > 0 ? storedRatio : 0.42
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        // Panel (hidden off-edge until expanded).
        panelView.layer.cornerRadius = 16
        panelView.clipsToBounds = true
        view.addSubview(panelView)

        titleLabel.text = "LC 侧边坞探针 · \(signals.role.rawValue)"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        panelView.contentView.addSubview(titleLabel)

        diagnosticsView.isEditable = false
        diagnosticsView.backgroundColor = .clear
        diagnosticsView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        diagnosticsView.translatesAutoresizingMaskIntoConstraints = false
        panelView.contentView.addSubview(diagnosticsView)

        let copyButton = makeButton("复制诊断") { [weak self] in
            UIPasteboard.general.string = self?.diagnosticsView.text
        }
        let hideButton = makeButton("隐藏本实例把手（重启恢复）") { [weak self] in
            self?.edgeWindow?.isHidden = true
        }
        let closeButton = makeButton("收回面板") { [weak self] in
            self?.setExpanded(false, animated: true)
        }
        returnButton.configuration = .tinted()
        returnButton.setTitle(
            signals.role == .classicGuest
                ? "返回 LC 本体（探针）"
                : "返回 LC 本体（仅普通 guest 可测）",
            for: .normal)
        returnButton.isEnabled = signals.role == .classicGuest
        returnButton.addTarget(
            self, action: #selector(returnTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            copyButton, hideButton, returnButton, closeButton,
        ])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        panelView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(
                equalTo: panelView.contentView.topAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(
                equalTo: panelView.contentView.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(
                equalTo: panelView.contentView.trailingAnchor, constant: -14),
            diagnosticsView.topAnchor.constraint(
                equalTo: titleLabel.bottomAnchor, constant: 8),
            diagnosticsView.leadingAnchor.constraint(
                equalTo: panelView.contentView.leadingAnchor, constant: 8),
            diagnosticsView.trailingAnchor.constraint(
                equalTo: panelView.contentView.trailingAnchor, constant: -8),
            diagnosticsView.bottomAnchor.constraint(
                equalTo: stack.topAnchor, constant: -8),
            stack.leadingAnchor.constraint(
                equalTo: panelView.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(
                equalTo: panelView.contentView.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(
                equalTo: panelView.contentView.bottomAnchor, constant: -14),
        ])

        // Handle.
        handleView.backgroundColor = signals.role.color.withAlphaComponent(0.85)
        handleView.layer.cornerRadius = handleWidth / 2
        handleView.clipsToBounds = true
        view.addSubview(handleView)

        handleLabel.text = signals.role.letter
        handleLabel.textColor = .white
        handleLabel.font = .systemFont(ofSize: 11, weight: .bold)
        handleLabel.textAlignment = .center
        handleLabel.frame = CGRect(
            x: 0, y: (handleHeight - 16) / 2, width: handleWidth, height: 16)
        handleView.addSubview(handleLabel)

        let tap = UITapGestureRecognizer(
            target: self, action: #selector(handleTapped))
        handleView.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(handlePanned(_:)))
        pan.delegate = self
        handleView.addGestureRecognizer(pan)
        let longPress = UILongPressGestureRecognizer(
            target: self, action: #selector(handleLongPressed(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.delegate = self
        handleView.addGestureRecognizer(longPress)

        // Tap outside the expanded panel closes it. The window only
        // intercepts touches outside the handle while expanded, so
        // this never steals touches from the app when collapsed.
        let outsideTap = UITapGestureRecognizer(
            target: self, action: #selector(outsideTapped(_:)))
        outsideTap.cancelsTouchesInView = false
        view.addGestureRecognizer(outsideTap)

        refreshDiagnostics()
    }

    private func makeButton(_ title: String,
                            action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.configuration = .tinted()
        button.setTitle(title, for: .normal)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutHandleAndPanel(animated: false)
    }

    private func layoutHandleAndPanel(animated: Bool) {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let insets = view.safeAreaInsets
        let centerY = min(
            max(bounds.height * CGFloat(verticalRatio),
                insets.top + handleHeight / 2 + 8),
            bounds.height - insets.bottom - handleHeight / 2 - 8)
        let handleX = sideIsRight ? bounds.width - handleWidth : 0
        let panelWidth = min(300, bounds.width - 32)
        let panelX: CGFloat
        if expanded {
            panelX = sideIsRight ? bounds.width - panelWidth : 0
        } else {
            panelX = sideIsRight ? bounds.width : -panelWidth
        }

        let apply = {
            self.handleView.frame = CGRect(
                x: handleX, y: centerY - self.handleHeight / 2,
                width: self.handleWidth, height: self.handleHeight)
            self.panelView.frame = CGRect(
                x: panelX, y: insets.top + 8,
                width: panelWidth,
                height: bounds.height - insets.top - insets.bottom - 16)
        }
        if animated {
            UIView.animate(
                withDuration: 0.28, delay: 0,
                usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                options: [.curveEaseOut], animations: apply)
        } else {
            apply()
        }
        edgeWindow?.panelExpanded = expanded
    }

    private func setExpanded(_ value: Bool, animated: Bool) {
        expanded = value
        if value { refreshDiagnostics() }
        layoutHandleAndPanel(animated: animated)
    }

    private func refreshDiagnostics() {
        var lines = signals.summaryLines
        lines.append("窗口: \(Int(view.bounds.width))×\(Int(view.bounds.height))")
        lines += LCProbe.summaryLines()
        lines.append("")
        lines.append(LCProbe.writeProbeReport(signals: signals))
        lines += LCProbe.probeReportList()
        diagnosticsView.text = lines.joined(separator: "\n")
    }

    // MARK: Gestures

    @objc private func handleTapped() {
        setExpanded(!expanded, animated: true)
    }

    @objc private func outsideTapped(_ gesture: UITapGestureRecognizer) {
        guard expanded else { return }
        let location = gesture.location(in: view)
        if !panelView.frame.contains(location),
           !handleView.frame.contains(location) {
            setExpanded(false, animated: true)
        }
    }

    // Long-press arms dragging; the pan recognizer must still be
    // allowed to fire after the long-press has recognized, or the
    // handle can never be dragged to the other edge.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        let pair = [gestureRecognizer, other]
        return pair.contains { $0 is UILongPressGestureRecognizer }
            && pair.contains { $0 is UIPanGestureRecognizer }
    }

    @objc private func handleLongPressed(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began {
            dragging = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    @objc private func handlePanned(_ gesture: UIPanGestureRecognizer) {
        let bounds = view.bounds
        switch gesture.state {
        case .changed:
            if dragging {
                let location = gesture.location(in: view)
                handleView.center = CGPoint(
                    x: min(max(location.x, handleWidth / 2),
                           bounds.width - handleWidth / 2),
                    y: min(max(location.y, handleHeight / 2),
                           bounds.height - handleHeight / 2))
            }
        case .failed:
            // Long-press then lift without moving: pan fails instead
            // of ending; don't leave dragging armed for the next touch.
            dragging = false
        case .ended, .cancelled:
            if dragging {
                dragging = false
                sideIsRight = handleView.center.x >= bounds.width / 2
                verticalRatio = Double(handleView.center.y / max(bounds.height, 1))
                let defaults = LCProbe.sharedDefaults()
                defaults.set(sideIsRight, forKey: Self.sideKey)
                defaults.set(verticalRatio, forKey: Self.ratioKey)
                layoutHandleAndPanel(animated: true)
            } else {
                let translation = gesture.translation(in: view)
                let inward = sideIsRight ? -translation.x : translation.x
                if inward > 24, !expanded {
                    setExpanded(true, animated: true)
                } else if inward < -24, expanded {
                    setExpanded(false, animated: true)
                }
            }
        default:
            break
        }
    }

    @objc private func returnTapped() {
        if !returnArmed {
            returnArmed = true
            returnButton.configuration = .filled()
            returnButton.setTitle("确认退出当前应用并返回？", for: .normal)
            return
        }
        let result = LCProbe.returnToLiveContainer()
        diagnosticsView.text = (diagnosticsView.text ?? "") + "\n\n\(result)"
    }
}
