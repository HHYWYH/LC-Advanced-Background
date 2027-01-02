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
    // All live tint controls (both settings sections +
    // long-press wheel) sync through one state source.
    private var tintSwitches: [WeakSwitch] = []
    private var wheelRender: (() -> Void)?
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
        if (manager.safeValue("isCollapsed") as? Bool) == false {
            manager.safeSet(true, "isCollapsed")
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
        RunningApps.shared.pruneUninstalled()
        ThumbnailStore.cleanupStale(runningUUIDs: Set(
            RunningApps.shared.liveEntries()
                .map { $0.uuid.uppercased() }))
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
        // While the card switcher is open, keep resetting
        // the hide timer so the strip reappears visible
        // after closing and only hides again after the
        // full delay. Never hide on the LC home page
        // (everything minimized): no fullscreen app in
        // front means the strip stays visible.
        if CardSwitcher.shared.isOpen {
            lastInteract = Date()
        }
        let shouldHide = previewing
            || (autoHideOn && panel == nil
            && !isDragging
            && SwipeUpTest.frontIsFullscreen()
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
        guard let scene = window?.windowScene
            ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else { return }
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
        wheel.backgroundColor = .clear
        wheel.layer.borderColor = UIColor.white
            .withAlphaComponent(0.5).cgColor
        wheel.accessibilityLabel = L10n.tintButtons
        // Colour-wheel artwork supplied by John, scaled
        // to 90x90 (30pt @3x) and circle-masked, embedded
        // as base64 since the dylib has no asset bundle.
        let wheelImage = UIImageView(image: UIImage(
            data: Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAFoAAABaCAYAAAA4qEECAAAm90lEQVR42s19a6yt"
            + "11XdmHOtfc592/H1tWM7tvMgxA4OAdTgQAKNVNSUNi2vVhWlrVpRgVSEVPVHpVYV"
            + "rVq1QqK/+UX/QKWqSFAICvQRStKgpIXEJaEBOSEhie3Ejp34Ps/Zj2/N0R9zzrXW"
            + "Prap3+Bo55yzz+OeM77xjTnma20hiVf/v/w35cSzDYsdYWtH2HDN43aEtR1j0xZs"
            + "2LAxw86IRoFBQRRAKg7lEIdyiFPlNM6VU3Lz6gzO10NU0RM/nwDkxL/66vwnry7Q"
            + "PAGuofEaFl7F1q5w3a7h2G5gYwt2EOwI7IzYmmAx+Mfx/ELBYoIdBUb1j+ngH8oB"
            + "LtQzeE09g1tXZ+X2w3O45eAM9ATorybkrxLQ+wAbr6Dxq9zxcezsKnY0B88cxC0M"
            + "WwO2BHYGbOL9fOwC4B0FiykWKBoLjApjASkACkCFQnBaD3DbwVncc/om3HPqJrn1"
            + "4PSrDvgrDPQAmNjB7DEsfIyN10DZwmhoJHY0LAS2JLZGbEhsSWxMsLF8TgJwwZaK"
            + "bQdbsTNn884ccKBAWVCkYiUFVSoKBQrFoVTccXAO952/KG84cxNWqq8K4K8Q0DOD"
            + "N2j2JTT7PBuuxGcFRoAwLDDs2LClYccAlsA6mLwhsG4O9JaCjQ2gN6bYxfNbU2wD"
            + "bJpCUVGkoKJgJRUrFKxQsYJCUXAgBZcOTuMbz12U+86/BqdKeVZx+zMK9BzkFjT7"
            + "HMw+R+NVUBjBqMFgIAwE0UhsadiA2NkEsAEbCtYm8ZwEqwVbFn9rgnUA7Gwv2JrA"
            + "rEAlwIai0IGuUnCIigOpOJCCAoVAcOvBGbz9pkvy1guvQRF5jlD9ZwboSSb4KJb2"
            + "SZJPwfqNuQBooDjEIEEBGogdgQ2JjQHr5ixOYI9NA2jF2hzodQC9oWJr2j+3pmDb"
            + "BKACUqFQVBYoFQXO7irF2R2yckryecWdp87hHbfcLveeOfeys7u+vCAfwdr/odkf"
            + "gVxAMQh2AbJ1gAWAQUACENdGgQCk/xgKCAGpIM2lBoRB0KBoBBYoFgILiR3pEmKC"
            + "LQogBmWDkGjxm1USCwyFho0YKokVDFsxHIrhlFR88egavrJe8203XcSDt1yS06W8"
            + "bGDXl0sqyC+itY+SvOy/muwALCAW+J/L/iAEEAlQtQMtAgjjphUFxUBoeGaCLDAQ"
            + "Dc3BTpvX33qAJBRKg0KgNAiBBoGCUBJFiEpiB8MuwN4IcUorDIJPPP0kHju6we++"
            + "9Fq5+8zZl0VK6ssiFfYJsH2cgg0AA7EBsEBgQDzyq+mEdaCpEOQj/x8AdPqzQmYo"
            + "oeoOvgPvyUsjA3gB6V/TElwCSuQ9Ex/7xakEmjgVFgEWI7ZKnNEVHl8f4VcffYQP"
            + "Xrwk77h48SVLSX1pIG/A5UOkfRZAA2QNYN1BJiw8BrrbgIh/LyUALYBz0MEWgYrF"
            + "58tgknC6Usn88dvY9NavjX9ESvweCjFntMSFWCBYERE9BIt4QF6EOKUrWFF85Mkn"
            + "eHm7xXtuv11Wqi8a7BcBtDMKvAYuH6DYowHeEYSbIRliEEpPewFAxG9rgcKo/YZ0"
            + "yAUiEng6ExNbGSoOYefm3s+V/ErKJGcSziYvjt8FoKHkvRbMNlmwoGAnggZgUbeg"
            + "Z7XiU5efxtXtwr901x1yttYXBXZ9oSADCvAKsHs/1R4LQI8B2YABsqAhIh0UAktg"
            + "qP4zpEAjIDrEhAhRCAwxQTw6hNAAWaEDcMbPpYOsGWQhIyxkoKWDB3PAXUpcagyC"
            + "AkOTBgPQzH+OqeCMKj539Trev3yZ77vnTjm/qv798vzh1hcmFwryaWD3y85kbCC4"
            + "DMFVANcgvAHhEYA1XK838TVbADsAOwgbxAwQg4yb3UVEBEUUFf5WJUCX1G/pEiOC"
            + "vc8N7sfFoV8YhUDMPxZK6L0zOd38QsMuCla7ZtgYsTHD8WK4vjRcXRY0CL5yvMYH"
            + "vvQ4r+6WuDtfdkYzbsWrwPYXKfYVQBYANwCsPfhxF+ANCWfX4HE9BaGZ1LB29Nsa"
            + "gpJfLROzZQCmohAZbyGSXgKgyw2g4BAaD7iigHlcIP33ojjjjXSJi/ct+E0FWjJb"
            + "FbAFqCs8cnSM93/xcf7A61/7gmSkPm+QsQU2vxKavAV43YMfNxDsHHjGV4vrp0gB"
            + "aACqA8xgXWSJEklL2joVQQkgVRWFGhne9D+ZuR2XgxIXwMG0+EwITgfffz+PE0zQ"
            + "KaApDEPDDQYz8WxWCFoDVWFsOFcUj1zf4Ne/9DV+/+tvk6ryckoHgfVvUHafB2wH"
            + "2FUHmtdB3ABwDHATkrEFsAXZIGhh8RxUjZtNJhZIBioQSpeMIoICQRXFCooq6s9r"
            + "AC+K0oEv/f0ixesb8fkS/y/dNoawUKaHdhfE0PBmwNKAbSO2zbBphuOl4WhnuLoz"
            + "NCr++Ooav/XlyxREOHppjPbgx/WHgPXvAroAuALwBqDHk/5aIOaWTKj+u5uzW2mh"
            + "xBPAk5/IoKgiqFDUBEtKAO8fZypdEniIgyzo32uRVebPtLiTrMuWPyd0B2NUB8oy"
            + "G/U/pxlh4j67SdhHT2mhRlxYKT7x5A1cWFW88/bzMLrkvQigI/jt/gg4/hAFO6Bd"
            + "AeTIH9i6hMgCiI2LIoSgQpiJijsKZXezsMmNMH0FFYjAVjrYUZsQxVYENRhboJ35"
            + "CoWooBAQFFDUA50IKK7bFoGRENAKhPQLQmeyJIoU0OIBAQ0okM4OBzoiKQ1nasVH"
            + "HrvOO88cyj3nD7yCIC8IaEZx6AZw479S2sYDn9wAxK2cu4jFWa7WMwmBRI0jEhVL"
            + "Hab/Ehzk1yiXSoBiccsPQGu8dRmpUoLxKQ2KooLSgCrBZindy5ho/FyELDhjJdJ+"
            + "g4ZuMzTavyZB9/fVay6ivWxgBpgRYoRUwQcfucG/9ZYqh+W5E5o/gdECXP8gZfuY"
            + "g8trAI4cZN11l5Eptqt9gs3p/W6pex0jExd/PzRSRohzUGswuqIqUNuQlHwUURR6"
            + "AF1BnMUsoLhHN8IZLkATFyuLf0covSjA0G2jxO+o0a1RWHP972ZUHGSa86sI8NjV"
            + "BR9+9Ijvvfec8DmQrs/pMjafAW78jksEr3nAk40/GHJRzFG0+K4SXCLGPZS1oykk"
            + "KR2UERbdBqZbLh3IBFtQVQNsHRodLqUmc6mAKFr8001SnyMWTBcgc00Laen4RHsM"
            + "VIgVmDng7ECn5DjQCkJXwO9+ZYNvvPkAb7jp4Fn1+lkZTS7A1Q9R2hbAdYBHII4B"
            + "jRRbFogwGC2ACsS8MSpaHLcseXqOHDrszOWUXphoT8vTExeUidHBYgiqSA+M/hgJ"
            + "jojC1OWjgGDzz5lk5S58cWSkJoJmLltRtwoAvdfoV6UAAbQwqogi/kOKQNW1v4Aw"
            + "Az78yIb3XFiJPotQ12dNsW88BFl/wXWYRwCOPdPjzoHW1jPcDqAOoAQ6GUf/wl5L"
            + "ykAoWUrKMqg7FhVPcAoKqhZUDl2uIliJYiel++0SzxXRYGuUs8S9sonf3k1GImQi"
            + "aPTssrlBw4JRTVQqzDLJ8dYYOSdf+cf7FVIIVoeCL1w2/P5Xd/iW25/J6nrSZcCO"
            + "gCu/TbStB0CGR5ZduIzmvk0jSiNZkb9o5ncFiMYnZE6Rww1kMOpsLpFYKCSCXgng"
            + "S8rHnmwM4E3Ub+kEUdCDoAXYOgHdJNIYGVMeLh8l2Ds8tlAhXT4iMKKApoB6YlQJ"
            + "HIugrAQffXTH+y5WOaz6XIx2ftq1hyDrr3jW16470NgG0M3ZnElG3iIat1wATL/R"
            + "/cdrGemwSHyPAoznJe4EyVJSAekN1AyGRUsEPQ3AC1YiQzrUQfBszhlMiWp4BsJ0"
            + "PlSXEXFb5zUmz0JpAjX/ORpNXjHpRStndokU3hkv1JAP4ECAx64Sn3xiwYN37bO6"
            + "zkkibQO5+hCFi4NsmfEFo3UZRd+kSP5lqhOAE6tRAa3TbacdXA2GiJQeEBnGDbOX"
            + "RvFgyAAapWt2zSRENFyZZFkjJKLfR1DxkLtk8BAJudHw2pEU9VaagytU156Ukfgb"
            + "FhmML1TcACArwUNfbvy2OyirSTvqvjb/obPZtkA7AmwNMJOSkAyBt5mQqTNOuIfQ"
            + "MlagOKspNcAs3V2kZOzLiINMlJCPAForalOsxB+u13BGqwRJNMAl0sU3jY6KSIDs"
            + "eGVBihgJkqVfjkSmUCMvCUlkifTQv65lEDeBqGJDv+iHKnj0CvBHX2u4/1LtrK69"
            + "SA6Cl3+X0o4c5BbBjy4ZFLdy4vXJ0FrtE0G9a0LZYy6kQmTl17TUUZeWZHYBpHSN"
            + "RrBbqWCCDA+KhTISFgUKBQeiIzGB67Op9yXVvJ7sBStvAHhyBBgUDQFoJD/sWat2"
            + "T+1Fq7n655+DFYCCpg72joKNKI4Dm088Zrz/EiXltfaa5vpR4MbngbYFlgAaW/fM"
            + "MIhGd1rEry4VoukyZlkoQCuu2VL9Y6lDSkpxkKdyJmOoxTAkBOKzGQ5s7a5jtnZV"
            + "HGiXC2dwMfT3NdpUEIGJeScmtLtBUFljmMflo9evs2EczO6pehahzAFveQFkFKkq"
            + "BAcCPPwk8dXrxG3nPButmaDz2h9Qd9cB2wDL2uWDbRSMoqsqosHclIESgaz0QCYl"
            + "9NYKRILFqABWDnopQ2okS5lzi8ovmEjxIlL31gGyuo5WRU+P3cYJTN0nN2NYOvEG"
            + "rGjkUA5eQTI5dDrZnIBH0DRGQMw7NgKkJzKh45ryolgLsVHBVQg+/YTxtnMq9EKx"
            + "uvZe+wzQdg7y4rLB7GRr1AHD0uxpcTK6t5RK3P4F0koPkMCJRymRfk9NK5ksHhQa"
            + "3zeSF0VVQTXFKtJu0bidRWDqxaLGyc6pu/usRQuj2hdSZMHaFhGiMcAPwDNVF5Ms"
            + "oIDNHQqz+mcIsJ3RGxWsRPCHTxDveSOjsgjANk9AbjwCtBZAB8i0XhrsDWyOzgVO"
            + "ugu6rWOrXXv3Pp8fizOboqPWcaJbyLiIiigwaXUZiT9mJYoVvG7dojttBjS6CVq6"
            + "d5bePDe6Lqv5xaJF4tKDX4Ae9m5oNCKJyWJHkC4Z7fk+1NSnrgQ4XQWPXgaevOHy"
            + "4cHw6mch68te1N9tgRZMJqdcw28R6SOxweJSQBZIKYAmkJGO59el9rbS9TdlB9Aw"
            + "m8O5iFR3JPRAV2OKLgNhsvlABa25GcxEJTNkyYQkstGWfjcAbdnotUkuAuDUaQ2A"
            + "1YhmXmbo5rw7kgTbg+eWwFqI7Q64TODzXyNuO5eu48YXibYAzdkMW0A2gM3jVpQH"
            + "ZXYUYXMEBcIygIWGZORzESAlgqDMAS+SGtRJkkqAXIKvmRmWqYOCyArd3hnF2RzJ"
            + "iRfrGVVCHyPzpGK0sVpP14ePzmCn2Y1nSAYR0jE+Rnyc3XJFdGYIbAXYbB2vP34K"
            + "fOe9kEpbIMdPuGzstsCyALZE4R7RVg96TCBnXaDXNmQOZJiGZMpk9SaPPcmNu5OU"
            + "lqmhCn9bwk+Xni0KisDTb/UCfQa+IoKmPtjuwa2gmHQ9tnAWJcDWSYvVZIw1mIOb"
            + "TBd6qy1nRJja3GKEAYCo17WbCHY74FCBLz9NNCMqNk8Bx0/F5XDZcKfuFXqhg8yI"
            + "ql0ysrZRJvfRNbb2IEmJNLtNnpu670TalDlq/OwAWuNi1gyKUBRBlEa9nmChySXY"
            + "DJQAMYD2ng8aHeAlWFuoaJQ+JqaYB3hCJi1Az7KDEWI59bQ/wKZkD5ptAbASfP06"
            + "8PUbROXx45DN1QiEi3clg829shkA0OaRlmCoZZY1O4h9Ju/57NRsqYPl3Wt7YkPV"
            + "Pasn0SesWlFa1KDVbaGZwMTTay/ue2ZYIpU2pucd4BXMbI4OfB/eQTRs0aVCQU/L"
            + "AxehBbt9vpuZ3IhAlUAThPLiaA08eY2oOP4qsWwHyK05oyVqmyqjTiulF34Q6bPP"
            + "TJR91qKErsfIAWRos7gX9WlR98onkxrpiY52nU+wi3r9ecWsNzuLTXyMIfuRXrMI"
            + "pxEVOY2mQ/rkPvTo8zwhHyEZ5vSgzLWSGBfLdCu+t2Upguw0S6CXneDJq2TF8VOQ"
            + "3eJBcFkwBtVyHCBuYwaro5AyfG/p1gyqE0A6tfJ1FK6a9gA5Ltr0kApYnZxJ3BUS"
            + "RaVwH6vIBjNRadE3VQqKCWp43NaBTZ32GrRPMKGXSwtcf1cB2GC5Dx1rAJz3ZovP"
            + "L3TJMPrFKHFB0QgugBXB168TVY6+7iDvds5omzsjGBIxF751cg+ck5dk8jQ913TU"
            + "P0SnJEWm5GaWkHzOS6yzG0n3sYoenmGk0wny/JBoxGYZMz2zZL8v/PWqGyti4XDy"
            + "yc4lQFQSC+NCeEMSgth7jOGOEhdHBGDzTs/la0DF+hqwmD+at9FBLzdCk9FZBpVe"
            + "Q4adLB4F2+1EoiLTW5u7FGVcCHh9pEvJrOkIfx4XqKJGV8XrLm3q2pRgc+u3P2Iw"
            + "MoOVRBDMHSxGEPQpJZwAOMFXcabuog/d7wSYB1bzcbKc6dIwEGiANOL6MVCxvT5G"
            + "c5YWM8Wh0Sbj3urF+/g1TIGyn0KDChbdT61nxqa/liEJw1OHxrPEz50ATxmJgZrs"
            + "ES4xRqCmKEY00z543sOoEDVamIwxCo3J1d00zoscUI+pqj6BauE0Jh2WkBbhkBkz"
            + "9sFVgfdHsBC6KthuiIrtxpncbOhz76mOFtV8+49bfqpDy+Sn2wCwp9lWRmlUJgAz"
            + "OM5sl/ki1OmO8p+10gJp4Z9TFqaGWMn6r3CMn8WfNvumLKpLDDouZF9kNjBGvbKg"
            + "5qDX6IdLH//N4ZucDQn3AQINoBFtJ6iecps/fMQnOtyzHZN9rdZIm6VMX6dAfZaC"
            + "k4wACZv0WUpYQ53S8wlkkc5099/RAFbX6ja3GujaWDm2ZPqA0cQdibGfMSLkiUiu"
            + "nJKJJ7Hi8M6jy8FevR/9bBvzKsl8ja9p/lzbAZWtQQJoLhy9wHykJY9ZBm9fYVi1"
            + "eU2izSAPuemJDKeR2pz+l7IvPzJ9D09IU6AnEXQ4AelTXXyWRaZpJCiRpwy2il+Y"
            + "vlsTMtKlIqe2MLN7yM2Y6nKQvQnFWEwaKXsVaEiHC/dYQZp6gpQTGd0ESLd6czsL"
            + "e62tAZiMoNmmr+eYVnKXoicWhhIA80aEj+L7gBS9Msb4YwmLVDsmpCY2I4YdSfPE"
            + "N4ImjdG24jTj4R8nnrQhFWb+udL/DX9ep39TLf25eSMZWIXjMHQz2qelJn3O92dL"
            + "F4kAZ8Dya4tOQI7OjESmhlJGi6hMF9L8ezs56QYu+k/hv8VXIhq88x0pcpn+6N6v"
            + "yOsTbqPakIgcRK8I19CfQ5/JG8D7GBhtfB3DaQzQQ1RiGkPMCXFQgEo9hCzN3fiS"
            + "909IRBb6U5PLNFYZYHWwqZAyDZvPF6lEF6XIYHh+v80XKEJCd8hLTD2FEMO670r7"
            + "ttDtnFl0Xi1lxZlag+nGnGBjNGDZF0UZd0UGvRrMtmcwWzro/S4z//4c9U1Jkmil"
            + "SQMOi6JidT7npND3LmWMb+2zOQHWESSKj7lK5vwlJ5dkWtQZbSBYCcBjslPnBbbW"
            + "21rj5wdLo9OTrbS+udUSDIE1r6axZa0YXuQnJgmgr1BwsNjZKv2C7D/vHxfLIZv4"
            + "HzMTdTbHvjdabO4pgWICNeL8aaDi9EXXaPNfEJQxGJPl0T1gx1BTss3BmubrNJoE"
            + "CVgWDcocpAxScvF4GbubUUGLFUMMMS0jiyC99hG6iJbGyUuXrRHWYs65eQVODagm"
            + "k5azy4oZYSZRG0kmx10weWTSAvhJTqYLEr0SZ3SQr1Bx8zlBxbnb/W9p4gGqB0Od"
            + "GD2BhWmApkwDNJwvQDAbMi5Mam1/wgOb9AswrappRHGzHlWk1ymn9dDofigBNvOG"
            + "aWSG1tTrY/F+sl1s2EFOgFpu58buOemDi8bBD+Yy0azRIRtDTtDv1BordTdfACou"
            + "3CFAjX8t4k6slw0fxWDqhFWsDHbcEuwwtqT1FeX5faT2kvsAUwBdfEC1BNV6WS0f"
            + "B7HeEbPXLCjmt7WaL/W06O05uAJrnN73TgxbelxPLGrOteRAv6VU5GYAO9caLYLu"
            + "uBN8/o7zurvDYEQVxa03qVTcdBdQzwLtWvSCwiMqwimcKDHLxNwyMqZ+n5XuhVwW"
            + "2KaUOkFO2fHgKdrCbRSg5HZrmtnJQmjaypE4eH0DqEYsRuzMYiJfvfvR4GAbAmh/"
            + "ri3ojEeTXvIskzV0oC30n5DmARUhFYXsdwKNvvgQWq8ApClOHxC33qKocuF28Oyt"
            + "kCcfcw+7BJVzdjg7nCqj9mHJYA6wu2cKK4Y2NlrhxVnO2VYALdNd4D+jDmbnDHZf"
            + "a2jzZHt0gLzOUYiQEWLXfD8wJcOangB6FObZ5SW6ui1q0f1Pcl+uwXJXQJ960gCb"
            + "0Td0flk3SdKIixcUN91UUKWsYDffDeweclewjMnPHnx0AmMPlGCvNgdeFFxcn/sC"
            + "UGaHZYnYFtZP1ZMP4ySaGVxL9o1GSVbnfuSIqYqUDv+jCwkJBjdLybBgr3ZG+0Ng"
            + "RrSUlRb5UHjzDKKl7wcx5IIoNphsJtAmKGY96yxByNfe5ns23gV/7f2C9mseQpde"
            + "8e9LPqnDjMpVzwiSvcVP0RBp4Z9nizfGqcDAPjU9I41yODzDcBmabOZUaOozBNE4"
            + "9npzDfmo9Le7ZrGDEixeBK21ABtoTYL12XqSABnhWNgtY2d5JiwG0HzpU4woNpkB"
            + "s/izfFDnntetpE+Tyt0PgKcuQK5f7Wkoov8Gtc5aUcF0/0yOI5s9i3+NRi0h69kY"
            + "6ws9AbEp0GqNEgSBxljPsAnc1Of9czx8u8v3ZEsDSjgQD5AGac3BDpvnUuEDMtnB"
            + "7sAuQ0LYpWcU72nq7xti3xHdmYDNs9OM3+Ie+tx5wb331jG2KxfvBi/eA3n6kz7A"
            + "2FqwOtw3217nOzO8YR7bvo/m1AaLSMqC3lHvDmayg11CMipFCZXie4TO8jaicd+R"
            + "8dMRNCplJZKLYs1vlGBeC2a3LisOagsnYqawZpMVxL7MxM9huBuGphdfK+h+PEnK"
            + "Zrjz9hVuuaXGkKM1iBbYN7wDePihqDdwzEJ3oGOvO0BljEql72Ee65AJTg+K0ovj"
            + "Mawc3xMny6hB1Hy8VyewJUudGh2W5cS25FRZhMaYlx+EVZLVJLT5gYTJ0NbfHw7E"
            + "34Zb6WC7dKBNchLvJwzuZmLsIv18dNMbgbfcf+DTqwbU/OXlre8W/uZ/pNy4Fg0A"
            + "2/e4tuRZD6OWUcbGqWQdpExlxHQkaeWUoQQJ8glg1Rx4ab3B6xeghX+Wk+tjeZWj"
            + "lYWewJQIYrX5AYUWJ0V2vbbJ6pmgTXLh7EbX8g6sObtbPBj1+xx0BMcRFhfOV9z3"
            + "TaclC6ExTUrIa78Bdu8DKJ/8nw5uYxR1yv4aBaZsEOEcOO3vd1mYAqIucR4Khz1M"
            + "jY52M6P3L2K9KyOMtLssUyDEkA+zrj/+9UBp6a1DQugOIYs/zmQdcpKMNnQr2NJd"
            + "dGvISUKka7V/HyMb1b44RSre+KaKWy+t+tpyzVKkaAH+3F8Ufuq3KZxKVyZu307s"
            + "rDBAFa2uqbZEwShZHQOBNecAsJc5etCLtkgwWnoALOiHtok4fWR3gtBlP22PiaSS"
            + "bLb94FgtmS1oVjzAESOpSXa31vfBU0raxOZMXtwP6AiI5qm7lAJV4lu+/Yz0Uk0H"
            + "OtbU5IHvgt3xBpQvPgxOLZphXaa9QfqBIZxG6rq3Nhm2zaaUnXPAS3YzahkhGygO"
            + "eK9YFb8jZKomnjysmB4I/XiJ8NSd0eKsbm77Gs0zvpiZSynh5ESsB8j42Di9jy4r"
            + "ZjYVkzyPaAtw970HePP9Z2doxw4LrEEPz6J95/cJPv/T3qRfGvoyd9/lyuww6s+K"
            + "EzULnGDvVE9uEakS5D4qpFPhyKaJUwClRSDUvfZYtpGImQw+VV16hyPOAGHclDQ3"
            + "UvSaSMvbP2shU/bYogo4LgAGy7vMxMXIenx13X7Hd52XunK/fgLoqNaR0He+D/ab"
            + "/wn6yOeCoW2Alk5CR8VOCvZq087mJSpYnMqqOcIQdZSYxZLC0SHPHyjmLkcjCEu4"
            + "jj2gx4ErUe7z/aq8hl2fo0TanYg/v2PzllfzGWs2P486g6PZZPGiwJSBEW1os8XF"
            + "IgxcCu58/Rm8/dtv9pv3WTdnxVktZy7AvueHhT/3LylSvfoi0foYRyFNzOVoEyag"
            + "rNHcpkfmEqDLJB3FA9+Y89ORdkPz7J/9qai9HuK8Cdb7Xt4GthjNCqCrnbB89BMe"
            + "yUjTFz8HzyxKq5N0dHbHx3kX7F8E8b0dAu9+761yeKr4MRPP3DNMSxqsftf3wz78"
            + "KygP/15k29b36+XkRAFnbzzVRkIickXGzz3Jukae2VEmoKO6J1NNQzUnUZ7lbIYy"
            + "9Dr3P+h3RmU4j8aYKmW3exouJN+nNXcflAG06Z4Wp3wY6ecvzcExFqjazvCmB27G"
            + "2x8MNp843qA+44wOGuTgFPDXf1L4Mz9B2W59Nu/ESYrRTh7e+mRa3QNfsFkD2OIs"
            + "d4cRTFYMbe7zHBKrGss05zE1JsDpSM3Su62C2NiiJzCzXNR0JGCMixGSdWfTCG6e"
            + "1TUbmtxsHIbS0/nopjQTlFqxOih47w/dKaW6HTx5Jt4zj5FQBcygD7wL7c//IMoH"
            + "ft5nLzIwzjNX85yHnpASPTHhkt9rdF3uteYSnw8x16ngndlgBxpTc/jEgZnT8pLE"
            + "MmfO3uW8Xck+Hjk9PLkya2hWulTkJH8PmDYyQb8DfK9Fq2K33eE933sH3nD/TTDj"
            + "M9j83CfQSKwS/I2flPbJj7F+6bORHbbJgZwAV6bafpkchXACOv767AUpp3KoDX3u"
            + "7G4B8u7EsM5oLnTJiAwRNIhEUDSimg+ep257dc+POa6wYLvP4VksBXVtbugHp7Qp"
            + "YUm7J6KwHfG6N92E7/mhe4TzQQTPF2iYQc+/BvwHPyX2b36cut0C220Y8ExkThSH"
            + "erq9N+g2CkVah83L5l1W/rNoxFiP00kyREKnp5/NqW/US7elX4AC7bqcXRgfG/PW"
            + "VTGfBi3J/p6kRbLCTGQ4BcVojcV+TBHB6pTiB370zXL6bA1JfCFAdwlpKG/7Diw/"
            + "/I9E/v1PU8oKsts6MGXpu/oOtA1gm6W/CnBjfmNmeXZPdJqR7kmKjLKoyP5hJHt1"
            + "DpuAj3Q8zj9VaN9NqVFwKpzOXUg5AXqqngd7t6nYtO82ovJHRVlVtGb4qz/yJnn9"
            + "fTc/p2Q8v3PvAmz9vr+P9oWHUf7LL0JKBXbLSGB6dlfGx4mNDZfRN25kLtzqdABW"
            + "mYDG6A9ml2dm8R6b49+JE7/yXGqgjqAXramaWaKvnbrtg4Tlc9CFWUaVLiMthmMS"
            + "7LKq2G0WvOt9b8C7/8q9/1+Qn8cBgx6IlAB+/KekPfk468c/4qAuu2kmbtJtmVtT"
            + "ZbgRKdM5xXPNeW6t6LCLOi17zmk3cQJ0GR0FctpVDBCNHejBZplYnQ/rJ4ZIT0ak"
            + "A9xiOEaLYtkseOs778L3/eg3yfM9dff5vZgCnX12+Wvgv/qHLJ/+uD+/7IY0ZF9P"
            + "an+OWiH53LzUmRP8fSF/3gSogB7GGvMBgIO+reX7iTWCX3ycO4t7Zx75+4aCrQFr"
            + "xsuMgDiG4NgExxAcgVgTOAZwbIZj+Nce07COF9lxNps7jFUBDXj9W2/Hj/6Ld8nZ"
            + "C6fw8gIdc8BQhT31OOxf/wTrH/ye36m7LKWWqZEaYEsdfjiBDpB9R7CeWLwvDqwG"
            + "uLIaQDPX4wJkC8AT9LxIezuMii3yFTD8rPZjCNYkjinwY7mAYxDHBI6Zbw1rI9ZG"
            + "P0bRgLLyWfF73noJf++ff5dcuOXMnxj8XtrLgwTY7amvAP/2H7N8Kpi92QZTdTBc"
            + "JxarPgvQ+6t0rsMBrExvZTUxeTVWmhPoFITO8mlXXSoagDUDaPppqscMZvuRic50"
            + "EkeWoBPHRqxBbEHIqmBpwBu/+U78nX/23XLh4gsD+cW9Dksy+8rXwZ/5p9SP/pbf"
            + "OpvNyNETZH0WoKXsryvPGwOyAuRwSIUk6Mne1WB3l4wEfNrqlXERTPyVh9YA1vGy"
            + "UGtJJgfQweajBJnEEYmNADhVsW3Amx+8G3/zn3y3y8ULBPnFv+BNgr05hv3sT7N8"
            + "4Jcg1uD7MDZpsk6ScnK9LQr8khsleXBKgrsa8sFZjye9TulgHRqd+zUsfYdmBwmd"
            + "pjNbgCM4+EfEAHh6u6mCdlCxU8Xb33cf/vKPPSj1oL4okF/aKwtFgCSA9ku/AP35"
            + "n6VeuexAb3djnzsDn5445SCbrgkyywBZDgbwHdzVABVTUGQBbBWMrvs7j8HuBSkb"
            + "xCYA7owOTc6PjwuwHBZsVIELp/Hg3/1W+fbvf2A6gODFvUDIS3sJp9xiEoV96uPg"
            + "z/47lj/8tM+DbLYxtqD7C5uq0+LnvHN4gtESmsyVnzKGgzgwqkxAB5OT3TKxm+Nn"
            + "NynYgliTWIsfJ54OxN8Cx0KsV4rdqRU2qjh//yW888celLseuCMmRQXyEl7x5uV5"
            + "razWgFJg167A/sPPUX/9V6FXLjvr19to9E5bVvODM9DhOGIBn8FowRwQ5yMoytDu"
            + "WTrmg1vihIUNBBsE0KnZEo+VYn1YsVXBcv4Qd/+1+/HNP/JtcnD28HklI68e0JNu"
            + "E0D7vY8Dv/Bz1E8+BN3sgNbAzRayWNRvS2xnzUCHHutBnJV34AB3tzG8M1HjpLI6"
            + "yYk+U6uZhwModvkaGkJsRHCsgnVVbE5XbFcFm8OK02+7A2/8298ml771rlDHF6fH"
            + "ryzQc5aoClt2sP/+G5D//MvUzz4M2WyGfu9yHXrenD0AdDUFwmA46jM99AxwB3kG"
            + "fmZ3HHUMdxubCmwPCtanKjZFsT4sKG+5hFt/8G1y2194M7QWB1jkZX2dvVfmhSOn"
            + "rqTduA774H+D/PoHKJ/5DPR449n2dgdsdrHWkYdbnQiEMgHMA39rdf8UG57U6vlM"
            + "kAC8VFgt2B4U7A4LdkWwOXuA5b5bcfp73yI3f883op49fNlZ/MoD3QFv4SwAOz6C"
            + "/a+PQT74Pyi//38hTz4N2UZxKiY2/dX4Zt2NYyX2GLzaT8Fx0olMSdNqBRysgFUF"
            + "tWBbFcstp8FvvQvlvW+Ww+94PfTU6hUF+NUB+oSc9ImEz30e9rH/TfzOx6Gf+xLk"
            + "6auQrcUqXIkDsqcd8RbPNY2MsI6Dr3q6H9KjI2GiFuBwBbt4BvbmS8CD90K+814p"
            + "b7o0ZlJfAZn40wH6JODT6rPRwC8+AvzBw8CnP0t84cuQJ56GXD0GNs2Xl3Jlzsq+"
            + "y4AOaRE/sJBlBRwcgBdOg7dfAN9wEfimO0Xedifk3lugOWTBaYToVXrFavlTeQF2"
            + "y1XWsn8tdjvYE08Bjz0BPvo48cTXgaeuAVeOINe3kHUG0QqUFXjqEDh7BrhwDrx0"
            + "AfLam4G7bhG87hbI7RegByeqwM3Gmsir/N//A5w63ughlLwEAAAAAElFTkSuQmCC") ?? Data()))
        wheelImage.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        wheelImage.contentMode = .scaleAspectFill
        wheelImage.isUserInteractionEnabled = false
        let wheelGlass = Self.makeGlass(radius: 15)
        wheelGlass.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
        wheelGlass.isUserInteractionEnabled = false
        wheel.addSubview(wheelGlass)
        // Image above the glass: glass over it frosted the
        // colours out in both switch states.
        wheel.addSubview(wheelImage)
        let isOn = { [weak self] in
            self?.defaults.object(
                forKey: StripKey.tintButtons) as? Bool ?? true
        }
        let render = { [weak wheel, weak wheelImage,
                        weak wheelGlass] in
            let on = isOn()
            wheelImage?.alpha = on ? 1 : 0.35
            wheelGlass?.contentView.backgroundColor = .clear
            wheel?.layer.borderWidth = on ? 0 : 1
            wheel?.accessibilityTraits = on
                ? [.button, .selected] : .button
        }
        render()
        wheelRender = render
        wheel.addAction(UIAction { [weak self] _ in
            self?.defaults.set(!isOn(),
                               forKey: StripKey.tintButtons)
            self?.syncTintControls()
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
            relayout: {
                UIView.animate(withDuration: 0.28) {
                    relayoutPanel()
                }
            }))
        let logLabel = UILabel()
        logLabel.font = .monospacedSystemFont(
            ofSize: 10, weight: .regular)
        logLabel.textColor = .secondaryLabel
        logLabel.numberOfLines = 0
        logLabel.text = "v0.10.1"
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
        // hang below it in their glass container. The group keeps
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
            let controlsHeight: CGFloat = 92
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
            // 纯细条：自动隐藏展开式设置（不显示自动优化）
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
                        label.text = slider.value == 0
                            ? (L10n.isChinese
                                ? "隐藏延时: 始终隐藏"
                                : "Hide Delay: Always")
                            : (L10n.isChinese
                                ? "隐藏延时 \(v) 秒"
                                : "Hide Delay \(v) s")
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
                    var snapped = (Double(slider.value) / def.step)
                        .rounded() * def.step
                    // Hide delay: 0 = always hidden, the
                    // next step up is 1s (0.5s is useless).
                    if def.key == "hideDelay",
                       snapped > 0, snapped < 1 {
                        snapped = slider.value > 0.25 ? 1 : 0
                    }
                    slider.value = Float(snapped)
                    GestureParams.setHostValue(def.key, snapped)
                    render()
                    if def.key == "hideW" || def.key == "hideH" {
                        FloatingOrb.shared.showHidePreview()
                        FloatingOrb.shared.clampToastIfNeeded(
                            key: def.key, value: snapped)
                        // Snap back on release here as well:
                        // the final valueChanged can arrive
                        // after touchUp and overwrite the
                        // touchUp snap, leaving the slider
                        // below the limit.
                        if !slider.isTracking {
                            let lim = def.key == "hideW"
                                ? Double(FloatingOrb.shared
                                    .stripWidthForClamp)
                                : Double(FloatingOrb.shared
                                    .stripHeightForClamp)
                            let snappedLim = ceil(lim / def.step)
                                * def.step
                            if snapped < snappedLim {
                                slider.setValue(
                                    Float(snappedLim),
                                    animated: true)
                                GestureParams.setHostValue(
                                    def.key, snappedLim)
                                render()
                            }
                        }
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


    private final class WeakSwitch {
        weak var value: UISwitch?
        init(_ v: UISwitch) { value = v }
    }

    private var tintOn: Bool {
        defaults.object(forKey: StripKey.tintButtons)
            as? Bool ?? true
    }

    private func syncTintControls() {
        tintSwitches = tintSwitches.filter { $0.value != nil }
        for box in tintSwitches {
            box.value?.setOn(tintOn, animated: false)
        }
        wheelRender?()
    }

    /// 按钮取色 switch row, shown in both entry modes
    /// (the wheel button only exists in the long-press
    /// strip panel, which gesture mode cannot reach).
    private func makeTintRow() -> UIStackView {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.layoutMargins = UIEdgeInsets(
            top: 0, left: 0, bottom: 0, right: 6)
        row.isLayoutMarginsRelativeArrangement = true
        let label = UILabel()
        label.text = L10n.tintButtons
        label.font = .systemFont(ofSize: 14)
        label.setContentHuggingPriority(
            .defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(
            .defaultLow, for: .horizontal)
        row.addArrangedSubview(label)
        let toggle = UISwitch()
        toggle.isOn = tintOn
        tintSwitches.append(WeakSwitch(toggle))
        toggle.setContentHuggingPriority(
            .required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(
            .required, for: .horizontal)
        toggle.addAction(UIAction { [weak self, weak toggle] _ in
            guard let self, let toggle else { return }
            self.defaults.set(toggle.isOn,
                              forKey: StripKey.tintButtons)
            self.syncTintControls()
            CardSwitcher.restyleWindowBars()
        }, for: .valueChanged)
        row.addArrangedSubview(toggle)
        return row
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

        // Entry switch swaps the visible section in place
        // (no panel rebuild, which flickered); the refs are
        // filled in below once the sections exist.
        var stripSectionRef: UIStackView?
        var gestureSectionRef: UIStackView?
        var relayoutRef: (() -> Void)?
        let controls = makeSwitches(
            onEntry: { [weak self] index in
                guard let self else { return }
                EntryMode.current = EntryMode(
                    rawValue: index) ?? .strip
                SwipeUpTest.refresh(force: true)
                self.refresh()
                // Crossfade only the mode section; the
                // shared tint row above stays still. Fading
                // the outgoing section out first keeps its
                // switches/sliders from being stretched by
                // the height animation.
                let showStrip = EntryMode.current == .strip
                let outgoing = showStrip
                    ? gestureSectionRef : stripSectionRef
                let incoming = showStrip
                    ? stripSectionRef : gestureSectionRef
                UIView.animate(withDuration: 0.15, animations: {
                    outgoing?.alpha = 0
                }, completion: { _ in
                    outgoing?.isHidden = true
                    outgoing?.alpha = 1
                    incoming?.alpha = 0
                    incoming?.isHidden = false
                    UIView.animate(withDuration: 0.28) {
                        relayoutRef?()
                        incoming?.alpha = 1
                    }
                })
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
            let controlsHeight: CGFloat = 92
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
        // Tint row is shared by both modes: one instance
        // above the sections, so switching entry mode only
        // animates the row below it.
        stack.addArrangedSubview(makeTintRow())
        stack.addArrangedSubview(stripSection)
        stack.addArrangedSubview(gestureSection)
        stripSection.addArrangedSubview(
            makeAutoHideSection(relayout: {
                UIView.animate(withDuration: 0.28) {
                    relayout()
                }
            }))
        do {
            // 纯手势（极简）：屏蔽细条设置，仅留切回细条 + 自动优化（关闭时恢复默认）
            let tuneRow = UIStackView()
            tuneRow.axis = .horizontal
            tuneRow.alignment = .center
            tuneRow.spacing = 12
            tuneRow.layoutMargins = UIEdgeInsets(
                top: 0, left: 0, bottom: 0, right: 6)
            tuneRow.isLayoutMarginsRelativeArrangement = true
            let tuneLabel = UILabel()
            tuneLabel.text = L10n.isChinese
                ? "自动优化" : "Auto-optimize"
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

        let versionLabel = UILabel()
        versionLabel.font = .monospacedSystemFont(
            ofSize: 10, weight: .regular)
        versionLabel.textColor = .secondaryLabel
        versionLabel.text = "v0.10.1"
        versionLabel.textAlignment = .center
        stack.addArrangedSubview(versionLabel)

        stripSection.isHidden = EntryMode.current != .strip
        gestureSection.isHidden =
            EntryMode.current != .gesture
        stripSectionRef = stripSection
        gestureSectionRef = gestureSection
        relayoutRef = relayout
        relayout()
        panelWindow.rootViewController = vc
        panelWindow.isHidden = false
        panel = panelWindow
    }

    @objc private func tapped() {
        // Hidden strip: tap opens the cards directly,
        // no restore-first step. touchInteract also
        // clears the hidden state and restarts the
        // hide timer from now.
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
    /// below the glass card: entry mode and card style,
    /// as native segmented controls in one glass
    /// container (the build 37 appearance).
    private func makeSwitches(
        onEntry: @escaping (Int) -> Void,
        onStyle: @escaping (Int) -> Void
    ) -> UIView {
        func segmented(
            _ items: [String], selected: Int,
            onChange: @escaping (Int) -> Void
        ) -> UISegmentedControl {
            let control = UISegmentedControl(items: items)
            control.selectedSegmentIndex = selected
            control.setTitleTextAttributes(
                [.font: UIFont.systemFont(ofSize: 14)],
                for: .normal)
            control.setTitleTextAttributes(
                [.font: UIFont.systemFont(
                    ofSize: 14, weight: .semibold)],
                for: .selected)
            control.addAction(UIAction { [weak control] _ in
                guard let control else { return }
                onChange(control.selectedSegmentIndex)
            }, for: .valueChanged)
            control.heightAnchor.constraint(
                equalToConstant: 32).isActive = true
            return control
        }
        let entrySeg = segmented(
            [L10n.entryStrip, L10n.entryGesture],
            selected: EntryMode.current.rawValue,
            onChange: onEntry)
        let styleSeg = segmented(
            [L10n.cardStandard, L10n.cardStack],
            selected: CardStyle.current.rawValue,
            onChange: onStyle)
        let stack = UIStackView(
            arrangedSubviews: [entrySeg, styleSeg])
        stack.axis = .vertical
        stack.spacing = 8
        stack.distribution = .fillEqually
        let container = Self.makeGlass(radius: 24)
        container.contentView.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(
                equalTo: container.contentView.topAnchor,
                constant: 10),
            stack.bottomAnchor.constraint(
                equalTo: container.contentView.bottomAnchor,
                constant: -10),
            stack.leadingAnchor.constraint(
                equalTo: container.contentView.leadingAnchor,
                constant: 10),
            stack.trailingAnchor.constraint(
                equalTo: container.contentView.trailingAnchor,
                constant: -10),
        ])
        return container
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
