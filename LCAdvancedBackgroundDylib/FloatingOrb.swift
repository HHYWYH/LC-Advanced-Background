import UIKit

/// UserDefaults keys for the strip appearance settings.
enum StripKey {
    static let width = "LCAB.stripW"
    static let height = "LCAB.stripH"
    static let alpha = "LCAB.stripAlpha"
    static let radius = "LCAB.stripRadius"
    static let tintButtons = "LCAB.tintButtons"
    static let autoHide = "LCAB.autoHide"
}

// MARK: - Edge strip entry (our own control, not the dock's)

/// Transparent liquid-glass rounded strip docked to a screen
/// edge; tap opens the card switcher, drag moves it between
/// edges. The official dock is kept collapsed and hidden so only
/// this entry shows.
final class FloatingOrb: NSObject {
    static let shared = FloatingOrb()

    private var window: UIWindow?
    private var timer: Timer?
    private var isDragging = false
    private weak var manager: NSObject?
    private let defaults = UserDefaults.standard
    private var lastFrame = CGRect.null
    private var glass: UIVisualEffectView?
    private var button: UIButton?
    private var panel: UIWindow?
    private var windowedUUIDs = Set<String>()
    private var lastFrontUUID: String?
    private let sideKey = "LCAdvancedBackground.stripOnRight"
    private let yKey = "LCAdvancedBackground.stripYRatio"

    private override init() { super.init() }
    private func pref(_ key: String, _ def: Double) -> CGFloat {
        CGFloat(defaults.object(forKey: key) as? Double ?? def)
    }
    private var stripW: CGFloat { pref(StripKey.width, 20) }
    private var stripH: CGFloat { pref(StripKey.height, 96) }
    private var hitW: CGFloat { max(34, stripW + 14) }
    // Auto-hide: after 3s idle the strip fades to fully
    // transparent and its touch area grows; one tap restores.
    private var autoHidden = false
    private var lastInteract = Date()
    private var autoHideOn: Bool {
        defaults.object(forKey: StripKey.autoHide)
            as? Bool ?? false
    }
    private func touchInteract() {
        lastInteract = Date()
        if autoHidden {
            autoHidden = false
            lastFrame = .null
        }
    }

    func forget(_ uuid: String) {
        windowedUUIDs.remove(uuid)
        if lastFrontUUID == uuid { lastFrontUUID = nil }
    }

    func start(manager: NSObject) {
        self.manager = manager
        // Auto-hide defaults to off. One-time migration:
        // builds that stored an explicit on during testing
        // are reset to the default once; the user can turn
        // it back on afterwards and it will stick.
        defaults.register(defaults: [StripKey.autoHide: false])
        if defaults.object(
            forKey: "LCAB.autoHideDefaultOffV39") == nil {
            defaults.set(false, forKey: StripKey.autoHide)
            defaults.set(true,
                         forKey: "LCAB.autoHideDefaultOffV39")
        }
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: true) {
            [weak self] _ in self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    private weak var cachedDock: UIView?
    private var rotatingUntil: CFTimeInterval = 0
    private var lastOrientation: UIInterfaceOrientation = .unknown

    func beginRotation(duration: TimeInterval = 0.4) {
        rotatingUntil = CACurrentMediaTime()
            + max(duration, 0.3) + 0.05
        window?.isHidden = true
    }

    private func refresh() {
        guard let manager else { return }
        SwipeUpTest.refresh()
        // Keep the official dock collapsed and out of sight; the
        // strip replaces it as the entry point.
        if (manager.value(forKey: "isCollapsed") as? Bool) == false {
            manager.setValue(true, forKey: "isCollapsed")
            EdgeDockAutoCollapse.notify(manager)
        }
        if cachedDock == nil {
            cachedDock = Self.dockView(of: manager)
        }
        cachedDock?.isHidden = true
        // Re-entering a running app may not re-register it;
        // promote on front-app change so minimizing it
        // afterwards leaves its card most-recent.
        if let frontUUID = RunningApps.shared
            .frontFullscreenUUID() {
            if frontUUID != lastFrontUUID {
                lastFrontUUID = frontUUID
                RunningApps.shared.promote(uuid: frontUUID)
            }
        } else {
            // Minimized/all windowed: the next full-screen
            // app counts as a fresh entry even if it is
            // the same app coming back.
            lastFrontUUID = nil
        }
        let live = RunningApps.shared.liveEntries()
        // A window maximized from its own bar button goes to
        // the very front (unlike card switching, which keeps
        // floating windows above the full-screen app).
        for entry in live {
            guard let view = entry.view, !view.isHidden
            else { continue }
            let maximized = CardSwitcher.isMaximized(view)
            // A card switch to a full-screen app is not a
            // maximize from its own window bar; pinning it
            // here would cover floating windows and force a
            // re-raise (visible guest redraw) right after.
            let justCardSwitched =
                CardSwitcher.lastCardSwitchUUID == entry.uuid
                && (CardSwitcher.lastCardSwitchAt.map {
                    Date().timeIntervalSince($0) < 3
                } ?? false)
            // Only a window that was visibly floating on a
            // previous tick, maximized while the switcher is
            // closed, counts as a bar maximize worth pinning.
            if maximized, windowedUUIDs.contains(entry.uuid),
               !justCardSwitched, !CardSwitcher.shared.isOpen {
                view.superview?.bringSubviewToFront(view)
                CardSwitcher.pinnedFrontUUID = entry.uuid
                // CardSwitcher.lastZAction =
                //     "tickpin " + entry.name + " "
                //     + CardSwitcher.timeStamp()
            }
            if maximized {
                windowedUUIDs.remove(entry.uuid)
                CardSwitcher.clearBarVerified(entry.uuid)
            } else if !CardSwitcher.shared.isOpen,
                      view.alpha > 0.1 {
                windowedUUIDs.insert(entry.uuid)
            }
        }
        live.forEach(CardSwitcher.syncWindowBar)
        live.forEach(CardSwitcher.syncForeground)
        CardSwitcher.prunePaused(
            liveUUIDs: Set(live.map(\.uuid)))

        let entries = RunningApps.shared.liveEntries()
        let previewingEarly = previewHideAt.map {
            Date() < $0
        } ?? false
        // Pure-gesture mode never leaves the strip as a
        // fallback, not even with everything minimized or
        // on the LC home page.
        let gestureHidden = EntryMode.current == .gesture
        guard !entries.isEmpty,
              (!CardSwitcher.shared.isOpen || previewingEarly),
              !gestureHidden,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else {
            window?.isHidden = true
            return
        }
        if window == nil {
            buildWindow(scene: scene)
        }
        // The 0.3s refresh must not fight an in-progress drag:
        // repositioning here would snap the strip back to its
        // saved edge mid-gesture.
        let previewing = previewHideAt.map {
            Date() < $0
        } ?? false
        let shouldHide = previewing
            || (autoHideOn && panel == nil
            && !isDragging
            && Date().timeIntervalSince(lastInteract) > GestureParams.hostValue("hideDelay"))
        if shouldHide != autoHidden {
            autoHidden = shouldHide
            lastFrame = .null
        }
        if lastOrientation != .unknown,
           scene.interfaceOrientation != lastOrientation {
            lastOrientation = scene.interfaceOrientation
            beginRotation(duration: 0.35)
            return
        }
        lastOrientation = scene.interfaceOrientation
        if CACurrentMediaTime() < rotatingUntil {
            window?.isHidden = true
            return
        }
        if !isDragging {
            UIView.performWithoutAnimation {
                positionWindow(in: scene)
            }
        }
        window?.isHidden = false
        // Covers opening a full-screen app from the LC home
        // page, links, etc. (at most ~0.3s covered).
        CardSwitcher.raiseFloatingWindows()
    }

    private func buildWindow(scene: UIWindowScene) {
        let strip = UIWindow(windowScene: scene)
        strip.windowLevel = .alert
        strip.backgroundColor = .clear
        strip.isOpaque = false
        let viewController = StripViewController()
        viewController.view.backgroundColor = .clear
        viewController.view.isOpaque = false

        // Transparent liquid-glass strip; the window is wider
        // than the strip so the tap target stays comfortable.
        let glass = Self.makeGlass(radius: 10)
        glass.frame = CGRect(x: 7, y: 0, width: 20, height: 96)
        viewController.view.addSubview(glass)

        let button = UIButton(type: .custom)
        button.frame = CGRect(x: 0, y: 0, width: 34, height: 96)
        button.addTarget(self, action: #selector(tapped),
                         for: .touchUpInside)
        button.addGestureRecognizer(UIPanGestureRecognizer(
            target: self, action: #selector(panned(_:))))
        button.addGestureRecognizer(UILongPressGestureRecognizer(
            target: self, action: #selector(longPressed(_:))))
        viewController.view.addSubview(button)
        self.glass = glass
        self.button = button

        strip.rootViewController = viewController
        window = strip
    }

    private func positionWindow(in scene: UIWindowScene) {
        guard let window else { return }
        let screen = scene.coordinateSpace.bounds
        let landscape = screen.width > screen.height
        let sideK = sideKey + (landscape ? ".land" : ".port")
        let yK = yKey + (landscape ? ".land" : ".port")
        let onRight = defaults.object(forKey: sideK) as? Bool
            ?? defaults.object(forKey: sideKey) as? Bool ?? true
        let yRatio = defaults.object(forKey: yK) as? Double
            ?? defaults.object(forKey: yKey) as? Double ?? 0.55
        let hideW = CGFloat(GestureParams.hostValue("hideW"))
        let hideH = CGFloat(GestureParams.hostValue("hideH"))
        // Hidden touch area must exceed the normal hit
        // width (34 minimum), otherwise it never grows.
        // Hidden size never below the visible strip.
        let effW = autoHidden
            ? max(stripW,
                  landscape ? hideW * 0.75 : hideW) : hitW
        let effH = autoHidden
            ? max(stripH,
                  landscape ? hideH * 0.7 : hideH) : stripH
        let x = onRight ? screen.width - effW : 0
        let y = min(max(screen.height * CGFloat(yRatio)
                            - effH / 2, 80),
                    screen.height - effH - 84)
        let frame = CGRect(x: x, y: y,
                           width: effW, height: effH)
        guard frame != lastFrame else { return }
        lastFrame = frame
        window.frame = frame
        window.backgroundColor = .clear
        window.rootViewController?.view.backgroundColor = .clear
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        applyStyle()
    }


    private func applyStyle() {
        guard let window else { return }
        glass?.frame = CGRect(
            x: (window.bounds.width - stripW) / 2,
            y: (window.bounds.height - stripH) / 2,
            width: stripW, height: stripH)
        let alpha = pref(StripKey.alpha, 1)
        // UIKit hit-testing ignores views with alpha <= 0.01;
        // 0.011 is effectively invisible but still tappable.
        glass?.alpha = autoHidden ? 0 : min(alpha, 1)
        button?.backgroundColor = autoHidden
            ? UIColor.white.withAlphaComponent(0.011)
            : .clear
        // Above 1 the slider adds tint instead, so the strip
        // can get more opaque than plain glass.
        glass?.contentView.backgroundColor = UIColor.label
            .withAlphaComponent(autoHidden ? 0
                : max(alpha - 1, 0) * 0.5)
        glass?.clipsToBounds = true
        glass?.layer.cornerRadius = pref(StripKey.radius, 10)
        if #available(iOS 26.0, *) {
            glass?.cornerConfiguration = .corners(
                radius: .fixed(pref(StripKey.radius, 10)))
        }
        button?.frame = window.bounds
    }

    private var previewHideAt: Date?
    func showHidePreview() {
        previewHideAt = Date().addingTimeInterval(1.2)
        lastFrame = .null
        refresh()
        window?.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 3)
        button?.layer.cornerRadius = 12
        button?.layer.borderWidth = 1.5
        button?.layer.borderColor =
            UIColor.systemGreen.cgColor
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 1.25) { [weak self] in
            guard let self,
                  let at = self.previewHideAt,
                  Date() >= at else { return }
            self.window?.windowLevel = .alert
            self.button?.layer.borderWidth = 0
            self.button?.layer.cornerRadius = 0
            self.touchInteract()
        }
    }

    var stripWidthForClamp: CGFloat { stripW }
    var stripHeightForClamp: CGFloat { stripH }

    func clampToastIfNeeded(key: String, value: Double) {
        let limit = key == "hideW"
            ? Double(stripW) : Double(stripH)
        guard value < limit else { return }
        showToast(L10n.isChinese
            ? "隐藏区小于侧条，已按侧条大小生效"
            : "Hidden area clamped to strip size")
    }

    private var toastWindow: UIWindow?
    private weak var toastLabel: UILabel?
    private var toastHideWork: DispatchWorkItem?
    func showToast(_ text: String) {
        if let hostView = panel?.rootViewController?.view {
            let label: UILabel
            if let existing = toastLabel,
               existing.superview === hostView {
                label = existing
            } else {
                label = UILabel()
                label.font = .systemFont(
                    ofSize: 13, weight: .medium)
                label.textColor = .white
                label.backgroundColor = UIColor.black
                    .withAlphaComponent(0.82)
                label.textAlignment = .center
                label.layer.cornerRadius = 16
                label.layer.masksToBounds = true
                label.isUserInteractionEnabled = false
                hostView.addSubview(label)
                toastLabel = label
            }
            label.text = text
            label.sizeToFit()
            let w = min(hostView.bounds.width - 32,
                        label.bounds.width + 28)
            label.frame = CGRect(
                x: (hostView.bounds.width - w) / 2,
                y: 56, width: w, height: 32)
            hostView.bringSubviewToFront(label)
            label.alpha = 1
            toastHideWork?.cancel()
            let work = DispatchWorkItem { [weak label] in
                label?.alpha = 0
            }
            toastHideWork = work
            DispatchQueue.main.asyncAfter(
                deadline: .now() + 1.4, execute: work)
            return
        }
        guard let scene = window?.windowScene else {
            return
        }
        toastWindow?.isHidden = true
        let w = UIWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 10)
        w.backgroundColor = .clear
        w.isUserInteractionEnabled = false
        let vc = UIViewController()
        vc.view.backgroundColor = .clear
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 13)
        label.textColor = .white
        label.backgroundColor = UIColor.black
            .withAlphaComponent(0.75)
        label.textAlignment = .center
        label.layer.cornerRadius = 16
        label.layer.masksToBounds = true
        label.sizeToFit()
        label.frame = CGRect(
            x: (scene.coordinateSpace.bounds.width
                - label.frame.width - 28) / 2,
            y: 70,
            width: label.frame.width + 28,
            height: 32)
        vc.view.addSubview(label)
        w.rootViewController = vc
        w.isHidden = false
        toastWindow = w
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 1.6) { [weak self] in
            self?.toastWindow?.isHidden = true
            self?.toastWindow = nil
        }
    }

    func rotationFinished() {
        rotatingUntil = 0
        lastFrame = .null
        refresh()
    }

    private func closePanel() {
        panel?.isHidden = true
        panel = nil
        // Apply parameter changes once, on panel close,
        // not live while sliders move.
        lastFrame = .null
        touchInteract()
    }

    @objc private func longPressed(
        _ gesture: UILongPressGestureRecognizer) {
        touchInteract()
        guard gesture.state == .began, panel == nil,
              let scene = window?.windowScene else { return }
        let panelWindow = UIWindow(windowScene: scene)
        panelWindow.windowLevel = .alert - 1
        let vc = UIViewController()
        let bg = UIButton(
            frame: vc.view.bounds,
            primaryAction: UIAction { [weak self] _ in
                self?.closePanel()
            })
        bg.autoresizingMask = UIView.AutoresizingMask([.flexibleWidth, .flexibleHeight])
        bg.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        vc.view.addSubview(bg)

        // Assigned once the card/group exist below; the
        // auto-hide section calls it when expanding.
        var relayoutPanel: () -> Void = {}
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.distribution = .fill
        let rows: [(String, String, Double, Float, Float)] = [
            (L10n.width, StripKey.width, 20, 8, 48),
            (L10n.height, StripKey.height, 96, 56, 180),
            (L10n.opacity, StripKey.alpha, 1, 0.2, 1.8),
            (L10n.cornerRadius, StripKey.radius, 10, 0, 24),
        ]

        stack.spacing = 2
        for (title, key, def, lo, hi) in rows {
            let label = UILabel()
            label.text = title
            label.font = .systemFont(ofSize: 14)
            label.setContentCompressionResistancePriority(
                .required, for: .vertical)
            let slider = UISlider()
            slider.minimumValue = lo
            slider.maximumValue = hi
            slider.value = Float(pref(key, def))
            slider.addAction(UIAction { [weak self,
                                         weak slider] _ in
                guard let self, let slider else { return }
                self.defaults.set(Double(slider.value), forKey: key)
                self.positionWindow(in: scene)
                self.applyStyle()
            }, for: .valueChanged)
            stack.addArrangedSubview(label)
            stack.addArrangedSubview(slider)
            stack.setCustomSpacing(6, after: slider)
        }

        let presetRow = UIStackView()
        presetRow.axis = .horizontal
        presetRow.spacing = 16
        presetRow.distribution = .fillEqually
        let presets: [(String, Double, Double, Double,
                       CGFloat, CGFloat)] = [
            (L10n.presetSquare, 44, 44, 12, 30, 30),
            (L10n.presetCircle, 44, 44, 22, 30, 30),
            (L10n.presetBar, 20, 96, 10, 14, 36),
        ]
        for (title, w, h, radius, shapeW, shapeH) in presets {
            let item = UIStackView()
            item.axis = .vertical
            item.spacing = 4
            item.alignment = .center
            let shape = UIView()
            shape.backgroundColor = UIColor.label
                .withAlphaComponent(0.35)
            shape.layer.cornerRadius = radius * shapeW / CGFloat(w)
            shape.translatesAutoresizingMaskIntoConstraints = false
            shape.widthAnchor.constraint(
                equalToConstant: shapeW).isActive = true
            shape.heightAnchor.constraint(
                equalToConstant: shapeH).isActive = true
            item.addArrangedSubview(shape)
            let tap = UIButton(type: .custom)
            tap.accessibilityLabel = title
            tap.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.defaults.set(w, forKey: StripKey.width)
                self.defaults.set(h, forKey: StripKey.height)
                self.defaults.set(radius,
                                  forKey: StripKey.radius)
                self.positionWindow(in: scene)
                self.applyStyle()
                self.closePanel()
            }, for: .touchUpInside)
            item.addSubview(tap)
            tap.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                tap.leadingAnchor.constraint(
                    equalTo: item.leadingAnchor),
                tap.trailingAnchor.constraint(
                    equalTo: item.trailingAnchor),
                tap.topAnchor.constraint(equalTo: item.topAnchor),
                tap.bottomAnchor.constraint(
                    equalTo: item.bottomAnchor),
            ])
            presetRow.addArrangedSubview(item)
        }
        presetRow.alignment = .center
        let wheel = UIButton(type: .custom)
        wheel.widthAnchor.constraint(
            equalToConstant: 30).isActive = true
        wheel.heightAnchor.constraint(
            equalToConstant: 30).isActive = true
        wheel.layer.cornerRadius = 15
        wheel.clipsToBounds = true
        wheel.backgroundColor = .black
        wheel.layer.borderColor = UIColor.white
            .withAlphaComponent(0.5).cgColor
        wheel.accessibilityLabel = L10n.tintButtons
        let gradient = CAGradientLayer()
        gradient.type = .conic
        gradient.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.colors = (0...6).map {
            UIColor(hue: CGFloat($0) / 6, saturation: 0.85,
                    brightness: 1, alpha: 1).cgColor
        }
        let wheelGlass = Self.makeGlass(radius: 15)
        wheelGlass.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        wheelGlass.isUserInteractionEnabled = false
        wheel.addSubview(wheelGlass)
        wheel.layer.addSublayer(gradient)
        let isOn = { [weak self] in
            self?.defaults.object(
                forKey: StripKey.tintButtons) as? Bool ?? true
        }
        let render = { [weak wheel, weak gradient,
                        weak wheelGlass] in
            let on = isOn()
            gradient?.isHidden = !on
            wheelGlass?.contentView.backgroundColor = on
                ? .clear : UIColor.black.withAlphaComponent(0.85)
            wheel?.layer.borderWidth = on ? 0 : 1
            wheel?.accessibilityTraits = on
                ? [.button, .selected] : .button
        }
        render()
        wheel.addAction(UIAction { [weak self] _ in
            self?.defaults.set(!isOn(),
                               forKey: StripKey.tintButtons)
            render()
            CardSwitcher.restyleWindowBars()
        }, for: .touchUpInside)
        let wheelItem = UIStackView(arrangedSubviews: [wheel])
        wheelItem.axis = .vertical
        wheelItem.alignment = .center
        presetRow.addArrangedSubview(wheelItem)
        stack.addArrangedSubview(presetRow)
        let controls = makeSwitches(
            onEntry: { [weak self] index in
                guard let self else { return }
                EntryMode.current = EntryMode(
                    rawValue: index) ?? .strip
                SwipeUpTest.refresh(force: true)
                if EntryMode.current == .gesture {
                    self.closePanel()
                }
                self.refresh()
            },
            onStyle: { index in
                CardStyle.current = CardStyle(
                    rawValue: index) ?? .standard
                CardSwitcher.shared.applyCardStyle()
            })
        stack.setCustomSpacing(8, after: presetRow)
        // Auto-hide settings at the bottom of the box.
        stack.addArrangedSubview(makeAutoHideSection(
            relayout: { relayoutPanel() }))
        let logLabel = UILabel()
        logLabel.font = .monospacedSystemFont(
            ofSize: 10, weight: .regular)
        logLabel.textColor = .secondaryLabel
        logLabel.numberOfLines = 0
        logLabel.text = "v0.9.11"
        logLabel.textAlignment = .center
        stack.addArrangedSubview(logLabel)

        let card = Self.makeGlass(radius: 24)
        let group = UIView()
        group.autoresizingMask = UIView.AutoresizingMask([
            .flexibleTopMargin, .flexibleBottomMargin,
            .flexibleLeftMargin, .flexibleRightMargin,
        ])
        card.contentView.addSubview(stack)
        group.addSubview(card)
        group.addSubview(controls)
        vc.view.addSubview(group)
        // Card height adapts to its content (auto-hide
        // expansion included); the external tab switches
        // (44 + 8 + 44) hang below it. The group keeps
        // card and switches centered together.
        relayoutPanel = { [weak vc, weak group, weak card,
                           weak stack, weak controls] in
            guard let vc, let group, let card, let stack,
                  let controls else { return }
            let size = vc.view.bounds.size
            stack.setNeedsLayout()
            stack.layoutIfNeeded()
            let fit = stack.systemLayoutSizeFitting(
                CGSize(width: 240,
                       height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel)
            let controlsHeight: CGFloat = 96
            let gap: CGFloat = 8
            let maxCardHeight = max(
                160, size.height - 40 - gap - controlsHeight)
            let cardHeight = min(maxCardHeight, fit.height + 28)
            let totalHeight = cardHeight + gap + controlsHeight
            group.frame = CGRect(
                x: (size.width - 280) / 2,
                y: max(20, (size.height - totalHeight) / 2),
                width: 280, height: totalHeight)
            card.frame = CGRect(
                x: 0, y: 0, width: 280, height: cardHeight)
            stack.frame = card.bounds.insetBy(dx: 20, dy: 14)
            controls.frame = CGRect(
                x: 0, y: cardHeight + gap,
                width: 280, height: controlsHeight)
        }
        relayoutPanel()

        panelWindow.rootViewController = vc
        panelWindow.isHidden = false
        panel = panelWindow
    }


    /// Auto-hide strip settings (switch + expandable
    /// delay/touch-area sliders), shared by the gear
    /// settings panel and the long-press strip panel.
    /// `relayout` resizes the host panel when the
    /// sub-items expand/collapse.
    private func makeAutoHideSection(
        relayout: @escaping () -> Void) -> UIStackView {
        let section = UIStackView()
        section.axis = .vertical
        section.spacing = 10
            // 纯细条：自动隐藏展开式设置（不显示自动调节）
            let hideRow = UIStackView()
            hideRow.axis = .horizontal
            hideRow.alignment = .center
            hideRow.spacing = 12
            hideRow.layoutMargins = UIEdgeInsets(
                top: 0, left: 0, bottom: 0, right: 6)
            hideRow.isLayoutMarginsRelativeArrangement = true
            let hideLabel = UILabel()
            hideLabel.text = L10n.autoHide
            hideLabel.font = .systemFont(ofSize: 14)
            hideLabel.setContentHuggingPriority(
                .defaultLow, for: .horizontal)
            hideLabel.setContentCompressionResistancePriority(
                .defaultLow, for: .horizontal)
            hideRow.addArrangedSubview(hideLabel)
            let hideSwitch = UISwitch()
            hideSwitch.isOn = autoHideOn
            hideSwitch.setContentHuggingPriority(
                .required, for: .horizontal)
            hideSwitch.setContentCompressionResistancePriority(
                .required, for: .horizontal)
            hideRow.addArrangedSubview(hideSwitch)
            section.addArrangedSubview(hideRow)

            let hideSubStack = UIStackView()
            hideSubStack.axis = .vertical
            hideSubStack.spacing = 6
            hideSubStack.isHidden = !autoHideOn
            hideSubStack.alpha = autoHideOn ? 1 : 0
            for def in GestureParams.defs where def.group == 3 {
                let label = UILabel()
                label.font = .systemFont(ofSize: 13)
                // Fixed heights + required compression
                // resistance: without them the nested stack
                // was squeezed by the outer stack's fitting
                // pass and the three sliders overlapped with
                // their labels collapsed to zero height.
                label.heightAnchor.constraint(
                    equalToConstant: 18).isActive = true
                label.setContentCompressionResistancePriority(
                    .required, for: .vertical)
                let slider = UISlider()
                slider.heightAnchor.constraint(
                    equalToConstant: 31).isActive = true
                slider.setContentCompressionResistancePriority(
                    .required, for: .vertical)
                slider.minimumValue = Float(def.lo)
                slider.maximumValue = Float(def.hi)
                slider.value = Float(GestureParams.hostValue(def.key))
                let render = { [weak label, weak slider] in
                    guard let label, let slider else { return }
                    let v = String(format: "%g", Double(slider.value))
                    switch def.key {
                    case "hideDelay":
                        label.text = L10n.isChinese
                            ? "隐藏延时 \(v) 秒"
                            : "Hide Delay \(v) s"
                    case "hideW":
                        label.text = L10n.isChinese
                            ? "隐藏触摸区域宽度: \(v) pt"
                            : "Hidden Touch Width: \(v) pt"
                    default:
                        label.text = L10n.isChinese
                            ? "隐藏触摸区域高度: \(v) pt"
                            : "Hidden Touch Height: \(v) pt"
                    }
                }
                render()
                slider.addAction(UIAction { [weak slider] _ in
                    guard let slider else { return }
                    let snapped = (Double(slider.value) / def.step)
                        .rounded() * def.step
                    slider.value = Float(snapped)
                    GestureParams.setHostValue(def.key, snapped)
                    render()
                    if def.key == "hideW" || def.key == "hideH" {
                        FloatingOrb.shared.showHidePreview()
                        FloatingOrb.shared.clampToastIfNeeded(
                            key: def.key, value: snapped)
                    }
                }, for: .valueChanged)
                if def.key == "hideW" || def.key == "hideH" {
                    slider.addAction(UIAction { [weak slider] _ in
                        guard let slider else { return }
                        let lim = def.key == "hideW"
                            ? Double(FloatingOrb.shared.stripWidthForClamp)
                            : Double(FloatingOrb.shared.stripHeightForClamp)
                        let snappedLim = ceil(lim / def.step) * def.step
                        if Double(slider.value) < snappedLim {
                            FloatingOrb.shared.clampToastIfNeeded(
                                key: def.key, value: Double(slider.value))
                            slider.setValue(Float(snappedLim), animated: true)
                            GestureParams.setHostValue(def.key, snappedLim)
                            render()
                            FloatingOrb.shared.showHidePreview()
                        }
                    }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
                }
                hideSubStack.addArrangedSubview(label)
                hideSubStack.addArrangedSubview(slider)
            }
            section.addArrangedSubview(hideSubStack)

            hideSwitch.addAction(UIAction {
                [weak self, weak hideSwitch, weak hideSubStack] _ in
                guard let self, let hideSwitch, let hideSubStack
                else { return }
                self.defaults.set(hideSwitch.isOn,
                                  forKey: StripKey.autoHide)
                self.touchInteract()
                UIView.animate(withDuration: 0.25, delay: 0,
                               usingSpringWithDamping: 0.88,
                               initialSpringVelocity: 0) {
                    hideSubStack.isHidden = !hideSwitch.isOn
                    hideSubStack.alpha = hideSwitch.isOn ? 1 : 0
                    relayout()
                }
            }, for: .valueChanged)
        return section
    }

    func showSettingsPanel() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first
        else { return }
        closePanel()
        let panelWindow = UIWindow(windowScene: scene)
        panelWindow.windowLevel = UIWindow.Level(
            rawValue: UIWindow.Level.alert.rawValue + 2)
        let vc = UIViewController()
        let bg = UIButton(
            frame: vc.view.bounds,
            primaryAction: UIAction { [weak self] _ in
                self?.closePanel()
            })
        bg.autoresizingMask = UIView.AutoresizingMask([.flexibleWidth, .flexibleHeight])
        bg.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        vc.view.addSubview(bg)

        let card = Self.makeGlass(radius: 24)
        // Group centers the glass card plus the external
        // switch stack below it as one unit.
        let group = UIView()
        group.autoresizingMask = UIView.AutoresizingMask([
            .flexibleTopMargin, .flexibleBottomMargin,
            .flexibleLeftMargin, .flexibleRightMargin,
        ])
        vc.view.addSubview(group)
        // Provisional frame so the scroll/stack widths are
        // valid before the first relayout() sizes the card.
        card.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        group.addSubview(card)

        let scroll = UIScrollView(
            frame: card.bounds.insetBy(dx: 20, dy: 14))
        scroll.autoresizingMask = UIView.AutoresizingMask([.flexibleWidth, .flexibleHeight])
        card.contentView.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.frame = CGRect(
            x: 0, y: 0, width: scroll.bounds.width, height: 10)
        scroll.addSubview(stack)

        // Both switches live below and outside the glass
        // card (added to the group, not the card stack):
        // nested inside glass, iOS renders the native
        // segmented control as flat grey, not liquid glass.
        let controls = makeSwitches(
            onEntry: { [weak self] index in
                guard let self else { return }
                EntryMode.current = EntryMode(
                    rawValue: index) ?? .strip
                SwipeUpTest.refresh(force: true)
                self.refresh()
                // Rebuild the whole panel for the new mode;
                // the card height adapts to the new content.
                // (In-place section swapping corrupted the
                // layout on device.)
                self.showSettingsPanel()
            },
            onStyle: { index in
                CardStyle.current = CardStyle(
                    rawValue: index) ?? .standard
                CardSwitcher.shared.applyCardStyle()
            })
        group.addSubview(controls)

        let relayout = { [weak vc, weak group, weak card,
                          weak controls, weak scroll,
                          weak stack] in
            guard let vc, let group, let card, let controls,
                  let scroll, let stack
            else { return }
            let s = vc.view.bounds.size
            stack.setNeedsLayout()
            stack.layoutIfNeeded()
            let fit = stack.systemLayoutSizeFitting(
                CGSize(width: scroll.bounds.width,
                       height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel)
            stack.frame.size.height = fit.height
            scroll.contentSize = fit
            // Card height adapts to the visible content
            // (no unified height across entry modes); it
            // only clamps when the screen is too short, in
            // which case the card content scrolls. The
            // external switches hang below the card.
            let controlsHeight: CGFloat = 96
            let gap: CGFloat = 8
            let maxCardHeight = max(
                120, s.height - 40 - gap - controlsHeight)
            let h = min(maxCardHeight, fit.height + 28)
            let totalHeight = h + gap + controlsHeight
            group.frame = CGRect(
                x: (s.width - 320) / 2,
                y: max(20, (s.height - totalHeight) / 2),
                width: 320, height: totalHeight)
            card.frame = CGRect(
                x: 0, y: 0, width: 320, height: h)
            scroll.frame = card.bounds.insetBy(dx: 20, dy: 14)
            controls.frame = CGRect(
                x: 0, y: h + gap,
                width: 320, height: controlsHeight)
        }

        // Only the current mode's section is visible; an
        // entry-mode switch rebuilds the whole panel.
        let stripSection = UIStackView()
        stripSection.axis = .vertical
        stripSection.spacing = 10
        let gestureSection = UIStackView()
        gestureSection.axis = .vertical
        gestureSection.spacing = 10
        stack.addArrangedSubview(stripSection)
        stack.addArrangedSubview(gestureSection)
        stripSection.addArrangedSubview(
            makeAutoHideSection(relayout: relayout))
        do {
            // 纯手势（极简）：屏蔽细条设置，仅留切回细条 + 自动调节（关闭时恢复默认）
            let tuneRow = UIStackView()
            tuneRow.axis = .horizontal
            tuneRow.alignment = .center
            tuneRow.spacing = 12
            tuneRow.layoutMargins = UIEdgeInsets(
                top: 0, left: 0, bottom: 0, right: 6)
            tuneRow.isLayoutMarginsRelativeArrangement = true
            let tuneLabel = UILabel()
            tuneLabel.text = L10n.isChinese
                ? "自动调节" : "Auto-tune"
            tuneLabel.font = .systemFont(ofSize: 14)
            tuneLabel.setContentHuggingPriority(
                .defaultLow, for: .horizontal)
            tuneLabel.setContentCompressionResistancePriority(
                .defaultLow, for: .horizontal)
            tuneRow.addArrangedSubview(tuneLabel)
            let tuneSwitch = UISwitch()
            tuneSwitch.setContentHuggingPriority(
                .required, for: .horizontal)
            tuneSwitch.setContentCompressionResistancePriority(
                .required, for: .horizontal)
            tuneSwitch.isOn = AutoTune.enabled
            tuneSwitch.addAction(UIAction { [weak tuneSwitch] _ in
                guard let tuneSwitch else { return }
                AutoTune.enabled = tuneSwitch.isOn
                // Turning auto-tune off also restores the
                // gesture parameters to their defaults
                // (replaces the old Reset Defaults button).
                if !tuneSwitch.isOn {
                    GestureParams.resetDefaults()
                }
            }, for: .valueChanged)
            tuneRow.addArrangedSubview(tuneSwitch)
            gestureSection.addArrangedSubview(tuneRow)

        }

        stripSection.isHidden = EntryMode.current != .strip
        gestureSection.isHidden =
            EntryMode.current != .gesture
        relayout()
        panelWindow.rootViewController = vc
        panelWindow.isHidden = false
        panel = panelWindow
    }

    @objc private func tapped() {
        if autoHidden,
           GestureParams.hostValue("hideDelay") > 0 {
            touchInteract()
            return
        }
        touchInteract()
        // While the settings panel is open, tapping the strip
        // closes it instead of opening the switcher.
        if panel != nil {
            closePanel()
            return
        }
        guard let manager else { return }
        // Press feedback: quick squash, then open.
        if let window {
            UIView.animate(withDuration: 0.08, animations: {
                window.transform = CGAffineTransform(
                    scaleX: 0.92, y: 0.92)
            }, completion: { _ in
                window.transform = .identity
                window.isHidden = true
                CardSwitcher.shared.show(manager: manager)
            })
        } else {
            CardSwitcher.shared.show(manager: manager)
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard panel == nil, let window else { return }
        let translation = gesture.translation(in: nil)
        switch gesture.state {
        case .began:
            touchInteract()
            isDragging = true
            lastFrame = .null
        case .changed:
            isDragging = true
            window.center = CGPoint(
                x: window.center.x + translation.x,
                y: window.center.y + translation.y)
            gesture.setTranslation(.zero, in: nil)
        case .ended, .cancelled:
            isDragging = false
            let screen = window.windowScene?.coordinateSpace.bounds
                ?? window.bounds
            let onRight = window.center.x > screen.width / 2
            let land = screen.width > screen.height
            defaults.set(onRight,
                forKey: sideKey + (land ? ".land" : ".port"))
            defaults.set(Double(window.center.y / screen.height),
                forKey: yKey + (land ? ".land" : ".port"))
            guard let scene = window.windowScene else { return }
            UIView.animate(withDuration: 0.3, delay: 0,
                           usingSpringWithDamping: 0.8,
                           initialSpringVelocity: 0) {
                self.positionWindow(in: scene)
            }
        default:
            break
        }
    }

    /// Both settings panels share the same two switches
    /// below the glass card: entry mode and card style.
    private func makeSwitches(
        onEntry: @escaping (Int) -> Void,
        onStyle: @escaping (Int) -> Void
    ) -> UIStackView {
        let entrySeg = GlassSwitch(
            items: [L10n.entryStrip, L10n.entryGesture],
            selected: EntryMode.current.rawValue)
        entrySeg.onChange = onEntry
        let styleSeg = GlassSwitch(
            items: [L10n.cardStandard, L10n.cardStack],
            selected: CardStyle.current.rawValue)
        styleSeg.onChange = onStyle
        let controls = UIStackView(
            arrangedSubviews: [entrySeg, styleSeg])
        controls.axis = .vertical
        controls.spacing = 8
        controls.distribution = .fillEqually
        return controls
    }

    static func makeGlass(radius: CGFloat) -> UIVisualEffectView {
        let v: UIVisualEffectView
        if #available(iOS 26.0, *) {
            v = UIVisualEffectView(
                effect: UIGlassEffect(style: .regular))
            v.cornerConfiguration = .corners(
                radius: .fixed(Double(radius)))
        } else {
            v = UIVisualEffectView(effect: UIBlurEffect(
                style: .systemThinMaterial))
            v.layer.cornerRadius = radius
            v.clipsToBounds = true
        }
        return v
    }

    static func dockView(of manager: NSObject) -> UIView? {
        for child in Mirror(reflecting: manager).children
        where child.label == "hostingController" {
            if let controller = child.value as? UIViewController {
                return controller.view
            }
        }
        return nil
    }
}


/// Two-choice switch backed by a real UITabBar: on
/// iOS 26+ the tab bar is the control the system gives
/// the floating liquid-glass pill, which a segmented
/// control only gets while interacting.
///
/// Geometry, measured on device: a standalone two-item
/// text-only bar draws its pill at its content size
/// (~188pt wide) centred in whatever frame it is given;
/// itemWidth/itemPositioning do not stretch the pill,
/// and a 50pt frame squeezes it to ~35pt with the
/// labels clipped at the bottom. So the bar keeps its
/// native 188x64 size and is scaled horizontally to
/// the settings-box width (280/320pt), making the
//// Self-drawn two-way switch below the settings glass
/// card: a plain tertiary-fill track (no glass, so no
/// glass-in-glass downgrade) with only the selected
/// thumb in liquid glass. Width and height are free and
/// the text is never stretched, unlike a standalone
/// UITabBar whose pill is content-sized (~188pt) and
/// had to be scaled horizontally to fit the card width.
final class GlassSwitch: UIView {
    var onChange: ((Int) -> Void)?
    private(set) var selectedIndex: Int
    private let labels: [UILabel]
    private let thumb: UIVisualEffectView
    private var dragStartX: CGFloat = 0
    private var dragStartCenter: CGFloat = 0

    init(items: [String], selected: Int) {
        selectedIndex = min(max(selected, 0),
                            max(items.count - 1, 0))
        labels = items.map { title in
            let label = UILabel()
            label.text = title
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 14)
            label.isUserInteractionEnabled = false
            return label
        }
        thumb = FloatingOrb.makeGlass(radius: 22)
        if #available(iOS 26.0, *),
           let glass = thumb.effect as? UIGlassEffect {
            glass.isInteractive = true
        }
        super.init(frame: .zero)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        thumb.isUserInteractionEnabled = false
        addSubview(thumb)
        labels.forEach { addSubview($0) }
        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(dragged(_:)))
        addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(
            target: self, action: #selector(tapped(_:)))
        addGestureRecognizer(tap)
        render(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 44)
    }

    private var segmentWidth: CGFloat {
        bounds.width / CGFloat(max(labels.count, 1))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (i, label) in labels.enumerated() {
            label.frame = CGRect(
                x: segmentWidth * CGFloat(i), y: 0,
                width: segmentWidth, height: bounds.height)
        }
        if bounds.width > 0 { render(animated: false) }
    }

    private func render(animated: Bool) {
        let target = CGRect(
            x: segmentWidth * CGFloat(selectedIndex) + 2,
            y: 2, width: segmentWidth - 4,
            height: bounds.height - 4)
        let apply = { [self] in
            thumb.frame = target
            for (i, label) in labels.enumerated() {
                let on = i == selectedIndex
                label.font = .systemFont(
                    ofSize: 14,
                    weight: on ? .semibold : .regular)
                label.textColor = on
                    ? .label : .secondaryLabel
            }
        }
        if animated {
            UIView.animate(
                withDuration: 0.32, delay: 0,
                usingSpringWithDamping: 0.82,
                initialSpringVelocity: 0,
                options: [.allowUserInteraction],
                animations: apply)
        } else {
            apply()
        }
    }

    private func select(_ index: Int) {
        let clamped = min(max(index, 0), labels.count - 1)
        guard clamped != selectedIndex else {
            render(animated: true)
            return
        }
        selectedIndex = clamped
        render(animated: true)
        onChange?(clamped)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard segmentWidth > 0 else { return }
        select(Int(tap.location(in: self).x / segmentWidth))
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        guard segmentWidth > 0 else { return }
        switch pan.state {
        case .began:
            dragStartX = pan.location(in: self).x
            dragStartCenter = thumb.center.x
        case .changed:
            let half = segmentWidth / 2
            thumb.center.x = min(
                max(dragStartCenter
                    + pan.location(in: self).x - dragStartX,
                    half),
                bounds.width - half)
        case .ended, .cancelled:
            select(Int(thumb.center.x / segmentWidth))
        default:
            break
        }
    }
}

final class StripViewController: UIViewController {
    override func viewWillTransition(
        to size: CGSize,
        with coordinator: UIViewControllerTransitionCoordinator
    ) {
        super.viewWillTransition(to: size, with: coordinator)
        FloatingOrb.shared.beginRotation(
            duration: coordinator.transitionDuration)
        coordinator.animate(alongsideTransition: nil) { _ in
            FloatingOrb.shared.rotationFinished()
        }
    }
}
