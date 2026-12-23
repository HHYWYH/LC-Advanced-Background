import UIKit

// iOS-style card switcher for running multitask windows, shown
// instead of expanding the official dock. Tap a card to switch,
// swipe it up (or tap ✕) to close that app, or clear all.

final class CardSwitcher: NSObject, UIScrollViewDelegate,
                          UIGestureRecognizerDelegate {
    static let shared = CardSwitcher()

    private var window: UIWindow?
    private var manager: NSObject?
    private weak var rootViewController: UIViewController?
    private var scrollView: UIScrollView?
    private var titleLabel: UILabel?
    private var cards: [SwitcherCardView] = []

    private override init() { super.init() }

    // MARK: - Presentation

    func show(manager: NSObject) {
        guard window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        self.manager = manager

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

        buildUI(in: viewController.view)
        rebuildCards()
        window.isHidden = false
        viewController.view.alpha = 0
        UIView.animate(withDuration: 0.25) {
            viewController.view.alpha = 1
        }
    }

    func dismiss() {
        guard let window else { return }
        UIView.animate(withDuration: 0.2, animations: {
            window.rootViewController?.view.alpha = 0
        }, completion: { _ in
            window.isHidden = true
            if self.window === window {
                self.window = nil
                self.cards = []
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
        let backgroundTap = UITapGestureRecognizer(
            target: self, action: #selector(backgroundTapped))
        blur.addGestureRecognizer(backgroundTap)

        let title = UILabel()
        title.textColor = .white
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        root.addSubview(title)
        titleLabel = title

        let minimizeButton = makeTopButton(
            title: "最小化全部", color: .white,
            action: #selector(minimizeAllTapped))
        minimizeButton.tag = 101
        root.addSubview(minimizeButton)

        let clearButton = makeTopButton(
            title: "清理全部", color: .systemRed,
            action: #selector(clearAllTapped))
        clearButton.tag = 102
        root.addSubview(clearButton)

        let closeButton = makeTopButton(
            title: "✕", color: .white,
            action: #selector(backgroundTapped))
        closeButton.tag = 103
        root.addSubview(closeButton)

        let scrollView = UIScrollView()
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.decelerationRate = .fast
        scrollView.delegate = self
        root.addSubview(scrollView)
        self.scrollView = scrollView
        let scrollTap = UITapGestureRecognizer(
            target: self, action: #selector(backgroundTapped))
        scrollTap.delegate = self
        scrollView.addGestureRecognizer(scrollTap)

        let hint = UILabel()
        hint.text = "点按切换 · 上滑关闭"
        hint.textColor = UIColor.white.withAlphaComponent(0.6)
        hint.font = .systemFont(ofSize: 13)
        hint.textAlignment = .center
        hint.tag = 104
        root.addSubview(hint)
    }

    private func makeTopButton(title: String, color: UIColor,
                               action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(color, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        button.backgroundColor = UIColor.white.withAlphaComponent(0.12)
        button.layer.cornerRadius = 16
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func rebuildCards() {
        guard let scrollView else { return }
        cards.forEach { $0.removeFromSuperview() }
        cards = RunningApps.shared.liveEntries().map { entry in
            let card = SwitcherCardView(entry: entry)
            card.onTap = { [weak self] in self?.switchTo(entry) }
            card.onClose = { [weak self] in self?.close(entry) }
            scrollView.addSubview(card)
            return card
        }
        titleLabel?.text = "运行中应用（\(cards.count)）"
        if let bounds = rootViewController?.view.bounds {
            layout(bounds: bounds)
        }
    }

    private func layout(bounds: CGRect) {
        guard let root = rootViewController?.view,
              let scrollView else { return }
        let topInset = root.safeAreaInsets.top + 16
        titleLabel?.frame = CGRect(
            x: 20, y: topInset, width: 180, height: 32)

        var buttonX = bounds.width - 16
        for tag in [103, 102, 101] {
            guard let button = root.viewWithTag(tag) as? UIButton
            else { continue }
            let width: CGFloat = tag == 103 ? 36 : 92
            buttonX -= width
            button.frame = CGRect(
                x: buttonX, y: topInset, width: width, height: 32)
            buttonX -= 10
        }

        let cardWidth = min(bounds.width * 0.74, 320)
        let cardHeight = min(bounds.height * 0.64, cardWidth * 1.95)
        let spacing: CGFloat = 18
        let sideInset = (bounds.width - cardWidth) / 2
        let scrollY = (bounds.height - cardHeight) / 2 + 12
        scrollView.frame = CGRect(
            x: 0, y: scrollY, width: bounds.width, height: cardHeight)
        for (index, card) in cards.enumerated() {
            card.frame = CGRect(
                x: sideInset + CGFloat(index) * (cardWidth + spacing),
                y: 0, width: cardWidth, height: cardHeight)
        }
        scrollView.contentSize = CGSize(
            width: sideInset * 2
                + CGFloat(cards.count) * cardWidth
                + CGFloat(max(cards.count - 1, 0)) * spacing,
            height: cardHeight)

        root.viewWithTag(104)?.frame = CGRect(
            x: 0, y: bounds.height - root.safeAreaInsets.bottom - 44,
            width: bounds.width, height: 24)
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
        // Fallback: unregister from the dock and drop the window.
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

    // MARK: - Scroll snapping / gestures

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard let card = cards.first else { return }
        let stride = card.frame.width + 18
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
        // Background tap only when touching empty scroll area.
        touch.view === scrollView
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

    private let entry: RunningAppEntry

    init(entry: RunningAppEntry) {
        self.entry = entry
        super.init(frame: .zero)
        layer.cornerRadius = 24
        layer.masksToBounds = true
        backgroundColor = UIColor(white: 0.16, alpha: 1)
        buildContent()

        let tap = UITapGestureRecognizer(
            target: self, action: #selector(cardTapped))
        addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(cardPanned(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func buildContent() {
        // Fallback face (shown when the window snapshot is blank,
        // e.g. a minimized app): big initial + name.
        let initial = UILabel()
        initial.text = String(entry.name.prefix(1))
        initial.textColor = UIColor.white.withAlphaComponent(0.85)
        initial.font = .systemFont(ofSize: 72, weight: .semibold)
        initial.textAlignment = .center
        initial.frame = bounds
        initial.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(initial)

        if let snapshot = Self.snapshot(of: entry.view),
           !Self.isUniform(snapshot) {
            let imageView = UIImageView(image: snapshot)
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.frame = bounds
            imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(imageView)
        }

        let nameBar = UIView()
        nameBar.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        nameBar.frame = CGRect(x: 0, y: bounds.height - 44,
                               width: bounds.width, height: 44)
        nameBar.autoresizingMask = [.flexibleWidth, .flexibleTopMargin]
        addSubview(nameBar)

        let nameLabel = UILabel()
        nameLabel.text = entry.name
        nameLabel.textColor = .white
        nameLabel.font = .systemFont(ofSize: 16, weight: .medium)
        nameLabel.frame = CGRect(x: 16, y: 0,
                                 width: bounds.width - 32, height: 44)
        nameLabel.autoresizingMask = [.flexibleWidth]
        nameBar.addSubview(nameLabel)

        let closeButton = UIButton(type: .system)
        closeButton.setTitle("✕", for: .normal)
        closeButton.setTitleColor(.white, for: .normal)
        closeButton.titleLabel?.font = .systemFont(
            ofSize: 15, weight: .bold)
        closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        closeButton.layer.cornerRadius = 16
        closeButton.frame = CGRect(
            x: bounds.width - 44, y: 12, width: 32, height: 32)
        closeButton.autoresizingMask = [.flexibleLeftMargin]
        closeButton.addTarget(
            self, action: #selector(closeTapped), for: .touchUpInside)
        addSubview(closeButton)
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

    // MARK: - Snapshot

    private static func snapshot(of view: UIView?) -> UIImage? {
        guard let view, view.bounds.width > 0, view.bounds.height > 0,
              !view.isHidden else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
        return renderer.image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
    }

    /// True when the image is (nearly) a single flat color, which
    /// is what a failed remote-scene snapshot looks like.
    private static func isUniform(_ image: UIImage) -> Bool {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cgImage = image.cgImage else { return true }
        context.draw(cgImage, in: CGRect(x: 0, y: 0,
                                         width: side, height: side))
        var minValue = 255, maxValue = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let luminance = (Int(pixels[index])
                + Int(pixels[index + 1]) + Int(pixels[index + 2])) / 3
            minValue = min(minValue, luminance)
            maxValue = max(maxValue, luminance)
        }
        return maxValue - minValue < 12
    }
}
