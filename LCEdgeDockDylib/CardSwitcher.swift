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

        let debug = UILabel()
        debug.numberOfLines = 4
        debug.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        debug.textColor = UIColor.white.withAlphaComponent(0.85)
        debug.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        debug.layer.cornerRadius = 8
        debug.layer.masksToBounds = true
        debug.tag = 400
        root.addSubview(debug)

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
            ("chevron.down", "收起", .white,
             #selector(minimizeAllTapped)),
            ("trash", "清理", .systemRed,
             #selector(clearAllTapped)),
            ("arrow.uturn.backward", "返回", .white,
             #selector(backgroundTapped)),
        ]
        for (index, action) in actions.enumerated() {
            // Pure transparent: no glass plate, icon+label only.
            let glass = UIView()
            glass.backgroundColor = .clear
            glass.tag = 300 + index
            root.addSubview(glass)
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
            glass.addSubview(button)
        }
    }

    private func rebuildCards() {
        guard let scrollView else { return }
        let savedOffset = scrollView.contentOffset
        cards.forEach { $0.removeFromSuperview() }
        entries = RunningApps.shared.liveEntries()
        // Host-side snapshot attempt: if the decorated window
        // view snapshots non-blank, it is the freshest possible
        // thumbnail and needs no guest cooperation.
        for entry in entries {
            guard let view = entry.view, view.bounds.width > 0,
                  let snapshot = view.snapshotView(
                      afterScreenUpdates: false) else { continue }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 360 / view.bounds.width
            let renderer = UIGraphicsImageRenderer(
                bounds: view.bounds, format: format)
            let image = renderer.image { _ in
                snapshot.drawHierarchy(in: view.bounds,
                                       afterScreenUpdates: false)
            }
            if !ThumbnailCapture.isUniformImage(image) {
                ThumbnailStore.save(image, uuid: entry.uuid)
            } else if let layerImage = Self.layerContentsImage(
                in: view) {
                ThumbnailStore.save(layerImage, uuid: entry.uuid)
            }
        }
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
        updateDiagnostics()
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
        let width = min(bounds.width * 0.70, 300)
        return CGSize(width: width,
                      height: min(bounds.height * 0.60, width * 1.95))
    }

    /// The guest scene is composited from a remote layer; its
    /// contents may be an IOSurface/CGImage we can lift directly
    /// even when drawHierarchy comes back blank.
    private static func layerContentsImage(
        in view: UIView) -> UIImage? {
        var best: UIImage?
        var bestArea: CGFloat = 0
        func walk(_ layer: CALayer) {
            if let contents = layer.contents {
                let image: UIImage?
                if CFGetTypeID(contents as CFTypeRef)
                    == CGImage.typeID {
                    image = UIImage(cgImage: contents as! CGImage)
                } else {
                    image = nil
                }
                if let image,
                   layer.bounds.width > view.bounds.width * 0.7,
                   image.size.width >= 200,
                   !ThumbnailCapture.isUniformImage(image) {
                    let area = image.size.width * image.size.height
                    if area > bestArea {
                        bestArea = area
                        best = image
                    }
                }
            }
            layer.sublayers?.forEach(walk)
        }
        walk(view.layer)
        return best
    }

    private func updateDiagnostics() {
        guard let root = rootViewController?.view,
              let debug = root.viewWithTag(400) as? UILabel
        else { return }
        var lines = ["诊断 build21 · 运行 \(entries.count)"]
        for entry in entries {
            let thumb = ThumbnailStore.image(uuid: entry.uuid)
            let snapshots = ThumbnailStore
                .systemSnapshotCandidates(uuid: entry.uuid).count
            lines.append(
                "\(entry.name): 缩略图\(thumb == nil ? "无" : "有")"
                + " 系统快照文件\(snapshots)"
                + " 窗口\(entry.view == nil ? "无" : "有")")
            if let status = ThumbnailStore.status(uuid: entry.uuid) {
                lines.append("  guest: \(status)")
            } else {
                lines.append("  guest: 无状态文件(未注入/未捕获)")
            }
        }
        debug.text = lines.joined(separator: "\n")
        debug.frame = CGRect(
            x: 12, y: root.safeAreaInsets.top + 6,
            width: root.bounds.width - 24, height: 92)
        root.bringSubviewToFront(debug)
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
            root.viewWithTag(300 + index)?.frame = CGRect(
                x: x, y: barY, width: buttonWidth, height: buttonHeight)
            root.viewWithTag(200 + index)?.frame = CGRect(
                x: 0, y: 0, width: buttonWidth, height: buttonHeight)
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
    private var coverWindow: UIWindow?

    private func showCover() {
        guard coverWindow == nil,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert - 1
        cover.backgroundColor = .black
        cover.rootViewController = UIViewController()
        cover.isHidden = false
        coverWindow = cover
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            [weak self] in
            self?.coverWindow?.isHidden = true
            self?.coverWindow = nil
        }
    }

    private func terminate(_ entry: RunningAppEntry) {
        guard let view = entry.view else { return }
        let delegateSelector = NSSelectorFromString("_viewDelegate")
        if view.responds(to: delegateSelector),
           let controller = view.perform(delegateSelector)?
               .takeUnretainedValue() as? NSObject {
            let closeSelector = NSSelectorFromString("closeWindow")
            if controller.responds(to: closeSelector) {
                // Official exit runs a CurlUp transition on the
                // decorated window view. Detach that view (and
                // the scene view) first so there is nothing on
                // screen to curl, and disable implicit actions.
                // Never detach the decorated view: build 17/18
                // did, and cleaned apps could not relaunch until
                // LiveContainer restarted (official cleanup
                // expects the view in its hierarchy). Alpha 0
                // keeps cleanup intact; the curl then animates
                // an invisible view.
                // Detach for the clean no-curl effect, then do
                // the registry cleanup ourselves: detaching
                // alone left the app un-relaunchable because
                // the manager kept its running entry.
                let superview = view.superview
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if let vc = controller as? UIViewController {
                    vc.view.alpha = 0
                    vc.view.removeFromSuperview()
                }
                view.alpha = 0
                view.removeFromSuperview()
                CATransaction.commit()
                _ = controller.perform(closeSelector)
                if let manager {
                    let sel = NSSelectorFromString(
                        "removeRunningApp:")
                    if manager.responds(to: sel) {
                        _ = manager.perform(sel, with: entry.uuid)
                    }
                }
                // Put the (now terminated) view back hidden so
                // any later official cleanup finds its hierarchy.
                if let superview {
                    view.isHidden = true
                    superview.addSubview(view)
                }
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
    private let closeButton = UIButton(type: .system)
    private let gradientLayer = CAGradientLayer()

    init(entry: RunningAppEntry) {
        self.entry = entry
        super.init(frame: .zero)
        innerView.layer.cornerRadius = 28
        innerView.layer.masksToBounds = true
        innerView.backgroundColor = UIColor(white: 0.14, alpha: 1)
        innerView.layer.borderWidth = 0.8
        innerView.layer.borderColor = UIColor.white
            .withAlphaComponent(0.25).cgColor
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
        let glass = Glass.makeStrip()
        glass.frame = CGRect(x: 7, y: 0, width: 20, height: 96)
        viewController.view.addSubview(glass)

        let button = UIButton(type: .custom)
        button.frame = CGRect(x: 0, y: 0, width: 34, height: 96)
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
        let x = onRight ? screen.width - 34 : 0
        let y = min(max(screen.height * CGFloat(yRatio) - 48, 80),
                    screen.height - 180)
        window.frame = CGRect(x: x, y: y, width: 34, height: 96)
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
