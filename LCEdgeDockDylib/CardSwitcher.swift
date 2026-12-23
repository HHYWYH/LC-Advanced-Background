import UIKit

// LC高级后台 — iOS-style card switcher for running multitask
// windows. Tap a card to switch, swipe it up (or tap ✕) to close
// that app, bottom glass bar for minimize-all / clear-all.

final class CardSwitcher: NSObject, UIScrollViewDelegate,
                          UIGestureRecognizerDelegate {
    static let shared = CardSwitcher()
    private(set) var isOpen = false

    private var window: UIWindow?
    private var manager: NSObject?
    private weak var rootViewController: UIViewController?
    private var scrollView: UIScrollView?
    private var headerIcon: UIImageView?
    private var headerLabel: UILabel?
    private var bottomBar: UIVisualEffectView?
    private var cards: [SwitcherCardView] = []
    private var entries: [RunningAppEntry] = []

    private override init() { super.init() }

    // MARK: - Presentation

    func show(manager: NSObject) {
        guard window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        self.manager = manager
        isOpen = true

        let window = UIWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level(
            rawValue: UIWindow.Level.alert.rawValue + 1)
        window.backgroundColor = .clear

        let viewController = SwitcherViewController()
        viewController.onLayout = { [weak self] bounds in
            self?.layout(bounds: bounds)
        }
        window.rootViewController = viewController
        rootViewController = viewController
        self.window = window

        // Fresh thumbnail of the frontmost app, captured at the
        // tap instant; cards first show the cached slot, then
        // refresh in place when the new capture lands.
        ThumbnailStore.requestCapture()
        buildUI(in: viewController.view)
        rebuildCards()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            [weak self] in
            guard let self, self.isOpen,
                  let scrollView = self.scrollView else { return }
            let offset = scrollView.contentOffset
            self.rebuildCards()
            scrollView.contentOffset = offset
            self.updateScrollEffects()
        }
        window.isHidden = false
        viewController.view.alpha = 0
        UIView.animate(withDuration: 0.25) {
            viewController.view.alpha = 1
        }
    }

    func dismiss() {
        guard let window else { return }
        isOpen = false
        UIView.animate(withDuration: 0.2, animations: {
            window.rootViewController?.view.alpha = 0
        }, completion: { _ in
            window.isHidden = true
            if self.window === window {
                self.window = nil
                self.cards = []
                self.entries = []
                self.scrollView = nil
            }
        })
    }

    private func buildUI(in root: UIView) {
        let blur = UIVisualEffectView(
            effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.frame = root.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addSubview(blur)
        blur.addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(backgroundTapped)))

        let headerIcon = UIImageView()
        headerIcon.contentMode = .scaleAspectFit
        headerIcon.layer.cornerRadius = 7
        headerIcon.layer.masksToBounds = true
        root.addSubview(headerIcon)
        self.headerIcon = headerIcon

        let headerLabel = UILabel()
        headerLabel.textColor = .white
        headerLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        root.addSubview(headerLabel)
        self.headerLabel = headerLabel

        let scrollView = UIScrollView()
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.decelerationRate = .fast
        scrollView.delegate = self
        scrollView.clipsToBounds = false
        root.addSubview(scrollView)
        self.scrollView = scrollView
        let scrollTap = UITapGestureRecognizer(
            target: self, action: #selector(backgroundTapped))
        scrollTap.delegate = self
        scrollView.addGestureRecognizer(scrollTap)

        // Bottom liquid-glass action bar: icon + label, thumb reach.
        let bar = Glass.makeView(cornerRadius: 32)
        root.addSubview(bar)
        bottomBar = bar
        let actions: [(String, String, UIColor, Selector)] = [
            ("arrow.down.right.and.arrow.up.left", "最小化", .white,
             #selector(minimizeAllTapped)),
            ("chevron.down", "收起", .white,
             #selector(backgroundTapped)),
            ("trash", "清理", .systemRed,
             #selector(clearAllTapped)),
        ]
        for (index, action) in actions.enumerated() {
            let button = UIButton(type: .system)
            button.tag = 200 + index
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: action.0)
            config.title = action.1
            config.imagePlacement = .top
            config.imagePadding = 2
            config.baseForegroundColor = action.2
            config.titleTextAttributesTransformer =
                UIConfigurationTextAttributesTransformer { attributes in
                    var attributes = attributes
                    attributes.font = .systemFont(
                        ofSize: 11, weight: .medium)
                    return attributes
                }
            button.configuration = config
            button.addTarget(self, action: action.3,
                             for: .touchUpInside)
            bar.contentView.addSubview(button)
        }
    }

    private func rebuildCards() {
        guard let scrollView else { return }
        cards.forEach { $0.removeFromSuperview() }
        entries = RunningApps.shared.liveEntries()
        cards = entries.map { entry in
            let card = SwitcherCardView(entry: entry)
            card.onTap = { [weak self] in self?.switchTo(entry) }
            card.onClose = { [weak self] in self?.close(entry) }
            scrollView.addSubview(card)
            return card
        }
        if let bounds = rootViewController?.view.bounds {
            layout(bounds: bounds)
        }
        updateScrollEffects()
    }

    private var cardSize: CGSize {
        guard let bounds = rootViewController?.view.bounds
        else { return CGSize(width: 280, height: 520) }
        let width = min(bounds.width * 0.70, 300)
        return CGSize(width: width,
                      height: min(bounds.height * 0.60, width * 1.95))
    }

    private func layout(bounds: CGRect) {
        guard let root = rootViewController?.view,
              let scrollView else { return }
        let size = cardSize
        let spacing: CGFloat = 16
        let sideInset = (bounds.width - size.width) / 2
        let scrollY = (bounds.height - size.height) / 2 - 24
        scrollView.frame = CGRect(
            x: 0, y: scrollY, width: bounds.width, height: size.height)
        for (index, card) in cards.enumerated() {
            card.frame = CGRect(
                x: sideInset + CGFloat(index) * (size.width + spacing),
                y: 0, width: size.width, height: size.height)
        }
        scrollView.contentSize = CGSize(
            width: sideInset * 2
                + CGFloat(cards.count) * size.width
                + CGFloat(max(cards.count - 1, 0)) * spacing,
            height: size.height)

        let headerY = scrollY - 52
        headerLabel?.sizeToFit()
        let labelWidth = headerLabel?.bounds.width ?? 0
        let headerWidth = 28 + 10 + labelWidth
        headerIcon?.frame = CGRect(
            x: (bounds.width - headerWidth) / 2, y: headerY,
            width: 28, height: 28)
        headerLabel?.frame = CGRect(
            x: (bounds.width - headerWidth) / 2 + 38, y: headerY,
            width: labelWidth, height: 28)

        let barWidth: CGFloat = 252
        let barHeight: CGFloat = 64
        bottomBar?.frame = CGRect(
            x: (bounds.width - barWidth) / 2,
            y: bounds.height - root.safeAreaInsets.bottom
                - barHeight - 14,
            width: barWidth, height: barHeight)
        for index in 0..<3 {
            bottomBar?.contentView.viewWithTag(200 + index)?.frame =
                CGRect(x: CGFloat(index) * barWidth / 3, y: 4,
                       width: barWidth / 3, height: barHeight - 8)
        }
    }

    // MARK: - Scroll effects (iOS switcher feel)

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateScrollEffects()
    }

    private func updateScrollEffects() {
        guard let scrollView, !cards.isEmpty else { return }
        let centerX = scrollView.contentOffset.x
            + scrollView.bounds.width / 2
        var nearestIndex = 0
        var nearestDistance = CGFloat.greatestFiniteMagnitude
        for (index, card) in cards.enumerated() {
            let distance = abs(card.center.x - centerX)
            let progress = min(distance / (card.frame.width + 16), 1)
            let scale = 1 - progress * 0.08
            card.innerView.transform = CGAffineTransform(
                scaleX: scale, y: scale)
            card.innerView.alpha = 1 - progress * 0.45
            if distance < nearestDistance {
                nearestDistance = distance
                nearestIndex = index
            }
        }
        if entries.indices.contains(nearestIndex) {
            let entry = entries[nearestIndex]
            if headerLabel?.text != entry.name {
                headerLabel?.text = entry.name
                headerIcon?.image = AppIconLoader.icon(
                    appName: entry.name)
                if let bounds = rootViewController?.view.bounds {
                    layout(bounds: bounds)
                }
            }
        }
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard let card = cards.first else { return }
        let stride = card.frame.width + 16
        let sideInset = (scrollView.bounds.width - card.frame.width) / 2
        let proposed = targetContentOffset.pointee.x + sideInset
        let index = max(0, min(cards.count - 1,
                               Int((proposed / stride).rounded())))
        targetContentOffset.pointee.x =
            CGFloat(index) * stride - sideInset
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch) -> Bool {
        touch.view === scrollView
    }

    // MARK: - Actions

    @objc private func backgroundTapped() {
        dismiss()
    }

    private func switchTo(_ entry: RunningAppEntry) {
        guard let view = entry.view else {
            RunningApps.shared.unregister(uuid: entry.uuid)
            rebuildCards()
            return
        }
        view.layer.removeAllAnimations()
        view.isHidden = false
        view.alpha = 1
        view.transform = .identity
        view.superview?.bringSubviewToFront(view)
        if let manager {
            EdgeDockAutoCollapse.collapse(manager)
        }
        dismiss()
    }

    private func close(_ entry: RunningAppEntry) {
        terminate(entry)
        RunningApps.shared.unregister(uuid: entry.uuid)
        if RunningApps.shared.liveEntries().isEmpty {
            dismiss()
        } else {
            rebuildCards()
        }
    }

    /// Terminate the guest via its window controller's official
    /// close path (same as the window bar's ✕ button).
    private func terminate(_ entry: RunningAppEntry) {
        guard let view = entry.view else { return }
        let delegateSelector = NSSelectorFromString("_viewDelegate")
        if view.responds(to: delegateSelector),
           let controller = view.perform(delegateSelector)?
               .takeUnretainedValue() as? NSObject {
            let closeSelector = NSSelectorFromString("closeWindow")
            if controller.responds(to: closeSelector) {
                _ = controller.perform(closeSelector)
                return
            }
        }
        if let manager {
            let selector = NSSelectorFromString("removeRunningApp:")
            if manager.responds(to: selector) {
                _ = manager.perform(selector, with: entry.uuid)
            }
        }
        view.removeFromSuperview()
    }

    @objc private func clearAllTapped() {
        let entries = RunningApps.shared.liveEntries()
        guard !entries.isEmpty, let rootViewController else { return }
        let alert = UIAlertController(
            title: "清理全部应用？",
            message: "将关闭 \(entries.count) 个运行中的多任务应用，未保存的状态会丢失。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(
            title: "全部关闭", style: .destructive) { [weak self] _ in
            guard let self else { return }
            for entry in entries {
                self.terminate(entry)
                RunningApps.shared.unregister(uuid: entry.uuid)
            }
            self.dismiss()
        })
        rootViewController.present(alert, animated: true)
    }

    @objc private func minimizeAllTapped() {
        if let manager {
            let selector = NSSelectorFromString(
                "minimizeAllWindowsWithExcept:")
            if manager.responds(to: selector) {
                _ = manager.perform(selector, with: nil)
            }
        }
        dismiss()
    }
}

private final class SwitcherViewController: UIViewController {
    var onLayout: ((CGRect) -> Void)?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?(view.bounds)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        .all
    }
}

// MARK: - Card

final class SwitcherCardView: UIView, UIGestureRecognizerDelegate {
    var onTap: (() -> Void)?
    var onClose: (() -> Void)?
    let innerView = UIView()

    private let entry: RunningAppEntry
    private let faceImageView = UIImageView()
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private let gradientLayer = CAGradientLayer()

    init(entry: RunningAppEntry) {
        self.entry = entry
        super.init(frame: .zero)
        innerView.layer.cornerRadius = 28
        innerView.layer.masksToBounds = true
        innerView.backgroundColor = UIColor(white: 0.14, alpha: 1)
        innerView.layer.borderWidth = 0.5
        innerView.layer.borderColor = UIColor.white
            .withAlphaComponent(0.18).cgColor
        addSubview(innerView)

        gradientLayer.colors = [
            UIColor(white: 0.22, alpha: 1).cgColor,
            UIColor(white: 0.08, alpha: 1).cgColor,
        ]
        innerView.layer.addSublayer(gradientLayer)

        faceImageView.contentMode = .scaleAspectFill
        faceImageView.clipsToBounds = true
        innerView.addSubview(faceImageView)

        iconView.contentMode = .scaleAspectFit
        iconView.layer.cornerRadius = 22
        iconView.layer.masksToBounds = true
        innerView.addSubview(iconView)

        nameLabel.text = entry.name
        nameLabel.textColor = .white
        nameLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        nameLabel.textAlignment = .center
        innerView.addSubview(nameLabel)

        if let thumbnail = ThumbnailStore.image(uuid: entry.uuid) {
            faceImageView.image = thumbnail
            iconView.isHidden = true
            nameLabel.isHidden = true
        } else {
            faceImageView.isHidden = true
            iconView.image = AppIconLoader.icon(appName: entry.name)
        }

        closeButton.setImage(
            UIImage(systemName: "xmark",
                    withConfiguration: UIImage.SymbolConfiguration(
                        pointSize: 12, weight: .bold)),
            for: .normal)
        closeButton.tintColor = .white
        closeButton.backgroundColor = UIColor.black
            .withAlphaComponent(0.45)
        closeButton.layer.cornerRadius = 15
        closeButton.addTarget(
            self, action: #selector(closeTapped), for: .touchUpInside)
        innerView.addSubview(closeButton)

        addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(cardTapped)))
        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(cardPanned(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        innerView.frame = bounds
        gradientLayer.frame = bounds
        faceImageView.frame = bounds
        let iconSize: CGFloat = 96
        iconView.frame = CGRect(
            x: (bounds.width - iconSize) / 2,
            y: bounds.height / 2 - iconSize / 2 - 24,
            width: iconSize, height: iconSize)
        nameLabel.frame = CGRect(
            x: 16, y: iconView.frame.maxY + 16,
            width: bounds.width - 32, height: 24)
        closeButton.frame = CGRect(
            x: bounds.width - 42, y: 12, width: 30, height: 30)
    }

    @objc private func cardTapped() { onTap?() }
    @objc private func closeTapped() { animateOutAndClose() }

    @objc private func cardPanned(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: superview)
        switch gesture.state {
        case .changed:
            let dy = min(translation.y, 40)
            transform = CGAffineTransform(translationX: 0, y: dy)
            alpha = max(0.35, 1 + dy / 320)
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: superview).y
            if translation.y < -110 || velocity < -700 {
                animateOutAndClose()
            } else {
                UIView.animate(
                    withDuration: 0.3, delay: 0,
                    usingSpringWithDamping: 0.85,
                    initialSpringVelocity: 0) {
                    self.transform = .identity
                    self.alpha = 1
                }
            }
        default:
            break
        }
    }

    private func animateOutAndClose() {
        UIView.animate(withDuration: 0.25, animations: {
            self.transform = CGAffineTransform(
                translationX: 0, y: -self.bounds.height)
            self.alpha = 0
        }, completion: { _ in
            self.onClose?()
        })
    }

    override func gestureRecognizerShouldBegin(
        _ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer
        else { return true }
        let velocity = pan.velocity(in: superview)
        // Vertical drags belong to the card; horizontal to scrolling.
        return abs(velocity.y) > abs(velocity.x)
    }
}

// MARK: - Edge strip entry (our own control, not the dock's)

/// Transparent liquid-glass rounded strip docked to a screen
/// edge; tap opens the card switcher, drag moves it between
/// edges. The official dock is kept collapsed and hidden so only
/// this entry shows.
final class FloatingOrb: NSObject {
    static let shared = FloatingOrb()

    private var window: UIWindow?
    private var badgeLabel: UILabel?
    private var timer: Timer?
    private weak var manager: NSObject?
    private let defaults = UserDefaults.standard
    private let sideKey = "LCAdvancedBackground.stripOnRight"
    private let yKey = "LCAdvancedBackground.stripYRatio"

    private override init() { super.init() }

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

    private func refresh() {
        guard let manager else { return }
        // Keep the official dock collapsed and out of sight; the
        // strip replaces it as the entry point.
        if (manager.value(forKey: "isCollapsed") as? Bool) == false {
            manager.setValue(true, forKey: "isCollapsed")
            EdgeDockAutoCollapse.notify(manager)
        }
        Self.dockView(of: manager)?.isHidden = true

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
        badgeLabel?.text = "\(entries.count)"
        positionWindow(in: scene)
        window?.isHidden = false
    }

    private func buildWindow(scene: UIWindowScene) {
        let strip = UIWindow(windowScene: scene)
        strip.windowLevel = .alert
        strip.backgroundColor = .clear
        let viewController = UIViewController()
        viewController.view.backgroundColor = .clear

        // Visible glass strip; the window is wider than the strip
        // so the tap target stays comfortable.
        let glass = Glass.makeView(cornerRadius: 6)
        glass.frame = CGRect(x: 9, y: 0, width: 12, height: 96)
        viewController.view.addSubview(glass)

        let badge = UILabel()
        badge.textColor = .white
        badge.font = .systemFont(ofSize: 10, weight: .bold)
        badge.textAlignment = .center
        badge.backgroundColor = .systemBlue
        badge.layer.cornerRadius = 8
        badge.layer.masksToBounds = true
        badge.frame = CGRect(x: 7, y: -6, width: 16, height: 16)
        viewController.view.addSubview(badge)
        badgeLabel = badge

        let button = UIButton(type: .custom)
        button.frame = CGRect(x: 0, y: 0, width: 30, height: 96)
        button.addTarget(self, action: #selector(tapped),
                         for: .touchUpInside)
        button.addGestureRecognizer(UIPanGestureRecognizer(
            target: self, action: #selector(panned(_:))))
        viewController.view.addSubview(button)

        strip.rootViewController = viewController
        window = strip
    }

    private func positionWindow(in scene: UIWindowScene) {
        guard let window else { return }
        let screen = scene.coordinateSpace.bounds
        let onRight = defaults.object(forKey: sideKey) as? Bool ?? true
        let yRatio = defaults.object(forKey: yKey) as? Double ?? 0.55
        let x = onRight ? screen.width - 30 : 0
        let y = min(max(screen.height * CGFloat(yRatio) - 48, 80),
                    screen.height - 180)
        window.frame = CGRect(x: x, y: y, width: 30, height: 96)
    }

    @objc private func tapped() {
        guard let manager else { return }
        window?.isHidden = true
        CardSwitcher.shared.show(manager: manager)
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard let window else { return }
        let translation = gesture.translation(in: nil)
        switch gesture.state {
        case .changed:
            window.center = CGPoint(
                x: window.center.x + translation.x,
                y: window.center.y + translation.y)
            gesture.setTranslation(.zero, in: nil)
        case .ended, .cancelled:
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
