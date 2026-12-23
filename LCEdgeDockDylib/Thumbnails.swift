import ObjectiveC
import UIKit

// Card thumbnails. The host cannot snapshot a multitask guest's
// remote scene (drawHierarchy yields a blank white image; iOS's
// own switcher thumbnails come from SpringBoard, which a plugin
// inside LiveContainer cannot reach). Instead, the copy of this
// dylib loaded inside each multitask guest snapshots its own
// window on demand (entry-strip tap, or resigning active) and
// writes a JPEG into the shared app-group container — one cache
// slot per app, overwritten on each capture — where the
// host-side switcher reads it.

enum ThumbnailStore {
    static func directory() -> URL? {
        // Guest: derive from our own container path, which is
        // .../LiveContainer/Data/Application/<uuid> (or
        // .../Containers/<uuid> under the same LiveContainer
        // folder). This avoids app-group resolution differences
        // between host and guest processes.
        let env = ProcessInfo.processInfo.environment
        for key in ["LP_HOME_PATH", "HOME"] {
            guard let value = env[key] else { continue }
            let components = value.split(separator: "/").map(String.init)
            if let index = components.lastIndex(of: "LiveContainer") {
                let base = "/" + components[...index].joined(separator: "/")
                return URL(fileURLWithPath: base).appendingPathComponent(
                    "LCAdvancedBackground/thumbs", isDirectory: true)
            }
        }
        guard let group = appGroupPath() else { return nil }
        return group.appendingPathComponent(
            "LiveContainer/LCAdvancedBackground/thumbs", isDirectory: true)
    }

    static func fileURL(uuid: String) -> URL? {
        directory()?.appendingPathComponent(
            "\(uuid.uppercased()).jpg")
    }

    /// Every plausible shared location; guest writes to all it
    /// can, host reads from whichever has the file. Path
    /// resolution differs between host and guest processes, so
    /// a single guessed directory proved unreliable.
    static func directories() -> [URL] {
        var result: [URL] = []
        if let primary = directory() { result.append(primary) }
        if let group = appGroupPath() {
            result.append(group.appendingPathComponent(
                "LiveContainer/LCAdvancedBackground/thumbs",
                isDirectory: true))
            result.append(group.appendingPathComponent(
                "LCAdvancedBackground/thumbs", isDirectory: true))
        }
        let env = ProcessInfo.processInfo.environment
        for key in ["LP_HOME_PATH", "HOME", "LC_HOME_PATH"] {
            guard let value = env[key] else { continue }
            let components = value.split(separator: "/")
                .map(String.init)
            if let index = components.lastIndex(of: "LiveContainer") {
                let base = "/" + components[...index]
                    .joined(separator: "/")
                result.append(URL(fileURLWithPath: base)
                    .appendingPathComponent(
                        "LCAdvancedBackground/thumbs",
                        isDirectory: true))
            }
        }
        var seen = Set<String>()
        return result.filter { seen.insert($0.path).inserted }
    }

    static let captureNotification =
        "com.john.lcadvancedbackground.captureNow"

    /// Ask the frontmost guest to snapshot itself right now.
    static func requestCapture() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(captureNotification as CFString),
            nil, nil, true)
    }

    static func image(uuid: String) -> UIImage? {
        var candidates = directories()
        if let group = appGroupPath() {
            candidates.append(group.appendingPathComponent(
                "LiveContainer/Data/Application/\(uuid.uppercased())"
                + "/Documents", isDirectory: true))
        }
        for directory in candidates {
            for name in [uuid.uppercased(), uuid.lowercased()] {
                let url = directory
                    .appendingPathComponent("\(name).jpg")
                if let data = try? Data(contentsOf: url),
                   let image = UIImage(data: data) {
                    return image
                }
            }
        }
        return systemSnapshot(uuid: uuid)
    }

    /// UIKit's own app-switcher snapshot, written into the
    /// guest container (Library/Caches/Snapshots or SplashBoard)
    /// when the app backgrounds. The host can read the guest
    /// container directly, no guest cooperation needed.
    /// Guest container roots LiveContainer itself searches for a
    /// container UUID (app-group, Containers and Documents
    /// variants); snapshots may live under any of them.
    static func guestContainerRoots(uuid: String) -> [URL] {
        var roots: [URL] = []
        if let group = appGroupPath() {
            for base in [
                "LiveContainer/Data/Application/\(uuid.uppercased())",
                "LiveContainer/Data/\(uuid.uppercased())",
                "LiveContainer/Containers/\(uuid.uppercased())",
                "Containers/\(uuid.uppercased())",
            ] {
                roots.append(group.appendingPathComponent(
                    base, isDirectory: true))
            }
        }
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            roots.append(URL(fileURLWithPath: home)
                .appendingPathComponent(
                    "Documents/Data/Application/\(uuid.uppercased())",
                    isDirectory: true))
        }
        var seen = Set<String>()
        return roots.filter { seen.insert($0.path).inserted }
    }

    /// Snapshot image files found under the guest container,
    /// newest first; also feeds the diagnostics strip so a
    /// screenshot shows whether any snapshot exists at all.
    static func systemSnapshotCandidates(uuid: String) -> [URL] {
        var candidates: [(Date, URL)] = []
        for root in guestContainerRoots(uuid: uuid) {
            for sub in ["Library/Caches/Snapshots",
                        "Library/SplashBoard",
                        "Library/Caches/SplashBoard"] {
                let dir = root.appendingPathComponent(
                    sub, isDirectory: true)
                guard let enumerator = FileManager.default
                    .enumerator(at: dir,
                                includingPropertiesForKeys:
                                    [.contentModificationDateKey])
                else { continue }
                for case let url as URL in enumerator {
                    let ext = url.pathExtension.lowercased()
                    guard ["png", "jpg", "jpeg", "ktx"]
                        .contains(ext) else { continue }
                    let date = (try? url.resourceValues(
                        forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    candidates.append((date, url))
                }
            }
        }
        return candidates.sorted(by: { $0.0 > $1.0 }).map(\.1)
    }

    static func systemSnapshot(uuid: String) -> UIImage? {
        for url in systemSnapshotCandidates(uuid: uuid) {
            if let data = try? Data(contentsOf: url),
               let image = UIImage(data: data),
               !ThumbnailCapture.isUniformImage(image) {
                return image
            }
        }
        return nil
    }

    static func status(uuid: String) -> String? {
        var candidates = directories()
        if let group = appGroupPath() {
            candidates.append(group.appendingPathComponent(
                "LiveContainer/Data/Application/\(uuid.uppercased())"
                + "/Documents", isDirectory: true))
            candidates.append(group.appendingPathComponent(
                "LiveContainer/Data/\(uuid.uppercased())/Documents",
                isDirectory: true))
        }
        for directory in candidates {
            let url = directory.appendingPathComponent(
                "\(uuid.uppercased()).status.txt")
            if let text = try? String(contentsOf: url,
                                       encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    static func writeStatus(_ text: String, uuid: String) {
        var targets = directories()
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            targets.append(URL(fileURLWithPath: home)
                .appendingPathComponent("Documents",
                                        isDirectory: true))
        }
        for directory in targets {
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            try? text.write(
                to: directory.appendingPathComponent(
                    "\(uuid.uppercased()).status.txt"),
                atomically: true, encoding: .utf8)
        }
    }

    static func purgeAll() {
        for directory in directories() {
            let files = (try? FileManager.default
                .contentsOfDirectory(atPath: directory.path)) ?? []
            for file in files where file.hasSuffix(".jpg") {
                try? FileManager.default.removeItem(
                    at: directory.appendingPathComponent(file))
            }
        }
    }

    static func save(_ image: UIImage, uuid: String) {
        guard let data = image.jpegData(compressionQuality: 0.65)
        else { return }
        var targets = directories()
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            targets.append(URL(fileURLWithPath: home)
                .appendingPathComponent("Documents",
                                        isDirectory: true))
        }
        for directory in targets {
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            try? data.write(
                to: directory.appendingPathComponent(
                    "\(uuid.uppercased()).jpg"),
                options: [.atomic])
        }
    }

    /// Real app-group container, asked from LiveContainer itself
    /// when possible (its guest hook redirects hardcoded group IDs
    /// to an empty folder).
    static func appGroupPath() -> URL? {
        for (className, selectorName) in [("LCSharedUtils", "appGroupPath"),
                                          ("NSUserDefaults", "lcAppGroupPath")] {
            guard let cls = NSClassFromString(className) else { continue }
            let selector = NSSelectorFromString(selectorName)
            guard let method = class_getClassMethod(cls, selector)
            else { continue }
            typealias IMP = @convention(c) (AnyClass, Selector)
                -> Unmanaged<AnyObject>?
            let imp = unsafeBitCast(
                method_getImplementation(method), to: IMP.self)
            guard let object = imp(cls, selector)?.takeUnretainedValue()
            else { continue }
            if let url = object as? URL { return url }
            if let path = object as? String, !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier:
                "group.com.kdt.livecontainer")
    }
}

/// Runs inside a multitask guest process only.
final class ThumbnailCapture: NSObject {
    static let shared = ThumbnailCapture()

    private var started = false
    private var uuid: String?

    private override init() { super.init() }

    func start() {
        guard !started else { return }
        started = true
        uuid = Self.dataUUID()
        guard let uuid else { return }
        ThumbnailStore.writeStatus(
            "已注入,等待捕获 uuid=\(uuid.prefix(8))", uuid: uuid)

        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(captureSoon),
            name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(
            self, selector: #selector(captureSoon),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        // Capture on demand: the host posts a Darwin notification
        // the instant the entry strip is tapped, and only the
        // active (frontmost) guest answers, overwriting its
        // thumbnail cache slot. willResignActive above covers
        // leaving the app by other routes.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let capture = Unmanaged<ThumbnailCapture>
                    .fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { capture.capture() }
            },
            ThumbnailStore.captureNotification as CFString,
            nil, .deliverImmediately)
        captureSoon()
        // Periodic refresh keeps the slot current even if a
        // trigger is missed; overwritten in place each time.
        Timer.scheduledTimer(withTimeInterval: 4, repeats: true) {
            [weak self] _ in self?.capture()
        }
    }

    @objc private func captureSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.capture()
        }
    }

    func capture() {
        // No applicationState gate: a multitask guest's scene
        // state does not reliably read .active, and every guest
        // writing its own slot is exactly what we want.
        guard let uuid,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow })
                ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows }).first,
              window.bounds.width > 0
        else { return }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 360 / window.bounds.width
        let renderer = UIGraphicsImageRenderer(
            bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds,
                                 afterScreenUpdates: false)
        }
        var captured = image
        if Self.isUniformImage(captured) {
            // drawHierarchy can miss Metal/remote content;
            // rendering the layer tree is the fallback.
            let layerImage = renderer.image { context in
                window.layer.render(in: context.cgContext)
            }
            if !Self.isUniformImage(layerImage) {
                captured = layerImage
            }
        }
        ThumbnailStore.writeStatus(
            "已注入 uuid=\(uuid.prefix(8)) 窗口"
            + "\(Int(window.bounds.width))x"
            + "\(Int(window.bounds.height)) "
            + (Self.isUniformImage(captured)
               ? "截图空白" : "截图正常已写入"),
            uuid: uuid)
        guard !Self.isUniformImage(captured) else { return }
        ThumbnailStore.save(captured, uuid: uuid)
    }

    static func isUniformImage(_ image: UIImage) -> Bool {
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
        return maxValue - minValue < 10
    }

    /// The guest's data UUID appears in its container paths.
    private static func dataUUID() -> String? {
        let env = ProcessInfo.processInfo.environment
        let pattern = "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}"
            + "-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
        for key in ["LP_HOME_PATH", "HOME", "LC_HOME_PATH"] {
            guard let value = env[key],
                  let range = value.range(
                    of: pattern, options: .regularExpression)
            else { continue }
            return String(value[range]).uppercased()
        }
        return nil
    }
}

// MARK: - App icons (fallback card face)

enum AppIconLoader {
    private static var cache: [String: UIImage] = [:]

    static func icon(appName: String) -> UIImage? {
        if let cached = cache[appName] { return cached }
        for directory in applicationsDirectories() {
            guard let bundles = try? FileManager.default
                .contentsOfDirectory(at: directory,
                                     includingPropertiesForKeys: nil)
            else { continue }
            for bundle in bundles
            where bundle.pathExtension.lowercased() == "app" {
                guard matches(bundle: bundle, appName: appName),
                      let icon = icon(inBundle: bundle) else { continue }
                cache[appName] = icon
                return icon
            }
        }
        return nil
    }

    private static func applicationsDirectories() -> [URL] {
        var directories: [URL] = []
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            directories.append(URL(fileURLWithPath: home)
                .appendingPathComponent("Documents/Applications"))
        }
        if let group = ThumbnailStore.appGroupPath() {
            directories.append(group.appendingPathComponent(
                "LiveContainer/Applications"))
            directories.append(group.appendingPathComponent(
                "LiveContainer/Shared/Applications"))
        }
        return directories
    }

    private static func matches(bundle: URL, appName: String) -> Bool {
        if bundle.deletingPathExtension().lastPathComponent == appName {
            return true
        }
        guard let info = plist(at: bundle
            .appendingPathComponent("Info.plist")) else { return false }
        let names = [info["CFBundleDisplayName"] as? String,
                     info["CFBundleName"] as? String]
        return names.contains(appName)
    }

    private static func icon(inBundle bundle: URL) -> UIImage? {
        var candidates: [String] = []
        if let info = plist(at: bundle
            .appendingPathComponent("Info.plist")),
           let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            for file in files {
                candidates += ["\(file)@3x.png", "\(file)@2x.png",
                               "\(file).png"]
            }
        }
        candidates += ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png"]
        for candidate in candidates {
            let url = bundle.appendingPathComponent(candidate)
            if let image = UIImage(contentsOfFile: url.path) {
                return image
            }
        }
        return nil
    }

    private static func plist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)
        else { return nil }
        return object as? [String: Any]
    }
}

// MARK: - Liquid glass helper

enum Glass {
    static func makeView(cornerRadius: CGFloat) -> UIVisualEffectView {
        makeGlassView()
    }

    /// Transparent liquid-glass strip, same system material as
    /// the bottom buttons.
    static func makeStrip() -> UIVisualEffectView {
        // Capsule corners on a tall thin strip distort it;
        // a small fixed radius keeps the strip shape. Dark
        // tint so it stays visible on light backgrounds.
        let view = makeGlassView(capsule: false)
        view.contentView.backgroundColor = UIColor.black
            .withAlphaComponent(0.35)
        view.overrideUserInterfaceStyle = .dark
        return view
    }

    private static func makeGlassView(capsule: Bool = true)
        -> UIVisualEffectView {
        // Real Liquid Glass on iOS 26+, resolved at runtime so the
        // build SDK does not need to know the class; blur fallback.
        // A glass view's shape comes from UIView.cornerConfiguration,
        // not layer.cornerRadius: with only the layer set, UIKit
        // re-applies square corners and the material reads as a
        // grey rectangle instead of the system tab-bar capsule.
        // The fake border/shadow/highlight overlays are gone too —
        // they clipped against masksToBounds and muddied the glass;
        // the system material draws its own rim and shadow.
        if let effect = glassEffect() {
            let view = UIVisualEffectView(effect: effect)
            if capsule {
                applyCapsuleCorners(to: view)
            } else {
                view.layer.cornerRadius = 6
                view.layer.masksToBounds = true
            }
            return view
        }
        let view = UIVisualEffectView(
            effect: UIBlurEffect(style: .systemUltraThinMaterial))
        view.layer.cornerRadius = 28
        view.layer.masksToBounds = true
        view.layer.borderWidth = 0.8
        view.layer.borderColor = UIColor.white
            .withAlphaComponent(0.45).cgColor
        return view
    }

    /// `view.cornerConfiguration = .capsule()` via the runtime,
    /// since the deployment target predates the API.
    private static func applyCapsuleCorners(to view: UIView) {
        guard let configClass = NSClassFromString(
                "UICornerConfiguration") else { return }
        let capsuleSelector = NSSelectorFromString(
            "capsuleConfiguration")
        guard let method = class_getClassMethod(
                configClass, capsuleSelector) else { return }
        typealias IMP = @convention(c) (AnyClass, Selector)
            -> Unmanaged<AnyObject>?
        let imp = unsafeBitCast(
            method_getImplementation(method), to: IMP.self)
        guard let configuration = imp(configClass, capsuleSelector)?
            .takeUnretainedValue() else { return }
        let setter = NSSelectorFromString("setCornerConfiguration:")
        guard view.responds(to: setter) else { return }
        _ = view.perform(setter, with: configuration)
        view.clipsToBounds = false
    }

    private static func glassEffect() -> UIVisualEffect? {
        guard ProcessInfo.processInfo.operatingSystemVersion
                .majorVersion >= 26,
              let cls = NSClassFromString("UIGlassEffect")
        else { return nil }
        let allocSelector = NSSelectorFromString("alloc")
        guard let allocMethod = class_getClassMethod(cls, allocSelector)
        else { return nil }
        typealias AllocIMP = @convention(c) (AnyClass, Selector)
            -> Unmanaged<AnyObject>?
        let allocIMP = unsafeBitCast(
            method_getImplementation(allocMethod), to: AllocIMP.self)
        guard let allocated = allocIMP(cls, allocSelector)?
            .takeUnretainedValue() as? NSObject else { return nil }
        let initSelector = NSSelectorFromString("initWithStyle:")
        guard let method = class_getInstanceMethod(
            type(of: allocated), initSelector) else { return nil }
        typealias IMP = @convention(c) (AnyObject, Selector, Int)
            -> Unmanaged<AnyObject>?
        let imp = unsafeBitCast(
            method_getImplementation(method), to: IMP.self)
        // UIGlassEffectStyle.regular == 0: the material system
        // tab bars use. (.clear == 1 is for media overlays and
        // needs its own dimming layer to stay legible.)
        guard let effect = imp(allocated, initSelector, 0)?
            .takeUnretainedValue() as? UIVisualEffect
        else { return nil }
        // System tab-bar glass: interactive, untinted.
        effect.setValue(true, forKey: "isInteractive")
        effect.setValue(UIColor.clear, forKey: "tintColor")
        return effect
    }
}
