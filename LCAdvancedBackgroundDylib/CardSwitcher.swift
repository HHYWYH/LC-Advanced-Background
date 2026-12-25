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
    static var tintButtons: String {
        isChinese ? "按钮取色" : "Icon Tint"
    }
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
           zOrder(front) >= 0,
           front.view.map({ v in
               guard let host = v.superview else { return false }
               return v.frame.width >= host.bounds.width * 0.95
                   && v.frame.height >= host.bounds.height * 0.95
           }) ?? false {
            // Windowed captures are cropped to the window
            // aspect and would spoil the card; keep the last
            // full-screen thumbnail instead.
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
            card.onHold = { [weak self] in
                self?.toggleWindowMode(entry)
            }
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

    /// Long press on a card: switch to the app and flip it
    /// between full screen and a resizable window.
    private func toggleWindowMode(_ entry: RunningAppEntry) {
        let delegate = NSSelectorFromString("_viewDelegate")
        let maximize = NSSelectorFromString("maximizeWindow")
        guard let view = entry.view, view.responds(to: delegate),
              let controller = view.perform(delegate)?
                  .takeUnretainedValue() as? NSObject,
              controller.responds(to: maximize) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let wasMax = Self.isMaximized(view)
        if wasMax, let window = view.window {
            // originalFrame origin is proportional (upstream
            // multiplies by screen size), size is in points.
            let maxF = window.frame.inset(by: window.safeAreaInsets)
            let size = maxF.width > maxF.height
                ? CGSize(width: 480, height: 364)
                : CGSize(width: 320, height: 524)
            let frame = CGRect(
                x: (maxF.width - size.width) / 2 / maxF.width,
                y: (maxF.height - size.height) / 2 / maxF.height,
                width: size.width, height: size.height)
            controller.setValue(NSValue(cgRect: frame),
                                forKey: "originalFrame")
        }
        switchTo(entry)
        guard wasMax else {
            _ = controller.perform(maximize)
            Self.styleWindowBar(controller, entry: entry)
            return
        }
        view.alpha = 0
        UIView.performWithoutAnimation {
            _ = controller.perform(maximize)
        }
        Self.finishShrink(controller, entry: entry)
    }

    /// The bar height can stay 0 if the layout refresh ran
    /// before isMaximized flipped at animation end; repair
    /// it on the strip's refresh tick.
    static func restyleWindowBars() {
        for entry in RunningApps.shared.liveEntries() {
            guard let view = entry.view, !isMaximized(view),
                  let controller = view.perform(
                      NSSelectorFromString("_viewDelegate"))?
                      .takeUnretainedValue() as? NSObject
            else { continue }
            styleWindowBar(controller, entry: entry)
        }
    }

    static func syncWindowBar(_ entry: RunningAppEntry) {
        guard let view = entry.view, !view.isHidden,
              !isMaximized(view),
              let controller = view.perform(NSSelectorFromString(
                  "_viewDelegate"))?
                  .takeUnretainedValue() as? NSObject,
              let bar = controller.value(forKey: "navigationBar")
                  as? UINavigationBar
        else { return }
        if bar.isHidden || bar.frame.height < 1 {
            _ = controller.perform(NSSelectorFromString(
                "updateVerticalConstraints"))
            styleWindowBar(controller, entry: entry)
        }
    }

    private static func finishShrink(_ controller: NSObject,
                                     entry: RunningAppEntry,
                                     tries: Int = 10) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard let view = entry.view else { return }
            if isMaximized(view), tries > 0 {
                finishShrink(controller, entry: entry,
                             tries: tries - 1)
                return
            }
            if !isMaximized(view), let window = view.window,
               let original = (controller.value(
                   forKey: "originalFrame") as? NSValue)?
                   .cgRectValue {
                let maxF = window.frame.inset(
                    by: window.safeAreaInsets)
                UIView.performWithoutAnimation {
                    view.frame = CGRect(
                        x: maxF.midX - original.width / 2,
                        y: maxF.midY - original.height / 2,
                        width: original.width,
                        height: original.height)
                    _ = controller.perform(NSSelectorFromString(
                        "updateVerticalConstraints"))
                    styleWindowBar(controller, entry: entry)
                    view.layoutIfNeeded()
                }
            }
            UIView.animate(withDuration: 0.18) { view.alpha = 1 }
        }
    }

    static func isMaximized(_ view: UIView) -> Bool {
        let delegate = NSSelectorFromString("_viewDelegate")
        guard view.responds(to: delegate),
              let controller = view.perform(delegate)?
                  .takeUnretainedValue() as? NSObject
        else { return true }
        return (controller.value(forKey: "isMaximized")
            as? Bool) ?? true
    }

    /// Window bar: app icon on the left instead of the
    /// centered name, traffic lights independent monochrome.
    /// Button tint from the icon's edge (background) color;
    /// neutral icons fall back to label.
    private static func tint(for icon: UIImage) -> UIColor {
        let n = 12
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let cg = icon.cgImage,
              let ctx = CGContext(
                  data: &px, width: n, height: n,
                  bitsPerComponent: 8, bytesPerRow: n * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo
                      .premultipliedLast.rawValue)
        else { return .label }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var r = 0, g = 0, b = 0, count = 0
        for y in 0..<n {
            for x in 0..<n
            where x <= 1 || y <= 1 || x >= n - 2 || y >= n - 2 {
                let i = (y * n + x) * 4
                guard px[i + 3] > 200 else { continue }
                r += Int(px[i]); g += Int(px[i + 1])
                b += Int(px[i + 2]); count += 1
            }
        }
        guard count > 0 else { return .label }
        let d = CGFloat(count * 255)
        var h: CGFloat = 0, sat: CGFloat = 0
        var v: CGFloat = 0, a: CGFloat = 0
        UIColor(red: CGFloat(r) / d, green: CGFloat(g) / d,
                blue: CGFloat(b) / d, alpha: 1)
            .getHue(&h, saturation: &sat, brightness: &v,
                    alpha: &a)
        guard sat > 0.15, v > 0.2 else { return .label }
        return UIColor(red: CGFloat(r) / d,
                       green: CGFloat(g) / d,
                       blue: CGFloat(b) / d, alpha: 1)
    }

    private static func styleWindowBar(_ controller: NSObject,
                                       entry: RunningAppEntry) {
        guard let vc = controller as? UIViewController else { return }
        let nav = vc.navigationItem
        vc.title = nil
        nav.title = nil
        if #available(iOS 26.0, *) {
            let items = (nav.leftBarButtonItems ?? [])
                + (nav.rightBarButtonItems ?? [])
            let tintOn = UserDefaults.standard.object(
                forKey: StripKey.tintButtons) as? Bool ?? true
            let base = tintOn
                ? (AppIconLoader.icon(appName: entry.name)
                    .map { tint(for: $0) } ?? .label)
                : .black
            let color = base.resolvedColor(
                with: (controller as? UIViewController)?.traitCollection ?? .current)
            NSLog("[LCAB] tint \(entry.name): \(color)")
            for item in items {
                guard let action = item.action else { continue }
                var config = UIButton.Configuration.glass()
                config.image = item.image?
                    .withTintColor(color,
                                   renderingMode: .alwaysOriginal)
                config.contentInsets = .zero
                config.cornerStyle = .capsule
                let button = UIButton(configuration: config)
                button.widthAnchor.constraint(
                    equalToConstant: 34).isActive = true
                button.heightAnchor.constraint(
                    equalToConstant: 34).isActive = true
                button.addAction(UIAction {
                    [weak target = item.target] _ in
                    guard let target else { return }
                    UIApplication.shared.sendAction(
                        action, to: target, from: nil, for: nil)
                }, for: .touchUpInside)
                item.hidesSharedBackground = true
                item.customView = button
            }
        }
        // Bottom-bar mode puts buttons on the left; only add
        // the icon when buttons are on the right (top bar).
        if nav.rightBarButtonItems != nil,
           let icon = AppIconLoader.icon(appName: entry.name) {
            let view = UIImageView(image: icon)
            view.layer.cornerRadius = 7
            view.clipsToBounds = true
            view.widthAnchor.constraint(
                equalToConstant: 28).isActive = true
            view.heightAnchor.constraint(
                equalToConstant: 28).isActive = true
            let item = UIBarButtonItem(customView: view)
            if #available(iOS 26.0, *) {
                item.hidesSharedBackground = true
            }
            nav.leftBarButtonItem = item
        }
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
    /// close path (same as the window bar's ✕ button). The exit
    /// hook skips the upstream CurlUp for manual closes.
    private func terminate(_ entry: RunningAppEntry) {
        guard let view = entry.view else { return }
        let delegateSelector = NSSelectorFromString("_viewDelegate")
        if view.responds(to: delegateSelector),
           let controller = view.perform(delegateSelector)?
               .takeUnretainedValue() as? NSObject {
            let closeSelector = NSSelectorFromString("closeWindow")
            if controller.responds(to: closeSelector) {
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
        ThumbnailStore.delete(uuid: entry.uuid)
        SwitcherCardView.snapshots[entry.uuid] = nil
    }

    @objc private func clearAllTapped() {
        let entries = RunningApps.shared.liveEntries()
        guard !entries.isEmpty else { return }
        let alert = UIAlertController(
            title: L10n.clearAllTitle,
            message: L10n.clearAllMessage(count: entries.count),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(
            title: L10n.cancel, style: .cancel))
        alert.addAction(UIAlertAction(
            title: L10n.closeAll, style: .destructive) { [weak self] _ in
            guard let self else { return }
            for card in cards {
                card.animateUpAndOut()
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
        rootViewController?.present(alert, animated: true)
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
    var onHold: (() -> Void)?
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
               CardSwitcher.isMaximized(v),
               let c = v.perform(NSSelectorFromString(
                   "_viewDelegate"))?
                   .takeUnretainedValue() as? NSObject,
               let scene = c.value(forKey: "appSceneVC")
                   as? UIViewController,
               let s = scene.view.snapshotView(
                   afterScreenUpdates: false) {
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
        addGestureRecognizer(UILongPressGestureRecognizer(
            target: self, action: #selector(cardHeld(_:))))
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

    @objc private func cardHeld(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        onHold?()
    }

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
