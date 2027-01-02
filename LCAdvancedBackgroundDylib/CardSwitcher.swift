import UIKit

/// Ring buffer of diagnostic lines (no Console access on
/// iPhone). Calls are commented out in release builds;
/// uncomment them to debug.
enum LCABLog {
    private(set) static var lines: [String] = []
    static func add(_ line: String) {
        NSLog("[LCAB] %@", line)
        lines.append(line)
        if lines.count > 8 { lines.removeFirst(lines.count - 8) }
    }
}

enum L10n {
    static var isChinese: Bool {
        Locale.preferredLanguages.first?
            .hasPrefix("zh") ?? false
    }
    static var minimize: String { isChinese ? "收起" : "Minimize" }
    static var clear: String { isChinese ? "清理" : "Clear" }
    static var back: String { isChinese ? "返回" : "Back" }
    static var settings: String { isChinese ? "设置" : "Settings" }
    static var entryStrip: String { isChinese ? "边缘细条" : "Edge Strip" }
    static var entryGesture: String { isChinese ? "上滑手势" : "Swipe Up" }
    static var cardStandard: String { isChinese ? "平铺卡片" : "Flat Cards" }
    static var cardStack: String { isChinese ? "iOS 堆叠" : "iOS Stack" }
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
        isChinese ? "不透明度" : "Opacity"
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
    static var autoHide: String {
        isChinese ? "自动隐藏细条" : "Auto-hide Strip"
    }
    static var entryBoth: String {
        isChinese ? "细条+上滑（实验）"
            : "Strip + Swipe (Experimental)"
    }
}


// LC高级后台 — iOS-style card switcher for running multitask
// windows. Tap a card to switch, swipe it up (or tap ✕) to close
// that app, bottom glass bar for minimize-all / clear-all.

enum CardStyle: Int {
    case standard = 0, iosStack = 1
    static var current: CardStyle {
        get {
            // Fresh install defaults to iOS stack; a stored
            // choice (including flat) is kept.
            guard UserDefaults.standard.object(
                forKey: "LCAB.cardStyle") != nil else {
                return .iosStack
            }
            return CardStyle(rawValue: UserDefaults.standard
                .integer(forKey: "LCAB.cardStyle")) ?? .iosStack
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "LCAB.cardStyle")
            // iOS stack hides lock icons; locked set is kept.
        }
    }
}

final class CardSwitcher: NSObject, UIScrollViewDelegate,
                          UIGestureRecognizerDelegate {
    static let shared = CardSwitcher()
    private(set) var isOpen = false

    private var window: UIWindow?
    private var manager: NSObject?
    private weak var rootViewController: UIViewController?
    private var scrollView: UIScrollView?
    private var bottomButtonCount = 1
    /// Set when the clear button's long press fires, so the
    /// touch-up that ends the press does not also clear.
    private var clearLongPressed = false
    private var headerIcon: UIImageView?
    private var headerLabel: UILabel?
    private var cards: [SwitcherCardView] = []
    private var lastStride: CGFloat = 0
    private var entries: [RunningAppEntry] = []

    /// Measured native-stack geometry (402x874 @3x baseline):
    /// one card per 220pt of swipe, focus card 275.4x598.7
    /// at (63.3, 129). All values scale with screen width.
    private var pageStride: CGFloat {
        let w = rootViewController?.view.bounds.width ?? 402
        if CardStyle.current == .iosStack {
            return 220 * w / 402
        }
        // Flat: same card size as the stack, 20% overlap.
        return w * 0.685 * 0.80
    }

    private var snapLink: CADisplayLink?
    // Frame-interval diagnostics (drag vs snap), shown as
    // a toast when the snap settles.
    private var dragLast: CFTimeInterval = 0
    private var dragSamples: [Double] = []
    private var snapLast: CFTimeInterval = 0
    private var snapSamples: [Double] = []
    private var dragLink: CADisplayLink?
    private var dragLinkLast: CFTimeInterval = 0
    private var dragLinkSamples: [Double] = []
    private var snapX: CGFloat = 0
    private var snapV: CGFloat = 0
    private var snapTo: CGFloat = 0

    private override init() { super.init() }


    // MARK: - Presentation

    /// Clear all per-app state when an app closes, whichever
    /// path closed it.
    static func forget(_ uuid: String) {
        locked.remove(uuid)
        paused.remove(uuid)
        minimizedUUIDs.remove(uuid)
        barVerified.remove(uuid)
        barRetry[uuid] = nil
        SwitcherCardView.snapshots[uuid] = nil
        if pinnedFrontUUID == uuid { pinnedFrontUUID = nil }
    }

    func show(manager: NSObject) {
        guard window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        self.manager = manager
        isOpen = true
        SwipeUpTest.noteToggle()
        SwipeUpTest.refresh(force: true)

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
            .filter({ e in
                e.view.map { !$0.isHidden && Self.isMaximized($0) }
                    ?? false
            })
            .max(by: { zOrder($0) < zOrder($1) }),
           zOrder(front) >= 0 {
            RunningApps.shared.promote(uuid: front.uuid)
            // Windowed captures are cropped to the window
            // aspect and would spoil the card; keep the last
            // full-screen thumbnail instead.
            ThumbnailStore.requestCapture(uuid: front.uuid)
        }
        buildUI(in: viewController.view)
        rebuildCards()
        // Reload during the fade-in so the fresh capture
        // lands before cards settle, not as a visible
        // refresh after opening.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            [weak self] in
            guard let self, self.isOpen else { return }
            self.cards.forEach { $0.reloadThumbnail() }
        }
        window.isHidden = false
        // Layout with real bounds, then apply the scroll-effect
        // scales before the first frame: rebuildCards ran
        // before the window was shown, when bounds were still
        // zero and every card got the side scale, so cards
        // looked equal-sized until the first swipe.
        viewController.view.layoutIfNeeded()
        // Decide the resting page before the first frame, so
        // the stack never centres first and then shifts.
        let focus = frontEntryIndex()
        let hasFront = entries.indices.contains(focus)
            && (entries[focus].view.map {
                !$0.isHidden && Self.isMaximized($0)
            } ?? false)
        let yields = CardStyle.current == .iosStack
            && !UIAccessibility.isReduceMotionEnabled
            && hasFront && focus > 0 && cards.count > 1
        if !cards.isEmpty {
            scrollView?.contentOffset = CGPoint(
                x: CGFloat(yields ? focus - 1 : focus)
                    * pageStride, y: 0)
        }
        updateScrollEffects()
        viewController.view.alpha = 0
        UIView.animate(withDuration: 0.25) {
            viewController.view.alpha = 1
        }
        // Reverse hero: the front full-screen app shrinks
        // into its card; other cards stagger in.
        if !UIAccessibility.isReduceMotionEnabled {
            viewController.view.layoutIfNeeded()
            let count = cards.count
            for (i, card) in cards.enumerated() {
                // Keep the scroll-effect scale & alpha; only add a
                // rise offset on top of visible cards.
                let base = card.transform
                let targetAlpha = card.alpha
                // The hero stands in for the front card.
                guard targetAlpha > 0.01,
                      !(hasFront && i == focus) else { continue }
                let order = CardStyle.current == .iosStack
                    ? (count - 1 - i) : i
                card.alpha = 0
                card.transform = base.concatenating(
                    CGAffineTransform(translationX: 0, y: 24))
                UIView.animate(
                    withDuration: 0.35,
                    delay: Double(min(order, 4)) * 0.04,
                    usingSpringWithDamping: 0.85,
                    initialSpringVelocity: 0,
                    options: .allowUserInteraction) {
                    card.alpha = targetAlpha
                    card.transform = base
                }
            }
            if hasFront, cards.indices.contains(focus),
               case let card = cards[focus],
               let hero = card.innerView.snapshotView(
                   afterScreenUpdates: false) {
                let target = card.innerView.convert(
                    card.innerView.bounds,
                    to: viewController.view)
                hero.frame = viewController.view.bounds
                hero.clipsToBounds = true
                hero.alpha = 0
                viewController.view.addSubview(hero)
                // No second copy at the destination mid-flight.
                card.alpha = 0
                UIView.animate(withDuration: 0.15) {
                    hero.alpha = 1
                }
                UIView.animate(
                    withDuration: CardStyle.current == .iosStack
                        ? 0.4 : 0.38, delay: 0,
                    usingSpringWithDamping: 0.9,
                    initialSpringVelocity: 0,
                    options: .allowUserInteraction,
                    animations: {
                        hero.frame = target
                        hero.layer.cornerRadius =
                            62 * 0.685
                    }, completion: { _ in
                        card.alpha = 1
                        hero.removeFromSuperview()
                    })
            }
        }
    }

    func dismiss(animated: Bool = true) {
        guard let window else { return }
        stopSnap()
        isOpen = false
        SwipeUpTest.noteToggle()
        SwipeUpTest.resetDeferral()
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
            effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.frame = root.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addSubview(blur)
        blur.addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(backgroundTapped)))
        let dim = UIView()
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.05)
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


        let scrollView = CardScrollView()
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
        // Flat mode keeps only the clear button; minimize
        // is the blank-area tap and long-pressing clear
        // opens settings (the old gear button's action).
        // ("chevron.down", L10n.minimize, .systemBlue,
        //  #selector(minimizeAllTapped)),
        // ("gearshape", L10n.settings,
        //  UIColor(white: 0.92, alpha: 1),
        //  #selector(settingsTapped)),
        let actions: [(String, String, UIColor, Selector)] = [
            ("trash", L10n.clear, .systemRed,
             #selector(clearAllTapped)),
        ]
        bottomButtonCount = actions.count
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
            // Long-press clear -> settings panel (former
            // gear button). cancelsTouchesInView stops the
            // button's touch-up; clearLongPressed is a
            // belt-and-braces guard in clearAllTapped.
            let longPress = UILongPressGestureRecognizer(
                target: self,
                action: #selector(clearLongPressed(_:)))
            longPress.minimumPressDuration = 0.45
            button.addGestureRecognizer(longPress)
            button.addTarget(
                self, action: #selector(clearTouchDown),
                for: .touchDown)
            root.addSubview(button)
        }
    }

    /// Index (in current `entries` order) of the card that
    /// is actually in front: highest z among visible
    /// full-screen windows. Falls back to the most recent
    /// entry when everything is minimized/windowed.
    private func frontEntryIndex() -> Int {
        guard !entries.isEmpty else { return 0 }
        func zOrder(_ entry: RunningAppEntry) -> Int {
            guard let view = entry.view else { return -1 }
            return view.superview?.subviews
                .firstIndex(of: view) ?? -1
        }
        let candidates = entries.indices.filter { i in
            entries[i].view.map {
                !$0.isHidden && $0.alpha > 0.01
                    && $0.window != nil && Self.isMaximized($0)
            } ?? false
        }
        if let front = candidates.max(by: {
            zOrder(entries[$0]) < zOrder(entries[$1])
        }) {
            return front
        }
        return CardStyle.current == .iosStack
            ? entries.count - 1 : 0
    }

    private func rebuildCards() {
        guard let scrollView else { return }
        let savedOffset = scrollView.contentOffset
        cards.forEach { $0.removeFromSuperview() }
        let rawEntries = RunningApps.shared.liveEntries()
        entries = CardStyle.current == .iosStack
            ? rawEntries.reversed() : rawEntries
        // Thumbnails come from guest captures; the card falls
        // back to a host scene snapshot, then the app icon.
        cards = entries.map { entry in
            let card = SwitcherCardView(entry: entry)
            card.onHold = { [weak self] in
                self?.toggleWindowMode(entry)
            }
            card.onTap = { [weak self] in self?.switchTo(entry, hero: true) }
            card.onClose = { [weak self] in self?.close(entry) }
            card.onPanEnded = { [weak self] in
                self?.updateScrollEffects()
            }
            card.isLocked = CardStyle.current == .standard
                && Self.locked.contains(entry.uuid)
            card.onLock = { [weak card] in
                if CardStyle.current == .iosStack {
                    FloatingOrb.shared.showSettingsPanel()
                } else {
                    Self.locked.formSymmetricDifference([entry.uuid])
                    card?.isLocked = Self.locked.contains(entry.uuid)
                }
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

    private func layout(bounds: CGRect) {
        guard let root = rootViewController?.view,
              let scrollView else { return }
        let isStack = CardStyle.current == .iosStack
        let stride = pageStride
        let buttonHeight: CGFloat = 56
        let barY = bounds.height - root.safeAreaInsets.bottom
            - buttonHeight - 14
        // Both styles: full-screen card bounds, scaled down.
        // The scroll view only supplies the offset.
        scrollView.frame = bounds
        for card in cards {
            card.bounds = CGRect(origin: .zero, size: bounds.size)
        }
        scrollView.contentSize = CGSize(
            width: bounds.width
                + CGFloat(max(cards.count - 1, 0)) * stride,
            height: bounds.height)
        headerIcon?.isHidden = true
        headerLabel?.isHidden = true

        let buttonWidth: CGFloat = 88
        let gap: CGFloat = 14
        let count = max(bottomButtonCount, 1)
        let totalWidth = buttonWidth * CGFloat(count)
            + gap * CGFloat(count - 1)
        for index in 0..<count {
            let x = (bounds.width - totalWidth) / 2
                + CGFloat(index) * (buttonWidth + gap)
            let btn = root.viewWithTag(200 + index)
            btn?.frame = CGRect(
                x: x, y: barY, width: buttonWidth,
                height: buttonHeight)
            btn?.isHidden = isStack
        }
        // Rotation while open: stride changed, keep the
        // focused page and recompute stack transforms.
        if lastStride > 0, abs(stride - lastStride) > 0.5,
           !cards.isEmpty {
            let page = max(0, min(cards.count - 1,
                Int((scrollView.contentOffset.x
                    / lastStride).rounded())))
            lastStride = stride
            stopSnap()
            scrollView.contentOffset = CGPoint(
                x: CGFloat(page) * stride, y: 0)
        } else {
            lastStride = stride
        }
        updateScrollEffects()
    }

    // MARK: - Scroll effects (iOS switcher feel)

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.isDragging {
            let now = CACurrentMediaTime()
            if dragLast > 0 {
                dragSamples.append((now - dragLast) * 1000)
            }
            dragLast = now
        }
        updateScrollEffects()
    }

    private func updateScrollEffects() {
        guard let scrollView, !cards.isEmpty,
              let root = rootViewController?.view else { return }
        let isStack = CardStyle.current == .iosStack
        if isStack {
            // Measured native model. p = index - offset;
            // p > 0 is newer/right and sits on top, p < 0
            // fans out to the left with exponential
            // convergence, so the previous app peeks out
            // behind the focus card.
            let w = root.bounds.width
            let h = root.bounds.height
            let offset = scrollView.contentOffset.x
                / max(pageStride, 1)
            for (index, card) in cards.enumerated() {
                let p = CGFloat(index) - offset
                card.isHidden = p < -2.2 || p > 2
                if p >= -4 && p <= 3 {
                    card.loadThumbnailIfNeeded()
                } else {
                    card.unloadThumbnail()
                }
                guard !card.isHidden else { continue }
                let scale = 0.685 + 0.0105 * p
                let baseX = (113 + 88 * exp(1.0155 * p))
                    * w / 402
                // Right-hand cards yield right, then come
                // back left by one quarter of the width
                // that was showing (p = 1: ~186pt exposed
                // before yielding, +93pt left ~93pt
                // showing; moving back ~23pt leaves ~116pt
                // showing). Smoothstep keeps p = 0 anchored
                // and the curve smooth.
                let exposed = max(0, w - (baseX - w * scale / 2))
                let t = min(max(p, 0), 1)
                let centerX = baseX + exposed * 3 / 8
                    * t * t * (3 - 2 * t)
                // Cards live in scroll content coordinates;
                // adding the offset pins them to the screen
                // positions the formula describes.
                card.center = CGPoint(
                    x: centerX + scrollView.contentOffset.x,
                    y: h * 0.49)
                card.apply(p: p, scale: scale,
                           dim: min(0.3, max(0, -p) * 0.15), z: p)
            }
            return
        }
        // Flat: cards side by side, same size as the stack.
        let w = root.bounds.width
        let h = root.bounds.height
        let barY = h - root.safeAreaInsets.bottom - 70
        // Shrink only if the bottom buttons would be covered
        // (landscape).
        let base = min(0.685,
                       max(0.3, 2 * (barY - 12 - h * 0.49) / h))
        let offset = scrollView.contentOffset.x
            / max(pageStride, 1)
        for (index, card) in cards.enumerated() {
            let p = CGFloat(index) - offset
            card.isHidden = abs(p) > 3
            if abs(p) <= 4 {
                card.loadThumbnailIfNeeded()
            } else {
                card.unloadThumbnail()
            }
            guard !card.isHidden else { continue }
            let progress = min(abs(p), 1)
            card.center = CGPoint(
                x: w / 2 + CGFloat(index) * pageStride,
                y: h * 0.49)
            card.apply(p: p, scale: base * (1 - progress * 0.04),
                       dim: 0, z: 10 - progress)
        }
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard !cards.isEmpty else { return }
        let stride = pageStride
        if CardStyle.current == .iosStack {
            // Delegate velocity is in points per millisecond.
            let v = velocity.x * 1000
            let predicted = (scrollView.contentOffset.x
                + v * 0.15) / stride
            let index = max(0, min(cards.count - 1,
                Int(predicted.rounded())))
            targetContentOffset.pointee = scrollView.contentOffset
            snap(to: CGFloat(index) * stride, velocity: v)
        } else {
            let index = max(0, min(cards.count - 1,
                Int((targetContentOffset.pointee.x
                    / stride).rounded())))
            targetContentOffset.pointee.x =
                CGFloat(index) * stride
        }
    }

    /// Spring driven frame by frame, so every frame goes
    /// through updateScrollEffects and follows the curve.
    private func snap(to target: CGFloat, velocity: CGFloat) {
        stopSnap()
        snapX = scrollView?.contentOffset.x ?? 0
        snapV = velocity
        snapTo = target
        let link = CADisplayLink(
            target: self, selector: #selector(stepSnap(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        snapLink = link
    }

    private func stopSnap() {
        snapLink?.invalidate()
        snapLink = nil
    }

    @objc private func stepSnap(_ link: CADisplayLink) {
        guard let scrollView else { return stopSnap() }
        if snapLast > 0 {
            snapSamples.append(
                (link.timestamp - snapLast) * 1000)
        }
        snapLast = link.timestamp
        let dt = CGFloat(min(
            link.targetTimestamp - link.timestamp, 1.0 / 30))
        let w: CGFloat = 2 * .pi / 0.45, z: CGFloat = 0.86
        snapV += (-w * w * (snapX - snapTo) - 2 * z * w * snapV) * dt
        snapX += snapV * dt
        if abs(snapX - snapTo) < 0.3, abs(snapV) < 5 {
            snapX = snapTo
            stopSnap()
            snapLast = 0
            func stat(_ samples: [Double]) -> String {
                guard !samples.isEmpty else { return "-" }
                let avg = samples.reduce(0, +)
                    / Double(samples.count)
                return String(
                    format: "%.1f/%.1fms n=%d",
                    avg, samples.max() ?? 0, samples.count)
            }
            FloatingOrb.shared.showToast(
                "frame \(stat(dragLinkSamples)) snap \(stat(snapSamples))")
        }
        scrollView.contentOffset.x = snapX
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        stopSnap()
        dragLast = 0
        dragSamples = []
        snapSamples = []
        dragLinkSamples = []
        dragLinkLast = 0
        dragLink?.invalidate()
        let link = CADisplayLink(
            target: self, selector: #selector(stepDragLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        dragLink = link
    }

    @objc private func stepDragLink(_ link: CADisplayLink) {
        if dragLinkLast > 0 {
            dragLinkSamples.append(
                (link.timestamp - dragLinkLast) * 1000)
        }
        dragLinkLast = link.timestamp
    }

    func scrollViewDidEndDragging(
        _ scrollView: UIScrollView,
        willDecelerate decelerate: Bool) {
        dragLink?.invalidate()
        dragLink = nil
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch) -> Bool {
        touch.view === scrollView
    }

    // MARK: - Actions

    func applyCardStyle() {
        // Stack mode only hides lock icons; the locked set
        // is kept for flat mode.
        guard isOpen, let scrollView else { return }
        stopSnap()
        rebuildCards()
        if let bounds = rootViewController?.view.bounds {
            layout(bounds: bounds)
        }
        if !cards.isEmpty {
            // Focus the actual front card, not simply the
            // last/most-recent one: after flat -> stack the
            // front card must be topmost with nothing
            // peeking on its right.
            scrollView.setContentOffset(
                CGPoint(x: CGFloat(frontEntryIndex())
                            * pageStride, y: 0),
                animated: false)
        }
        updateScrollEffects()
    }
    @objc private func settingsTapped() {
        FloatingOrb.shared.showSettingsPanel()
    }

    @objc private func clearTouchDown() {
        clearLongPressed = false
    }

    @objc private func clearLongPressed(
        _ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        clearLongPressed = true
        UIImpactFeedbackGenerator(style: .medium)
            .impactOccurred()
        settingsTapped()
    }

    @objc private func backgroundTapped() {
        // Blank-area tap minimizes in both card styles.
        minimizeAllTapped()
    }

    /// Long press on a card: switch to the app and flip it
    /// between full screen and a resizable window.
    private func toggleWindowMode(_ entry: RunningAppEntry) {
        let maximize = NSSelectorFromString("maximizeWindow")
        guard let view = entry.view,
              let controller = Self.controller(of: view),
              controller.responds(to: maximize) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let wasMax = Self.isMaximized(view)
        if wasMax, let window = view.window {
            // Land the upstream frame animation directly in
            // a free cascade slot: originalFrame origin is
            // proportional (upstream multiplies by the safe
            // frame size), size is in points.
            let maxF = window.frame.inset(by: window.safeAreaInsets)
            let size = maxF.width > maxF.height
                ? CGSize(width: 480, height: 364)
                : CGSize(width: 320, height: 524)
            let slot = Self.slotFrame(
                for: entry, size: size, window: window)
            controller.safeSet(NSValue(cgRect: CGRect(
                x: slot.minX / maxF.width,
                y: slot.minY / maxF.height,
                width: size.width, height: size.height)), "originalFrame")
        }
        switchTo(entry)
        if wasMax {
            // Shrink frame animation looked bad on device
            // (guest scene resizes lag the frame); keep the
            // old instant placement with a fade-in. Maximize
            // keeps the upstream frame animation.
            view.alpha = 0
            UIView.performWithoutAnimation {
                _ = controller.perform(maximize)
            }
            Self.finishShrink(controller, entry: entry)
        } else {
            _ = controller.perform(maximize)
        }
    }

    /// First free diagonal cascade slot (top-left to
    /// bottom-right) so new windows do not stack exactly on
    /// existing ones. Manually moved windows never relocate.
    static func slotFrame(for entry: RunningAppEntry,
                          size: CGSize,
                          window: UIWindow) -> CGRect {
        let maxF = window.frame.inset(by: window.safeAreaInsets)
        let others = RunningApps.shared.liveEntries()
            .compactMap { $0.view }
            .filter {
                $0 !== entry.view && !$0.isHidden
                    && !isMaximized($0)
            }
        let frames = (0..<4).map { i in
            CGRect(
                x: maxF.minX
                    + (maxF.width - size.width) * CGFloat(i) / 3,
                y: min(maxF.minY + 40 + CGFloat(i) * 50,
                       maxF.maxY - size.height),
                width: size.width, height: size.height)
        }
        return frames.first { f in
            !others.contains {
                hypot($0.center.x - f.midX,
                      $0.center.y - f.midY) < 30
            }
        } ?? frames[others.count % frames.count]
    }

    /// After dragging a floating window, snap it to a screen
    /// edge when released within reach of one.
    static func snapToEdge(_ controller: NSObject) {
        guard let vc = controller as? UIViewController,
              let view = vc.view, let window = view.window,
              !isMaximized(view) else { return }
        let safe = window.frame.inset(by: window.safeAreaInsets)
        let threshold: CGFloat = 28
        var frame = view.frame
        if abs(frame.minX - safe.minX) < threshold {
            frame.origin.x = safe.minX
        } else if abs(frame.maxX - safe.maxX) < threshold {
            frame.origin.x = safe.maxX - frame.width
        }
        if abs(frame.minY - safe.minY) < threshold {
            frame.origin.y = safe.minY
        } else if abs(frame.maxY - safe.maxY) < threshold {
            frame.origin.y = safe.maxY - frame.height
        }
        guard frame != view.frame else { return }
        UIView.animate(
            withDuration: 0.25, delay: 0,
            usingSpringWithDamping: 0.85,
            initialSpringVelocity: 0,
            options: .allowUserInteraction,
            animations: { view.frame = frame },
            completion: { _ in
                _ = controller.perform(NSSelectorFromString(
                    "updateOriginalFrame"))
            })
    }

    /// Re-apply window bar styling to all windowed apps
    /// (tint toggle changes take effect immediately).
    static func restyleWindowBars() {
        for entry in RunningApps.shared.liveEntries() {
            guard let view = entry.view, !isMaximized(view),
                  let controller = controller(of: view)
            else { continue }
            styleWindowBar(controller, entry: entry)
        }
    }

    /// The bar height can stay 0 if the layout refresh ran
    /// before isMaximized flipped at animation end; repair
    /// it on the strip's refresh tick. Also styles windows
    /// opened without default-maximize.
    private static var barVerified = Set<String>()

    static func clearBarVerified(_ uuid: String) {
        barVerified.remove(uuid)
    }

    /// Style a window's bar as soon as it exists (registration,
    /// shrink) instead of waiting for the strip tick; with
    /// several floating windows the tick queue made bars
    /// appear noticeably late.
    private static var kvoKey: UInt8 = 0

    static func styleBarNow(_ entry: RunningAppEntry) {
        guard let view = entry.view,
              let controller = controller(of: view)
        else { return }
        // Shrinking flips isMaximized in the animation
        // completion and upstream never refreshes the bar
        // then; react the moment it flips instead of waiting
        // for the strip tick.
        if objc_getAssociatedObject(controller, &kvoKey) == nil {
            objc_setAssociatedObject(
                controller, &kvoKey, true,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            controller.addObserver(
                MaximizedObserver.shared,
                forKeyPath: "isMaximized",
                options: [.new], context: nil)
        }
        styleWindowBar(controller, entry: entry)
    }

    static func syncWindowBar(_ entry: RunningAppEntry) {
        guard let view = entry.view, !view.isHidden,
              view.alpha > 0.99, !isMaximized(view),
              let controller = controller(of: view),
              let bar = controller.safeValue("navigationBar")
                  as? UINavigationBar
        else { return }
        // Verified bars need no per-tick layout checks; the
        // checks themselves (layoutIfNeeded, restyle) can
        // re-layout the guest scene and redraw it.
        if barVerified.contains(entry.uuid),
           !bar.isHidden, bar.frame.height >= 1 {
            return
        }
        if bar.isHidden || bar.frame.height < 1 {
            _ = controller.perform(NSSelectorFromString(
                "updateVerticalConstraints"))
            // lastZAction = "bar " + entry.name + " " + timeStamp()
            styleWindowBar(controller, entry: entry)
        } else {
            let nav = controller.safeValue("navigationItem")
                as? UINavigationItem
            let items = (nav?.leftBarButtonItems ?? [])
                + (nav?.rightBarButtonItems ?? [])
            var missing = !items.contains {
                $0.customView?.window != nil
            }
            if missing {
                // May just be unlaid-out; check again before
                // paying for a full restyle.
                bar.setNeedsLayout()
                bar.layoutIfNeeded()
                missing = !items.contains {
                    $0.customView?.window != nil
                }
            }
            if objc_getAssociatedObject(
                controller, &styledKey) == nil {
                styleWindowBar(controller, entry: entry)
            } else if missing {
                // Styled once but buttons not on screen:
                // retry a few times, then give up loudly
                // instead of restyling every tick forever.
                let now = Date()
                var state = barRetry[entry.uuid]
                    ?? (count: 0, last: .distantPast)
                guard state.count < 10,
                      now.timeIntervalSince(state.last) >= 0.25
                else {
                    if state.count == 10 {
                        // LCABLog.add("bar buttons missing: \(entry.name)")
                        state.count = 11
                        barRetry[entry.uuid] = state
                    }
                    return
                }
                state.count += 1
                state.last = now
                barRetry[entry.uuid] = state
                styleWindowBar(controller, entry: entry)
            } else {
                barRetry[entry.uuid] = nil
                barVerified.insert(entry.uuid)
            }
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
            guard !isMaximized(view) else { return }
            // Placement already landed in its slot; settle
            // z-order and the bar while still transparent,
            // then fade in. switchTo kept old floating
            // windows above this one while it was still
            // full-screen.
            view.superview?.bringSubviewToFront(view)
            _ = controller.perform(NSSelectorFromString(
                "updateVerticalConstraints"))
            styleWindowBar(controller, entry: entry)
            UIView.animate(withDuration: 0.18) {
                view.alpha = 1
            }
        }
    }

    static func controller(of view: UIView?) -> NSObject? {
        let sel = NSSelectorFromString("_viewDelegate")
        guard let view, view.responds(to: sel) else { return nil }
        return view.perform(sel)?.takeUnretainedValue() as? NSObject
    }

    static func isMaximized(_ view: UIView) -> Bool {
        guard let controller = controller(of: view)
        else { return true }
        return (controller.safeValue("isMaximized")
            as? Bool) ?? true
    }

    /// Button tint from the icon's edge (background) color;
    /// neutral icons fall back to label.
    private static var tintCache: [String: UIColor] = [:]

    private static func tint(for icon: UIImage,
                             name: String) -> UIColor {
        if let cached = tintCache[name] { return cached }
        let color = computeTint(for: icon)
        tintCache[name] = color
        return color
    }

    private static func computeTint(for icon: UIImage) -> UIColor {
        // Most saturated colour in the icon, bucketed by
        // hue. Averaging the edge washed out to grey for
        // pale icons and fell back to label (black).
        let n = 24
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
        var buckets = [(score: CGFloat, r: CGFloat,
                        g: CGFloat, b: CGFloat, count: CGFloat)](
            repeating: (0, 0, 0, 0, 0), count: 12)
        for i in stride(from: 0, to: px.count, by: 4) {
            guard px[i + 3] > 200 else { continue }
            let r = CGFloat(px[i]) / 255
            let g = CGFloat(px[i + 1]) / 255
            let b = CGFloat(px[i + 2]) / 255
            var h: CGFloat = 0, sat: CGFloat = 0
            var v: CGFloat = 0, a: CGFloat = 0
            UIColor(red: r, green: g, blue: b, alpha: 1)
                .getHue(&h, saturation: &sat,
                        brightness: &v, alpha: &a)
            guard sat > 0.35, v > 0.25 else { continue }
            let idx = min(11, Int(h * 12))
            buckets[idx].score += sat * v
            buckets[idx].r += r; buckets[idx].g += g
            buckets[idx].b += b; buckets[idx].count += 1
        }
        guard let best = buckets.max(by: { $0.score < $1.score }),
              best.count > 0 else { return .label }
        return UIColor(red: best.r / best.count,
                       green: best.g / best.count,
                       blue: best.b / best.count, alpha: 1)
    }

    private static var styledKey: UInt8 = 0
    private static var barRetry:
        [String: (count: Int, last: Date)] = [:]
    private static var paused = Set<String>()
    /// Apps minimized through the switcher; only these get
    /// scene-background pausing. Merely-hidden views (shared
    /// apps playing from LC2/LC3) must not be paused.
    static var minimizedUUIDs = Set<String>()
    /// Cards protected from clear-all (pull down to toggle).
    /// In-memory only; single swipe-up still closes.
    static var locked = Set<String>()

    /// Window bar: app icon on the left instead of the
    /// centered name; three independent glass buttons.
    private static func styleWindowBar(_ controller: NSObject,
                                       entry: RunningAppEntry) {
        guard let vc = controller as? UIViewController else { return }
        // Upstream declares its own navigationItem property;
        // read it via KVC so styling and the missing-check in
        // syncWindowBar look at the same object.
        guard let nav = controller.safeValue("navigationItem")
            as? UINavigationItem else { return }
        let icon = AppIconLoader.icon(appName: entry.name)
        if #available(iOS 26.0, *) {
            let items = (nav.leftBarButtonItems ?? [])
                + (nav.rightBarButtonItems ?? [])
            let tintOn = UserDefaults.standard.object(
                forKey: StripKey.tintButtons) as? Bool ?? true
            let iconTint = icon.map {
                tint(for: $0, name: entry.name)
            } ?? .label
            // Tint off: low-saturation version of the icon
            // colour instead of pure black/white.
            let base: UIColor
            var h: CGFloat = 0, sat: CGFloat = 0
            var bri: CGFloat = 0, alp: CGFloat = 0
            if iconTint.getHue(&h, saturation: &sat,
                               brightness: &bri,
                               alpha: &alp), sat > 0.05 {
                // On: boosted saturation so the tint reads
                // clearly. Off: nearly grey, keeping a
                // hint of the hue. The gap between the two
                // states must be obvious.
                base = tintOn
                    ? UIColor(hue: h,
                              saturation: max(sat, 0.7),
                              brightness: min(max(bri, 0.45), 0.85),
                              alpha: 1)
                    : UIColor(hue: h,
                              saturation: sat * 0.12,
                              brightness: bri,
                              alpha: 1)
            } else {
                base = tintOn ? iconTint : .secondaryLabel
            }
            let color = base.resolvedColor(
                with: (controller as? UIViewController)?.traitCollection ?? .current)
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
        if nav.rightBarButtonItems != nil, let icon {
            // Icon doubles as the official title-menu entry
            // (PiP lives there); clearing the title without
            // this would leave the menu unreachable. Bottom-bar
            // mode has no icon and keeps title + menu as-is.
            let button = UIButton(type: .custom)
            button.setBackgroundImage(icon, for: .normal)
            button.layer.cornerRadius = 7
            button.clipsToBounds = true
            button.widthAnchor.constraint(
                equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(
                equalToConstant: 28).isActive = true
            button.showsMenuAsPrimaryAction = true
            button.menu = UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak nav] done in
                    done(nav?.titleMenuProvider?([])?.children ?? [])
                }
            ])
            let item = UIBarButtonItem(customView: button)
            if #available(iOS 26.0, *) {
                item.hidesSharedBackground = true
            }
            nav.leftBarButtonItem = item
            vc.title = nil
            nav.title = nil
        }
        // Reload the items so the bar actually picks up the
        // custom views, and mark this controller styled so
        // syncWindowBar stops guessing from bar geometry.
        let left = nav.leftBarButtonItems
        let right = nav.rightBarButtonItems
        nav.leftBarButtonItems = nil
        nav.rightBarButtonItems = nil
        nav.leftBarButtonItems = left
        nav.rightBarButtonItems = right
        objc_setAssociatedObject(
            controller, &styledKey, true,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }


    /// Windowed apps float above full-screen ones until the
    /// user minimizes them manually (upstream minimize/PiP set
    /// view.isHidden). Keep the actual z-order, not the
    /// recency list: tapping a window raises it without
    /// updating that list.
    /// App maximized from its own window bar: stays above
    /// floating windows until a card switch, minimize, or
    /// shrink clears it. Card-switched full-screen apps have
    /// no pin and sit below floating windows.
    static var pinnedFrontUUID: String?
    static var lastThumbPixels = ""
    static var mirrorStatus = ""
    static var lastCardSwitchUUID: String?
    static var lastCardSwitchAt: Date?
    static var lastZAction = ""
    static func timeStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }

    static func raiseFloatingWindows() {
        let entries = RunningApps.shared.liveEntries()
        let views = entries.compactMap { $0.view }
        guard let host = views.first?.superview else { return }
        func visible(_ v: UIView) -> Bool {
            views.contains(v) && !v.isHidden && v.alpha > 0.1
        }
        let floating = host.subviews.filter {
            visible($0) && !isMaximized($0)
        }
        if let lowest = floating.first,
           let i = host.subviews.firstIndex(of: lowest) {
            let covering = host.subviews.dropFirst(i + 1)
                .filter { visible($0) && isMaximized($0) }
            if !covering.isEmpty {
                // Move the covering full-screen views below
                // the floating windows instead of raising the
                // floating ones: reordering a floating guest
                // makes its content redraw bottom-up, while
                // the full-screen app absorbing the reorder
                // is barely noticeable.
                UIView.performWithoutAnimation {
                    covering.forEach {
                        host.insertSubview($0, belowSubview: lowest)
                    }
                }
                /* diagnostics
                let names = entries
                    .filter { $0.view.map(covering.contains) ?? false }
                    .map(\.name).joined(separator: ",")
                lastZAction = "lower " + names + " "
                    + Self.timeStamp()
                */
            }
        }
        if let pin = pinnedFrontUUID {
            if let entry = entries.first(where: { $0.uuid == pin }),
               let view = entry.view, visible(view),
               isMaximized(view) {
                if host.subviews.last !== view {
                    UIView.performWithoutAnimation {
                        host.bringSubviewToFront(view)
                    }
                    // lastZAction = "pin " + entry.name + " "
                    //     + Self.timeStamp()
                }
            } else {
                pinnedFrontUUID = nil
            }
        }
    }

    /// Switching back to a PiP app: stop PiP first, otherwise
    /// unhiding can leave a blank/stuck window.
    private static func isPiP(_ controller: NSObject) -> Bool {
        let check = NSSelectorFromString("isPiPWithDecoratedVC:")
        guard let cls = NSClassFromString("PiPManager") as AnyObject?,
              cls.responds(to: NSSelectorFromString("shared")),
              let pip = cls.perform(NSSelectorFromString("shared"))?
                  .takeUnretainedValue() as? NSObject,
              pip.responds(to: check)
        else { return false }
        typealias Fn = @convention(c)
            (AnyObject, Selector, AnyObject) -> Bool
        return unsafeBitCast(pip.method(for: check), to: Fn.self)(
            pip, check, controller)
    }

    /// Minimized windows keep their scene foreground upstream,
    /// so video keeps playing audio. Flip the scene to
    /// background while hidden (never for PiP), restore on
    /// return. Called on the strip refresh tick.
    static func syncForeground(_ entry: RunningAppEntry) {
        let update = NSSelectorFromString("updateSettingsWithBlock:")
        guard let view = entry.view,
              let c = controller(of: view),
              c.responds(to: NSSelectorFromString("appSceneVC")),
              let app = c.safeValue("appSceneVC") as? NSObject,
              app.responds(to: NSSelectorFromString("presenter")),
              let presenter = app.safeValue("presenter")
                  as? NSObject,
              presenter.responds(to: NSSelectorFromString("scene")),
              let scene = presenter.safeValue("scene")
                  as? NSObject,
              scene.responds(to: NSSelectorFromString("settings")),
              let settings = scene.safeValue("settings")
                  as? NSObject,
              settings.responds(
                  to: NSSelectorFromString("isForeground")),
              scene.responds(to: update)
        else { return }
        let pause = view.isHidden && !isPiP(c)
            && minimizedUUIDs.contains(entry.uuid)
        guard pause || paused.contains(entry.uuid),
              settings.safeValue("foreground") as? Bool == pause
        else { return }
        let block: @convention(block) (NSObject) -> Void = {
            // LCABLog.add("foreground block pause=\(pause ? 1 : 0)")
            if $0.responds(
                to: NSSelectorFromString("setForeground:")) {
                $0.safeSet(!pause, "foreground")
            }
        }
        // Write the scene directly: appSceneVC's
        // updateSettingsWithBlock only keeps the frame on
        // the hostingController path, dropping foreground.
        _ = scene.perform(update, with: block)
        // Self.lastZAction = (pause ? "fgpause " : "fgresume ")
        //     + entry.name + " " + Self.timeStamp()
        if pause { paused.insert(entry.uuid) }
        else { paused.remove(entry.uuid) }
    }

    static func prunePaused(liveUUIDs: Set<String>) {
        paused.formIntersection(liveUUIDs)
    }

    private static func stopPiPIfNeeded(_ view: UIView) {
        let delegate = NSSelectorFromString("_viewDelegate")
        let check = NSSelectorFromString("isPiPWithDecoratedVC:")
        let stop = NSSelectorFromString("stopPiP")
        guard view.responds(to: delegate),
              let vc = view.perform(delegate)?
                .takeUnretainedValue() as? NSObject,
              let cls = NSClassFromString("PiPManager") as AnyObject?,
              cls.responds(to: NSSelectorFromString("shared")),
              let pip = cls.perform(NSSelectorFromString("shared"))?
                .takeUnretainedValue() as? NSObject,
              pip.responds(to: check), pip.responds(to: stop)
        else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
        let isPiP = unsafeBitCast(pip.method(for: check), to: Fn.self)
        if isPiP(pip, check, vc) {
            _ = pip.perform(stop)
        }
    }

    private func switchTo(_ entry: RunningAppEntry,
                          hero: Bool = false) {
        AutoTune.noteHit()
        Self.pinnedFrontUUID = nil
        Self.lastCardSwitchUUID = entry.uuid
        Self.lastCardSwitchAt = Date()
        Self.barRetry[entry.uuid] = nil
        guard let view = entry.view else {
            RunningApps.shared.unregister(uuid: entry.uuid)
            rebuildCards()
            return
        }
        RunningApps.shared.promote(uuid: entry.uuid)
        view.layer.removeAllAnimations()
        Self.stopPiPIfNeeded(view)
        view.isHidden = false
        view.alpha = 1
        view.transform = .identity
        // Keep floating windows on top throughout: insert a
        // full-screen target below them instead of bringing
        // it to front and re-raising them (visible jump).
        if Self.isMaximized(view),
           let superview = view.superview {
            let floating = RunningApps.shared.liveEntries()
                .compactMap { $0.view }
                .filter {
                    $0 !== view && !$0.isHidden
                        && !Self.isMaximized($0)
                        && $0.superview === superview
                }
            UIView.performWithoutAnimation {
                if let lowest = floating.min(by: {
                    superview.subviews.firstIndex(of: $0) ?? 0
                        < superview.subviews.firstIndex(of: $1) ?? 0
                }) {
                    superview.insertSubview(
                        view, belowSubview: lowest)
                } else {
                    superview.bringSubviewToFront(view)
                }
            }
        } else {
            view.superview?.bringSubviewToFront(view)
            Self.raiseFloatingWindows()
        }
        if let manager {
            EdgeDockAutoCollapse.collapse(manager)
        }
        // Hero: grow the tapped card to full screen while
        // the switcher background fades, instead of a plain
        // cross-fade. Skipped for windowed targets (they do
        // not fill the screen) and Reduce Motion.
        if hero, isOpen, Self.isMaximized(view),
           !UIAccessibility.isReduceMotionEnabled,
           let root = rootViewController?.view,
           let card = cards.first(where: {
               $0.entryUUID == entry.uuid
           }),
           let hero = card.innerView.snapshotView(
               afterScreenUpdates: false) {
            hero.frame = card.innerView.convert(
                card.innerView.bounds, to: root)
            hero.layer.cornerRadius =
                62 * 0.685
            hero.clipsToBounds = true
            root.addSubview(hero)
            // Keep isOpen true until the hero completes:
            // clearing it here lets the strip's 0.3s tick
            // run raise/bar/foreground sync mid-animation,
            // which re-activates floating guests and makes
            // their content refresh bottom-up after reveal.
            // dismiss() in the completion clears it.
            UIView.animate(
                withDuration: CardStyle.current == .iosStack
                    ? 0.4 : 0.38, delay: 0,
                usingSpringWithDamping: 0.9,
                initialSpringVelocity: 0,
                options: .allowUserInteraction,
                animations: {
                    hero.frame = root.bounds
                    hero.layer.cornerRadius =
                        62
                    for sub in root.subviews where sub !== hero {
                        sub.alpha = 0
                    }
                }, completion: { _ in
                    // Settle floating windows on top before
                    // the switcher goes away, instead of the
                    // 0.3s tick raising them visibly after.
                    Self.raiseFloatingWindows()
                    self.dismiss(animated: false)
                })
            // Cross-fade the (lower-res) hero into the real
            // sharp app underneath during the last stretch.
            UIView.animate(
                withDuration: 0.18, delay: 0.2,
                options: .allowUserInteraction) {
                hero.alpha = 0
            }
            return
        }
        dismiss()
    }

    private func close(_ entry: RunningAppEntry) {
        // Stack close: the neighbour slides into the
        // vacated focus spot with a spring (native
        // refill). Capture every surviving card's screen
        // position first; rebuildCards recreates the card
        // views, so continuity is restored by hand below.
        let isStack = CardStyle.current == .iosStack
        let stride = pageStride
        let oldOffsetX = scrollView?.contentOffset.x ?? 0
        let focusIndex = cards.isEmpty ? 0 : max(0, min(
            cards.count - 1,
            Int((oldOffsetX / max(stride, 1)).rounded())))
        let closedIndex = entries.firstIndex {
            $0.uuid == entry.uuid
        } ?? focusIndex
        var oldVisual: [String: (centerX: CGFloat,
                                 centerY: CGFloat,
                                 transform: CGAffineTransform,
                                 alpha: CGFloat)] = [:]
        for card in cards
        where card.entryUUID != entry.uuid && !card.isHidden {
            oldVisual[card.entryUUID] = (
                card.center.x - oldOffsetX,
                card.center.y, card.transform, card.alpha)
        }
        // Detach from `cards` only: rebuildCards leaves it in
        // place, with the same superview and zPosition.
        let leaving = cards.first { $0.entryUUID == entry.uuid }
        if let leaving {
            cards.removeAll { $0 === leaving }
            leaving.isUserInteractionEnabled = false
            // Stay in its own layer while flying out: the
            // refill cards are rebuilt after it, so at the
            // same zPosition they would cover it and it
            // would look pinned to the bottom layer. Half
            // a step up keeps it above its own layer and
            // below the next one.
            leaving.layer.zPosition += 0.5
            UIView.animate(
                withDuration: 0.22, delay: 0,
                options: .curveEaseIn,
                animations: { leaving.animateUpAndOut() },
                completion: { _ in leaving.removeFromSuperview() })
        }
        // Keep it still on screen when the offset changes.
        defer {
            if let scrollView {
                leaving?.center.x +=
                    scrollView.contentOffset.x - oldOffsetX
            }
        }
        terminate(entry)
        RunningApps.shared.unregister(uuid: entry.uuid)
        if RunningApps.shared.liveEntries().isEmpty {
            dismiss()
            return
        }
        rebuildCards()
        guard let scrollView, !cards.isEmpty else { return }
        // Refill target: closing the focused card takes
        // the left neighbour, except when two cards remain
        // (right neighbour) or one remains (centred,
        // p = 0). Closing a side card keeps focus on the
        // same app.
        let remaining = cards.count
        let target: Int
        if remaining == 1 {
            target = 0
        } else if closedIndex != focusIndex {
            target = max(0, min(remaining - 1,
                focusIndex - (closedIndex < focusIndex
                    ? 1 : 0)))
        } else if remaining == 2 {
            target = min(closedIndex, remaining - 1)
        } else {
            target = max(closedIndex - 1, 0)
        }
        stopSnap()
        // Flat keeps the offset rebuildCards restored.
        if isStack {
            scrollView.contentOffset = CGPoint(
                x: CGFloat(target) * stride, y: 0)
        }
        updateScrollEffects()
        // Start each surviving card where it was on screen,
        // then spring to the refilled layout. Cards that
        // were off-screen fade in at their target.
        var targets: [(card: SwitcherCardView,
                       center: CGPoint,
                       transform: CGAffineTransform)] = []
        for card in cards where !card.isHidden {
            targets.append((card, card.center, card.transform))
            if let old = oldVisual[card.entryUUID] {
                card.center = CGPoint(
                    x: old.centerX + scrollView.contentOffset.x,
                    y: old.centerY)
                card.transform = old.transform
                card.alpha = old.alpha
            } else {
                card.alpha = 0
            }
        }
        UIView.animate(
            withDuration: 0.45, delay: 0,
            usingSpringWithDamping: 0.86,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction,
                      .beginFromCurrentState]) {
            for item in targets {
                item.card.center = item.center
                item.card.transform = item.transform
                item.card.alpha = 1
            }
        }
    }

    /// Terminate the guest via its window controller's official
    /// close path (same as the window bar's ✕ button). The exit
    /// hook skips the upstream CurlUp for manual closes.
    private func terminate(_ entry: RunningAppEntry) {
        Self.paused.remove(entry.uuid)
        Self.locked.remove(entry.uuid)
        guard let view = entry.view else { return }
        if let controller = Self.controller(of: view) {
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
        // The touch-up ending a long press (settings) must
        // not fall through to clearing.
        guard !clearLongPressed else { return }
        let entries = RunningApps.shared.liveEntries()
            .filter { !Self.locked.contains($0.uuid) }
        guard !entries.isEmpty else { return }
        // No confirmation: clear immediately, keeping the
        // staggered fly-out animation.
        let targets = cards.filter {
            !Self.locked.contains($0.entryUUID)
        }
        for (index, card) in targets.enumerated() {
            UIView.animate(
                withDuration: 0.3,
                delay: Double(index) * 0.05,
                options: [.curveEaseIn]) {
                card.animateUpAndOut()
            }
        }
        let total = 0.3 + Double(max(targets.count - 1, 0)) * 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + total) {
            [weak self] in
            guard let self else { return }
            for entry in entries {
                self.terminate(entry)
                RunningApps.shared.unregister(uuid: entry.uuid)
            }
            if Self.locked.isEmpty {
                self.dismiss(animated: false)
            } else {
                // Keep locked cards as-is (no rebuild, so
                // their size/scale does not jump); just
                // drop cleared cards.
                for card in targets {
                    card.removeFromSuperview()
                }
                self.cards.removeAll {
                    !Self.locked.contains($0.entryUUID)
                }
                self.entries = RunningApps.shared
                    .liveEntries()
                // Locked cards stay exactly where they
                // are: no re-layout, no offset change.
            }
        }
    }
    @objc private func minimizeAllTapped() {
        RunningApps.shared.promoteFrontFullscreen()
        if let manager {
            let selector = NSSelectorFromString(
                "minimizeAllWindowsWithExcept:")
            if manager.responds(to: selector) {
                UIView.performWithoutAnimation {
                    _ = manager.perform(selector, with: nil)
                }
                // Strip the upstream shrink/fade so windows
                // vanish instantly instead of animating out.
                for entry in RunningApps.shared.liveEntries() {
                    Self.minimizedUUIDs.insert(entry.uuid)
                    guard let view = entry.view else { continue }
                    view.layer.removeAllAnimations()
                    view.transform = .identity
                    view.alpha = 1
                    view.isHidden = true
                }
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

    override var prefersStatusBarHidden: Bool { true }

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
    var onLock: (() -> Void)?
    var entryUUID: String { entry.uuid }
    var isLocked = false {
        didSet {
            lockIcon.isHidden = !isLocked
            if isLocked, !oldValue {
                lockIcon.transform = CGAffineTransform(
                    scaleX: 0.4, y: 0.4)
                UIView.animate(
                    withDuration: 0.35, delay: 0,
                    usingSpringWithDamping: 0.5,
                    initialSpringVelocity: 0) {
                    self.lockIcon.transform = .identity
                }
            }
        }
    }
    private let lockIcon = UIImageView(
        image: UIImage(
            systemName: "lock.fill",
            withConfiguration: UIImage.SymbolConfiguration(
                pointSize: 30, weight: .semibold)))
    let innerView = UIView()

    private let entry: RunningAppEntry
    private let faceImageView = UIImageView()
    private let iconView = UIImageView()
    private let nameLabel = UILabel()
    private let headerIconView = UIImageView()
    private let headerNameLabel = UILabel()
    private let dimView = UIView()
    static var snapshots: [String: UIView] = [:]
    private var snapshot: UIView?
    private var thumbLoaded = false
    private var thumbLoading = false
    private var thumbMissing = false
    private var generation = 0
    private let gradientLayer = CAGradientLayer()

    init(entry: RunningAppEntry) {
        self.entry = entry
        super.init(frame: .zero)
        innerView.layer.cornerRadius = 62
        innerView.layer.cornerCurve = .continuous
        innerView.layer.masksToBounds = true
        innerView.backgroundColor = UIColor(white: 0.14, alpha: 1)
        layer.shadowColor = UIColor.black.cgColor
        // Configured once; re-blurring a full-screen shadow
        // every frame was part of the scroll stutter.
        layer.shadowOpacity = 0.35
        layer.shadowRadius = 20 / 0.685
        layer.shadowOffset = .zero
        innerView.layer.borderWidth = 0.5
        innerView.layer.borderColor = UIColor.white
            .withAlphaComponent(0.18).cgColor
        addSubview(innerView)
        lockIcon.tintColor = .white
        lockIcon.layer.shadowColor = UIColor.black.cgColor
        lockIcon.layer.shadowOpacity = 0.55
        lockIcon.layer.shadowRadius = 4
        lockIcon.layer.shadowOffset = .zero
        lockIcon.contentMode = .center
        lockIcon.isHidden = true
        addSubview(lockIcon)

        gradientLayer.colors = [
            UIColor(white: 0.22, alpha: 1).cgColor,
            UIColor(white: 0.08, alpha: 1).cgColor,
        ]
        innerView.layer.addSublayer(gradientLayer)

        faceImageView.contentMode = .scaleAspectFill
        faceImageView.clipsToBounds = true
        // Full-screen capture shown at ~275pt: trilinear
        // minification keeps text edges from shimmering.
        faceImageView.layer.minificationFilter = .trilinear
        faceImageView.layer.contentsScale =
            UIScreen.main.scale
        innerView.addSubview(faceImageView)
        dimView.backgroundColor = .black
        dimView.alpha = 0
        dimView.isUserInteractionEnabled = false
        innerView.addSubview(dimView)

        iconView.contentMode = .scaleAspectFit
        iconView.layer.cornerRadius = 22
        iconView.layer.masksToBounds = true
        innerView.addSubview(iconView)

        nameLabel.text = entry.name
        nameLabel.textColor = .white
        nameLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        nameLabel.textAlignment = .center
        innerView.addSubview(nameLabel)

        headerIconView.contentMode = .scaleAspectFit
        headerIconView.layer.cornerRadius = 6 / 0.685
        headerIconView.layer.masksToBounds = true
        addSubview(headerIconView)
        headerNameLabel.text = entry.name
        headerNameLabel.textColor = .white
        headerNameLabel.font = .systemFont(
            ofSize: 15 / 0.685, weight: .semibold)
        // Text shadow, not a layer shadow (no offscreen pass).
        headerNameLabel.shadowColor =
            UIColor.black.withAlphaComponent(0.55)
        headerNameLabel.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(headerNameLabel)

        faceImageView.isHidden = true
        iconView.image = AppIconLoader.icon(appName: entry.name)
        headerIconView.image = iconView.image


        // Host preview fallback: snapshotView may carry the
        // remote scene; minimized windows reuse the last frame.
        if faceImageView.isHidden {
            if let v = entry.view, !v.isHidden,
               CardSwitcher.isMaximized(v),
               let c = CardSwitcher.controller(of: v),
               let scene = c.safeValue("appSceneVC")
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

        // Synchronous cache hit only; async decode is
        // deferred until the card is near the focus, so
        // far cards hold no full-size bitmap.
        if let cached = ThumbnailStore.cachedImage(
            uuid: entry.uuid) {
            applyThumbnail(cached)
        }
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

    private func applyThumbnail(_ image: UIImage) {
        faceImageView.image = image
        faceImageView.isHidden = false
        iconView.isHidden = true
        nameLabel.isHidden = true
        snapshot?.removeFromSuperview()
        snapshot = nil
        thumbLoaded = true
    }

    /// Load when near the focus card; far cards stay on
    /// the icon placeholder to bound decoded memory.
    func loadThumbnailIfNeeded() {
        guard !thumbLoaded, !thumbLoading, !thumbMissing
        else { return }
        if let cached = ThumbnailStore.cachedImage(
            uuid: entry.uuid) {
            applyThumbnail(cached)
            return
        }
        thumbLoading = true
        let uuid = entry.uuid
        let gen = generation
        DispatchQueue.global(qos: .userInitiated).async {
            [weak self] in
            let image = ThumbnailStore.image(uuid: uuid)
            DispatchQueue.main.async {
                guard let self, gen == self.generation
                else { return }
                self.thumbLoading = false
                if let image {
                    self.applyThumbnail(image)
                } else {
                    // No thumbnail on disk: do not retry
                    // every scroll frame.
                    self.thumbMissing = true
                }
            }
        }
    }

    func unloadThumbnail() {
        generation += 1
        thumbLoading = false
        guard thumbLoaded else { return }
        thumbLoaded = false
        faceImageView.image = nil
        faceImageView.isHidden = true
        iconView.isHidden = false
        nameLabel.isHidden = false
    }

    func reloadThumbnail() {
        generation += 1
        thumbLoading = false
        thumbMissing = false
        thumbLoaded = false
        if !isHidden { loadThumbnailIfNeeded() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        innerView.frame = bounds
        gradientLayer.frame = bounds
        faceImageView.frame = bounds
        dimView.frame = bounds
        snapshot?.frame = innerView.bounds
        let iconSize: CGFloat = 96
        iconView.frame = CGRect(
            x: (bounds.width - iconSize) / 2,
            y: bounds.height / 2 - iconSize / 2 - 24,
            width: iconSize, height: iconSize)
        nameLabel.frame = CGRect(
            x: 16, y: iconView.frame.maxY + 16,
            width: bounds.width - 32, height: 24)
        // Centered on the card's top-right corner arc
        // (radius 62 in card coordinates); the 30pt glyph
        // renders at ~21pt after the 0.685 card scale.
        lockIcon.frame = CGRect(
            x: bounds.width - 81, y: 43, width: 38, height: 38)
        // Header lives inside the scaled card. Metrics use the
        // nominal scale so scrolling never relayouts it.
        let k: CGFloat = 1 / 0.685
        headerIconView.frame = CGRect(
            x: 24 * k, y: -33 * k, width: 25 * k, height: 25 * k)
        headerNameLabel.frame = CGRect(
            x: 57 * k, y: -33 * k,
            width: max(bounds.width - 57 * k, 0), height: 25 * k)
        // Stack cards overlap heavily; only the left edge
        // shadow is visible, so shrink the shadow path to
        // a left strip to cut blur area. Flat restores the
        // full-card path.
        if CardStyle.current == .iosStack {
            layer.shadowPath = UIBezierPath(
                roundedRect: CGRect(
                    x: 0, y: 0, width: 124,
                    height: bounds.height),
                cornerRadius: 62).cgPath
        } else {
            layer.shadowPath = UIBezierPath(
                roundedRect: bounds, cornerRadius: 62).cgPath
        }
    }

    /// Per-frame update: compositor-only properties.
    func apply(p: CGFloat, scale: CGFloat, dim: CGFloat, z: CGFloat) {
        transform = CGAffineTransform(scaleX: scale, y: scale)
        alpha = 1
        layer.zPosition = z
        dimView.alpha = dim
        headerNameLabel.alpha = min(1, max(0,
            (0.7 - abs(p)) / 0.35))
    }

    @objc private func cardTapped() { onTap?() }

    @objc private func cardHeld(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        onHold?()
    }

    private var panBaseTransform: CGAffineTransform = .identity
    private var panBaseAlpha: CGFloat = 1

    @objc private func cardPanned(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: superview)
        switch gesture.state {
        case .began:
            panBaseTransform = transform
            panBaseAlpha = alpha
        case .changed:
            // Pull-down gets rubber-band resistance instead
            // of a hard 40pt stop.
            let dy = translation.y < 0 ? translation.y
                : 40 * (1 - 1 / (translation.y / 80 + 1))
            // Stack cards are scaled ~0.685; divide so the
            // card follows the finger 1:1 on screen.
            // Translation is concatenated after the scale, so
            // it is already in screen points.
            let follow = dy
            transform = panBaseTransform.concatenating(
                CGAffineTransform(translationX: 0, y: follow))
            alpha = max(0.35, panBaseAlpha * (1 + dy / 320))
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: superview).y
            if gesture.state == .ended, translation.y > 90 {
                UIImpactFeedbackGenerator(style: .rigid)
                    .impactOccurred()
                // Toggle after the spring-back finishes so the
                // rebuild does not cut the animation.
                let lock = onLock
                let ended = onPanEnded
                onPanEnded = { [weak self] in
                    self?.onPanEnded = ended
                    ended?(); lock?()
                }
            }
            let closeDistance: CGFloat = -150
            let closeVelocity: CGFloat = -800
            if translation.y < closeDistance
                || velocity < closeVelocity {
                animateOutAndClose()
            } else {
                // Spring back carrying the release velocity
                // (signed, normalized by remaining distance).
                let distance = -(transform.ty - panBaseTransform.ty)
                let initial = abs(distance) > 1
                    ? max(-10, min(velocity / distance, 10)) : 0
                UIView.animate(
                    withDuration: 0.3, delay: 0,
                    usingSpringWithDamping: 0.85,
                    initialSpringVelocity: initial,
                    options: .allowUserInteraction) {
                    self.transform = self.panBaseTransform
                    self.alpha = self.panBaseAlpha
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
        // close() animates this card away itself.
        onClose?()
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


/// Watches decorated controllers' isMaximized so a window
/// bar appears the moment an app shrinks to a window.
final class MaximizedObserver: NSObject {
    static let shared = MaximizedObserver()

    override func observeValue(
        forKeyPath keyPath: String?, of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?) {
        guard keyPath == "isMaximized",
              let controller = object as? NSObject,
              (change?[.newKey] as? Bool) == false
        else { return }
        DispatchQueue.main.async {
            guard let entry = RunningApps.shared.liveEntries()
                .first(where: {
                    CardSwitcher.controller(of: $0.view)
                        === controller
                }) else { return }
            _ = controller.perform(NSSelectorFromString(
                "updateVerticalConstraints"))
            CardSwitcher.styleBarNow(entry)
            // CardSwitcher.lastZAction =
            //     "bar-now " + entry.name + " "
            //     + CardSwitcher.timeStamp()
        }
    }
}


private final class CardScrollView: UIScrollView {
    override func hitTest(
        _ point: CGPoint, with event: UIEvent?
    ) -> UIView? {
        guard !isHidden, alpha > 0.01,
              isUserInteractionEnabled else { return nil }
        for sub in subviews.sorted(by: {
            $0.layer.zPosition > $1.layer.zPosition
        }) {
            let p = sub.convert(point, from: self)
            if let hit = sub.hitTest(p, with: event) {
                return hit
            }
        }
        return self.point(inside: point, with: event)
            ? self : nil
    }
}
