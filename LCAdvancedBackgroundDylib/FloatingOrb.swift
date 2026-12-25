import UIKit

/// UserDefaults keys for the strip appearance settings.
enum StripKey {
    static let width = "LCAB.stripW"
    static let height = "LCAB.stripH"
    static let alpha = "LCAB.stripAlpha"
    static let radius = "LCAB.stripRadius"
    static let tintButtons = "LCAB.tintButtons"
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
    private let sideKey = "LCAdvancedBackground.stripOnRight"
    private let yKey = "LCAdvancedBackground.stripYRatio"

    private override init() { super.init() }
    private func pref(_ key: String, _ def: Double) -> CGFloat {
        CGFloat(defaults.object(forKey: key) as? Double ?? def)
    }
    private var stripW: CGFloat { pref(StripKey.width, 20) }
    private var stripH: CGFloat { pref(StripKey.height, 96) }
    private var hitW: CGFloat { max(34, stripW + 14) }

    func start(manager: NSObject) {
        self.manager = manager
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: true) {
            [weak self] _ in self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    private weak var cachedDock: UIView?

    private func refresh() {
        guard let manager else { return }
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
        RunningApps.shared.liveEntries()
            .forEach(CardSwitcher.syncWindowBar)

        let entries = RunningApps.shared.liveEntries()
        guard !entries.isEmpty, !CardSwitcher.shared.isOpen,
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
        if !isDragging {
            positionWindow(in: scene)
        }
        window?.isHidden = false
    }

    private func buildWindow(scene: UIWindowScene) {
        let strip = UIWindow(windowScene: scene)
        strip.windowLevel = .alert
        strip.backgroundColor = .clear
        let viewController = UIViewController()
        viewController.view.backgroundColor = .clear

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
        let onRight = defaults.object(forKey: sideKey) as? Bool ?? true
        let yRatio = defaults.object(forKey: yKey) as? Double ?? 0.55
        let x = onRight ? screen.width - hitW : 0
        let y = min(max(screen.height * CGFloat(yRatio)
                            - stripH / 2, 80),
                    screen.height - stripH - 84)
        let frame = CGRect(x: x, y: y,
                           width: hitW, height: stripH)
        guard frame != lastFrame else { return }
        lastFrame = frame
        window.frame = frame
        applyStyle()
    }


    private func applyStyle() {
        guard let window else { return }
        glass?.frame = CGRect(x: (hitW - stripW) / 2, y: 0,
                              width: stripW, height: stripH)
        let alpha = pref(StripKey.alpha, 1)
        glass?.alpha = min(alpha, 1)
        // Above 1 the slider adds tint instead, so the strip
        // can get more opaque than plain glass.
        glass?.contentView.backgroundColor = UIColor.label
            .withAlphaComponent(max(alpha - 1, 0) * 0.5)
        glass?.clipsToBounds = true
        glass?.layer.cornerRadius = pref(StripKey.radius, 10)
        if #available(iOS 26.0, *) {
            glass?.cornerConfiguration = .corners(
                radius: .fixed(pref(StripKey.radius, 10)))
        }
        button?.frame = window.bounds
    }

    private func closePanel() {
        panel?.isHidden = true
        panel = nil
    }

    @objc private func longPressed(
        _ gesture: UILongPressGestureRecognizer) {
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
        bg.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bg.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        vc.view.addSubview(bg)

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


        let card = Self.makeGlass(radius: 24)
        let size = vc.view.bounds.size
        let fit = stack.systemLayoutSizeFitting(
            CGSize(width: 240,
                   height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)
        card.frame = CGRect(x: (size.width - 280) / 2,
                            y: (size.height - fit.height - 28) / 2,
                            width: 280, height: fit.height + 28)
        card.autoresizingMask = [.flexibleTopMargin,
                                 .flexibleBottomMargin,
                                 .flexibleLeftMargin,
                                 .flexibleRightMargin]
        stack.frame = card.bounds.insetBy(dx: 20, dy: 14)
        card.contentView.addSubview(stack)
        vc.view.addSubview(card)
        panelWindow.rootViewController = vc
        panelWindow.isHidden = false
        panel = panelWindow
    }

    @objc private func tapped() {
        // While the settings panel is open, tapping the strip
        // closes it instead of opening the switcher.
        if panel != nil {
            closePanel()
            return
        }
        guard let manager else { return }
        window?.isHidden = true
        CardSwitcher.shared.show(manager: manager)
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard panel == nil, let window else { return }
        let translation = gesture.translation(in: nil)
        switch gesture.state {
        case .began:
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
            defaults.set(onRight, forKey: sideKey)
            defaults.set(Double(window.center.y / screen.height),
                         forKey: yKey)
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
