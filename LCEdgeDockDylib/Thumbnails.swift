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
        guard let group = appGroupPath() else { return nil }
        return group.appendingPathComponent(
            "LiveContainer/LCAdvancedBackground/thumbs", isDirectory: true)
    }

    static func fileURL(uuid: String) -> URL? {
        directory()?.appendingPathComponent("\(uuid).jpg")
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
        guard let url = fileURL(uuid: uuid),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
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
        guard uuid != nil else { return }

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
    }

    @objc private func captureSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.capture()
        }
    }

    func capture() {
        guard let uuid,
              UIApplication.shared.applicationState == .active,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow })
                ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows }).first,
              window.bounds.width > 0,
              let directory = ThumbnailStore.directory()
        else { return }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 360 / window.bounds.width
        let renderer = UIGraphicsImageRenderer(
            bounds: window.bounds, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds,
                                 afterScreenUpdates: false)
        }
        guard let data = image.jpegData(compressionQuality: 0.65)
        else { return }
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        try? data.write(
            to: directory.appendingPathComponent("\(uuid).jpg"),
            options: [.atomic])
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
        // Real Liquid Glass on iOS 26+, resolved at runtime so the
        // build SDK does not need to know the class; blur fallback.
        let effect = glassEffect()
            ?? UIBlurEffect(style: .systemUltraThinMaterialDark)
        let view = UIVisualEffectView(effect: effect)
        view.layer.cornerRadius = cornerRadius
        view.layer.masksToBounds = true
        view.layer.borderWidth = 0.5
        view.layer.borderColor = UIColor.white
            .withAlphaComponent(0.22).cgColor
        return view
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
        // UIGlassEffectStyle.regular == 0
        return imp(allocated, initSelector, 0)?
            .takeUnretainedValue() as? UIVisualEffect
    }
}
