import UIKit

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
        guard faceImageView.image != nil else { return }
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
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds, cornerRadius: 62).cgPath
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
    /// Release velocity of the swipe-up close, so the
    /// fly-out continues at finger speed instead of
    /// restarting from rest (easeIn from 0 read as a
    /// stutter right at release).
    var leavingVelocity: CGFloat = 0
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
                leavingVelocity = velocity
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


