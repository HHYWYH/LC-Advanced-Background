import UIKit

/// System-language localization: Chinese when the preferred
/// language is Chinese, English otherwise.
enum L10n {
    private static var isChinese: Bool {
        Locale.preferredLanguages.first?
            .hasPrefix("zh") ?? false
    }
    static var minimize: String { isChinese ? "收起" : "Minimize" }
    static var clear: String { isChinese ? "清理" : "Clear" }
    static var back: String { isChinese ? "返回" : "Back" }
    static var clearAllTitle: String {
        isChinese ? "清理全部应用？" : "Close all apps?"
    }
    static func clearAllMessage(count: Int) -> String {
        isChinese
            ? "将关闭 \(count) 个运行中的多任务应用，未保存的状态会丢失。"
            : "This closes \(count) running multitask apps. "
                + "Unsaved state will be lost."
    }
    static var cancel: String { isChinese ? "取消" : "Cancel" }
    static var closeAll: String {
        isChinese ? "全部关闭" : "Close All"
    }
    static var width: String { isChinese ? "宽度" : "Width" }
    static var height: String { isChinese ? "高度" : "Height" }
    static var opacity: String {
        isChinese ? "透明度" : "Opacity"
    }
    static var presetSquare: String {
        isChinese ? "方块" : "Square"
    }
    static var presetCircle: String {
        isChinese ? "圆形" : "Circle"
    }
    static var presetBar: String { isChinese ? "长条" : "Bar" }
    static var cornerRadius: String {
        isChinese ? "圆角" : "Corner Radius"
    }
}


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

        // Fresh thumbnail of the topmost visible app only,
        // captured at the tap instant; cards first show the
        // cached slot, then refresh in place when the new
        // capture lands. All minimized: no capture, old images.
        func zOrder(_ entry: RunningAppEntry) -> Int {
            guard let view = entry.view, !view.isHidden,
                  view.alpha > 0.01, view.window != nil
            else { return -1 }
            return view.superview?.subviews
                .firstIndex(of: view) ?? -1
        }
        if let front = RunningApps.shared.liveEntries()
            .max(by: { zOrder($0) < zOrder($1) }),
           zOrder(front) >= 0 {
            ThumbnailStore.requestCapture(uuid: front.uuid)
        }
        buildUI(in: viewController.view)
        rebuildCards()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            [weak self] in
            guard let self, self.isOpen else { return }
            self.cards.forEach { $0.reloadThumbnail() }
        }
        window.isHidden = false
        viewController.view.alpha = 0
        UIView.animate(withDuration: 0.25) {
            viewController.view.alpha = 1
        }
    }

    func dismiss(animated: Bool = true) {
        guard let window else { return }
        isOpen = false
        let finish = {
            window.isHidden = true
            if self.window === window {
                self.window = nil
                self.cards = []
                self.entries = []
                self.scrollView = nil
            }
        }
        guard animated else {
            finish()
            return
        }
        UIView.animate(withDuration: 0.2, animations: {
            window.rootViewController?.view.alpha = 0
        }, completion: { _ in finish() })
    }

    private func buildUI(in root: UIView) {
        let blur = UIVisualEffectView(
            effect: UIBlurEffect(style: .systemUltraThinMaterial))
        blur.frame = root.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addSubview(blur)
        blur.addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(backgroundTapped)))
        let dim = UIView()
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.12)
        dim.frame = root.bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.isUserInteractionEnabled = false
        root.addSubview(dim)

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

        // Bottom actions: three independent liquid-glass buttons
        // (minimize / clear / collapse), thumb reach.
        let actions: [(String, String, UIColor, Selector)] = [
            ("chevron.down", L10n.minimize, .systemBlue,
             #selector(minimizeAllTapped)),
            ("trash", L10n.clear, .systemRed,
             #selector(clearAllTapped)),
            ("arrow.uturn.backward", L10n.back, .systemGreen,
             #selector(backgroundTapped)),
        ]
        for (index, action) in actions.enumerated() {
            let button = UIButton(type: .system)
            button.tag = 200 + index
            var config: UIButton.Configuration
            if #available(iOS 26.0, *) { config = .glass() }
            else { config = .gray() }
            config.cornerStyle = .capsule
            config.image = UIImage(systemName: action.0)?
                .withTintColor(action.2,
                               renderingMode: .alwaysOriginal)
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
            root.addSubview(button)
        }
    }

    private func rebuildCards() {
        guard let scrollView else { return }
        let savedOffset = scrollView.contentOffset
        cards.forEach { $0.removeFromSuperview() }
        entries = RunningApps.shared.liveEntries()
        // No host-side snapshot: entry.view snapshots as the
        // collapsed dock chrome (white + chevron), not the guest
        // scene. Thumbnails come from guest/system sources only;
        // otherwise the card falls back to the app icon.
        cards = entries.map { entry in
            let card = SwitcherCardView(entry: entry)
            card.onTap = { [weak self] in self?.switchTo(entry) }
            card.onClose = { [weak self] in self?.close(entry) }
            card.onPanEnded = { [weak self] in
                self?.updateScrollEffects()
            }
            scrollView.addSubview(card)
            return card
        }
        if let bounds = rootViewController?.view.bounds {
            layout(bounds: bounds)
        }
        // Keep the browsing position across rebuilds (thumbnail
        // refresh, closing a card), clamped so closing the last
        // card cannot leave the switcher scrolled past the end.
        let maxOffsetX = max(
            scrollView.contentSize.width - scrollView.bounds.width, 0)
        scrollView.contentOffset = CGPoint(
            x: min(max(savedOffset.x, 0), maxOffsetX), y: 0)
        updateScrollEffects()
    }

    private var cardSize: CGSize {
        guard let bounds = rootViewController?.view.bounds
        else { return CGSize(width: 280, height: 520) }
        let ratio = bounds.height / max(bounds.width, 1)
        let h = min(bounds.height * 0.6,
                    bounds.width * 0.7 * ratio)
        return CGSize(width: h / ratio, height: h)
    }


    private func layout(bounds: CGRect) {
        guard let root = rootViewController?.view,
              let scrollView else { return }
        let size = cardSize
        // Stacked like the iOS switcher: cards overlap, the
        // centered one sits exactly in the middle on top.
        let stride = size.width * 0.80
        let sideInset = (bounds.width - size.width) / 2
        let scrollY = (bounds.height - size.height) / 2 - 24
        scrollView.frame = CGRect(
            x: 0, y: scrollY, width: bounds.width, height: size.height)
        for (index, card) in cards.enumerated() {
            card.frame = CGRect(
                x: sideInset + CGFloat(index) * stride,
                y: 0, width: size.width, height: size.height)
        }
        scrollView.contentSize = CGSize(
            width: sideInset * 2 + size.width
                + CGFloat(max(cards.count - 1, 0)) * stride,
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

        let buttonWidth: CGFloat = 88
        let buttonHeight: CGFloat = 56
        let gap: CGFloat = 14
        let totalWidth = buttonWidth * 3 + gap * 2
        let barY = bounds.height - root.safeAreaInsets.bottom
            - buttonHeight - 14
        for index in 0..<3 {
            let x = (bounds.width - totalWidth) / 2
                + CGFloat(index) * (buttonWidth + gap)
            root.viewWithTag(200 + index)?.frame = CGRect(
                x: x, y: barY, width: buttonWidth, height: buttonHeight)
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
            let progress = min(distance / (card.frame.width * 0.80), 1)
            let scale = 1 - progress * 0.04
            card.transform = CGAffineTransform(
                scaleX: scale, y: scale)
            card.alpha = 1
            card.layer.zPosition = 100 - progress * 10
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
        // Card i is centered exactly at contentOffset i*stride
        // (sideInset positions the first card in the middle).
        let stride = card.frame.width * 0.80
        let index = max(0, min(cards.count - 1,
            Int((targetContentOffset.pointee.x / stride).rounded())))
        targetContentOffset.pointee.x = CGFloat(index) * stride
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
        RunningApps.shared.promote(uuid: entry.uuid)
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
                // Our closes skip the upstream CurlUp exit
                // entirely: register our own finish work before
                // closeWindow (the exit callback is synchronous
                // when the process is already dead), and the
                // hook runs it instead of the original.
                let manager = self.manager
                let uuid = entry.uuid
                CloseHook.pending[ObjectIdentifier(controller)] = {
                    _ = manager?.perform(
                        NSSelectorFromString("removeRunningApp:"),
                        with: uuid)
                    view.removeFromSuperview()
                }
                view.isHidden = true
                _ = controller.perform(closeSelector)
                ThumbnailStore.delete(uuid: entry.uuid)
                SwitcherCardView.snapshots[entry.uuid] = nil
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
            title: L10n.clearAllTitle,
            message: L10n.clearAllMessage(count: entries.count),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.cancel, style: .cancel))
        alert.addAction(UIAlertAction(
            title: L10n.closeAll, style: .destructive) { [weak self] _ in
            guard let self else { return }
            // iOS-style clear: every card slides straight up and
            // fades out (staggered), then the switcher leaves
            // without its own fade. No page-flip animation.
            self.scrollView?.isUserInteractionEnabled = false
            let cards = self.cards
            for (index, card) in cards.enumerated() {
                UIView.animate(
                    withDuration: 0.3,
                    delay: Double(index) * 0.05,
                    options: [.curveEaseIn]) {
                    card.animateUpAndOut()
                }
            }
            let total = 0.3 + Double(max(cards.count - 1, 0)) * 0.05
            DispatchQueue.main.asyncAfter(deadline: .now() + total) {
                for entry in entries {
                    self.terminate(entry)
                    RunningApps.shared.unregister(uuid: entry.uuid)
                }
                self.dismiss(animated: false)
            }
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
    var onPanEnded: (() -> Void)?
    let innerView = UIView()

    private let entry: RunningAppEntry
    private let faceImageView = UIImageView()
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    static var snapshots: [String: UIView] = [:]
    private var snapshot: UIView?
    private let gradientLayer = CAGradientLayer()

    init(entry: RunningAppEntry) {
        self.entry = entry
        super.init(frame: .zero)
        innerView.layer.cornerRadius = 28
        innerView.layer.masksToBounds = true
        innerView.backgroundColor = UIColor(white: 0.14, alpha: 1)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.45
        layer.shadowRadius = 24
        layer.shadowOffset = CGSize(width: 0, height: 10)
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

        faceImageView.isHidden = true
        iconView.image = AppIconLoader.icon(appName: entry.name)


        // Host preview fallback: snapshotView may carry the
        // remote scene; minimized windows reuse the last frame.
        if faceImageView.isHidden {
            if let v = entry.view, !v.isHidden,
               let s = v.snapshotView(afterScreenUpdates: false) {
                Self.snapshots[entry.uuid] = s
            }
            if let s = Self.snapshots[entry.uuid] {
                snapshot = s
                s.isUserInteractionEnabled = false
                innerView.addSubview(s)
                iconView.isHidden = true
                nameLabel.isHidden = true
            }
        }

        reloadThumbnail()
        addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(cardTapped)))
        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(cardPanned(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func reloadThumbnail() {
        let uuid = entry.uuid
        DispatchQueue.global(qos: .userInitiated).async {
            [weak self] in
            guard let raw = ThumbnailStore.image(uuid: uuid)
            else { return }
            let image = raw.preparingForDisplay() ?? raw
            DispatchQueue.main.async {
                guard let self else { return }
                self.faceImageView.image = image
                self.faceImageView.isHidden = false
                self.iconView.isHidden = true
                self.nameLabel.isHidden = true
                self.snapshot?.removeFromSuperview()
                self.snapshot = nil
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        innerView.frame = bounds
        gradientLayer.frame = bounds
        faceImageView.frame = bounds
        snapshot?.frame = innerView.bounds
        let iconSize: CGFloat = 96
        iconView.frame = CGRect(
            x: (bounds.width - iconSize) / 2,
            y: bounds.height / 2 - iconSize / 2 - 24,
            width: iconSize, height: iconSize)
        nameLabel.frame = CGRect(
            x: 16, y: iconView.frame.maxY + 16,
            width: bounds.width - 32, height: 24)
    }

    @objc private func cardTapped() { onTap?() }

    /// Scale the scroll effects gave this card, captured when a
    /// vertical drag starts so dragging up does not snap the
    /// card back to full size.
    private var panBaseScale: CGFloat = 1

    @objc private func cardPanned(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: superview)
        switch gesture.state {
        case .began:
            panBaseScale = transform.a
        case .changed:
            let dy = min(translation.y, 40)
            transform = CGAffineTransform(
                a: panBaseScale, b: 0, c: 0, d: panBaseScale,
                tx: 0, ty: dy)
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
                    self.transform = CGAffineTransform(
                        scaleX: self.panBaseScale,
                        y: self.panBaseScale)
                    self.alpha = 1
                } completion: { _ in
                    self.onPanEnded?()
                }
            }
        default:
            break
        }
    }

    /// Straight up and gone, iOS-switcher style: no flip, a
    /// slight shrink as it leaves. Shared by swipe-up close,
    /// the ✕ button and clear-all.
    func animateUpAndOut() {
        let scale = transform.a * 0.92
        transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: transform.tx, ty: -bounds.height)
        alpha = 0
    }

    private func animateOutAndClose() {
        UIView.animate(withDuration: 0.25, animations: {
            self.animateUpAndOut()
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
    private var stripW: CGFloat { pref("LCAB.stripW", 20) }
    private var stripH: CGFloat { pref("LCAB.stripH", 96) }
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
        let alpha = pref("LCAB.stripAlpha", 1)
        glass?.alpha = min(alpha, 1)
        // Above 1 the slider adds tint instead, so the strip
        // can get more opaque than plain glass.
        glass?.contentView.backgroundColor = UIColor.label
            .withAlphaComponent(max(alpha - 1, 0) * 0.5)
        glass?.clipsToBounds = true
        glass?.layer.cornerRadius = pref("LCAB.stripRadius", 10)
        if #available(iOS 26.0, *) {
            glass?.cornerConfiguration = .corners(
                radius: .fixed(pref("LCAB.stripRadius", 10)))
        }
        button?.frame = window.bounds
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
                self?.panel?.isHidden = true
                self?.panel = nil
            })
        bg.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bg.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        vc.view.addSubview(bg)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.distribution = .fill
        let rows: [(String, String, Double, Float, Float)] = [
            (L10n.width, "LCAB.stripW", 20, 8, 48),
            (L10n.height, "LCAB.stripH", 96, 56, 180),
            (L10n.opacity, "LCAB.stripAlpha", 1, 0.2, 1.8),
            (L10n.cornerRadius, "LCAB.stripRadius", 10, 0, 24),
        ]
        for (title, key, def, lo, hi) in rows {
            let label = UILabel()
            label.text = title
            label.font = .systemFont(ofSize: 15)
            label.setContentCompressionResistancePriority(
                .required, for: .vertical)
            label.heightAnchor.constraint(
                equalToConstant: 20).isActive = true
            let slider = UISlider()
            slider.minimumValue = lo
            slider.maximumValue = hi
            slider.value = Float(pref(key, def))
            slider.addAction(UIAction { [weak self, weak slider] _ in
                guard let self, let slider else { return }
                self.defaults.set(Double(slider.value), forKey: key)
                self.positionWindow(in: scene)
                self.applyStyle()
            }, for: .valueChanged)
            stack.addArrangedSubview(label)
            stack.addArrangedSubview(slider)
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
                self.defaults.set(w, forKey: "LCAB.stripW")
                self.defaults.set(h, forKey: "LCAB.stripH")
                self.defaults.set(radius,
                                  forKey: "LCAB.stripRadius")
                self.positionWindow(in: scene)
                self.applyStyle()
                self.panel?.isHidden = true
                self.panel = nil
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
        stack.addArrangedSubview(presetRow)

        let card = Self.makeGlass(radius: 24)
        let size = vc.view.bounds.size
        card.frame = CGRect(x: (size.width - 280) / 2,
                            y: (size.height - 340) / 2,
                            width: 280, height: 340)
        card.autoresizingMask = [.flexibleTopMargin,
                                 .flexibleBottomMargin,
                                 .flexibleLeftMargin,
                                 .flexibleRightMargin]
        stack.frame = card.bounds.insetBy(dx: 20, dy: 20)
        card.contentView.addSubview(stack)
        vc.view.addSubview(card)
        panelWindow.rootViewController = vc
        panelWindow.isHidden = false
        panel = panelWindow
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
