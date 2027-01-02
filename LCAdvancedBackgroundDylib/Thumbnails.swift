import ImageIO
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
    static let captureDoneNotification =
        "com.john.lcadvancedbackground.captureDone"

    /// Ask one specific guest to snapshot itself right now.
    /// The notification name carries the target UUID, so only
    /// that guest answers; others keep their previous image.
    static func requestCapture(uuid: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(
                "\(captureNotification).\(uuid.uppercased())"
                    as CFString),
            nil, nil, true)
    }

    /// Every directory a thumbnail may live in, host side.
    static func candidateDirectories(uuid: String) -> [URL] {
        var candidates = directories()
        candidates += guestContainerRoots(uuid: uuid).map {
            $0.appendingPathComponent("Documents",
                                      isDirectory: true)
        }
        if let group = appGroupPath() {
            candidates.append(group.appendingPathComponent(
                "LiveContainer/Data/Application/\(uuid.uppercased())"
                + "/Documents", isDirectory: true))
        }
        return candidates
    }

    // Decoded thumbnails, keyed by path + modification
    // time so a recapture naturally misses the cache.
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 64 << 20
        return c
    }()

    private static func newestURL(uuid: String) -> URL? {
        // New "-v2" slot first; within a slot pick the most
        // recently modified file across candidate
        // directories, not the first hit.
        for suffix in ["-v2", ""] {
            var best: (url: URL, date: Date)?
            for directory in candidateDirectories(uuid: uuid) {
                for name in [uuid.uppercased(),
                             uuid.lowercased()] {
                    let url = directory.appendingPathComponent(
                        "\(name)\(suffix).jpg")
                    guard let date = try? url.resourceValues(
                        forKeys: [.contentModificationDateKey]
                    ).contentModificationDate else { continue }
                    if best == nil || date > best!.date {
                        best = (url, date)
                    }
                }
            }
            if let best { return best.url }
        }
        return nil
    }

    private static func cacheKey(_ url: URL) -> NSString? {
        guard let date = try? url.resourceValues(
            forKeys: [.contentModificationDateKey]
        ).contentModificationDate else { return nil }
        return "\(url.path)|\(date.timeIntervalSince1970)"
            as NSString
    }

    /// Synchronous cache hit only, for card init: a hit must
    /// not flash a placeholder frame through an async queue.
    static func cachedImage(uuid: String) -> UIImage? {
        guard let url = newestURL(uuid: uuid),
              let key = cacheKey(url) else { return nil }
        return cache.object(forKey: key)
    }

    static func image(uuid: String) -> UIImage? {
        guard let url = newestURL(uuid: uuid),
              let key = cacheKey(url) else { return nil }
        if let hit = cache.object(forKey: key) { return hit }
        // Cards render at ~0.685 scale; decode at 0.72 of
        // screen pixel height instead of full 3x.
        let screen = UIScreen.main
        let maxPixel = max(screen.bounds.width,
                           screen.bounds.height)
            * screen.scale * 0.72
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true]
        guard let source = CGImageSourceCreateWithURL(
                  url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(
                  source, 0, options as CFDictionary)
        else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key,
                        cost: cg.bytesPerRow * cg.height)
        return image
    }

    /// Installed = bundle still present in an Applications
    /// directory OR data container still present. Both
    /// gone means uninstalled while running. Unreadable
    /// directories count as installed (never false-kill).
    static func isInstalled(name: String, uuid: String) -> Bool {
        for root in guestContainerRoots(uuid: uuid) {
            if FileManager.default.fileExists(
                atPath: root.path) { return true }
        }
        var sawDirectory = false
        for directory in AppIconLoader.applicationsDirectories() {
            guard let bundles = try? FileManager.default
                .contentsOfDirectory(at: directory,
                                     includingPropertiesForKeys: nil)
            else { continue }
            sawDirectory = true
            for bundle in bundles
            where bundle.pathExtension.lowercased() == "app" {
                if AppIconLoader.matches(bundle: bundle,
                                         appName: name) {
                    return true
                }
            }
        }
        return !sawDirectory
    }

    /// Diagnostic line the guest writes beside each capture.
    static func captureInfo(uuid: String) -> String? {
        for directory in candidateDirectories(uuid: uuid) {
            let url = directory.appendingPathComponent(
                "\(uuid.uppercased())-v2.txt")
            if let text = try? String(
                contentsOf: url, encoding: .utf8),
               !text.isEmpty {
                return text
            }
        }
        return nil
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

    /// Host launch time; thumbnails older than this whose
    /// app is not running are stale leftovers.
    static let launchDate = Date()
    private static var didCleanupStale = false

    static func cleanupStale(runningUUIDs: Set<String>) {
        guard !didCleanupStale else { return }
        didCleanupStale = true
        let fm = FileManager.default
        for dir in directories() {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys:
                    [.contentModificationDateKey])
            else { continue }
            for file in files
            where file.pathExtension == "jpg" {
                let name = file.deletingPathExtension()
                    .lastPathComponent
                    .replacingOccurrences(of: "-v2", with: "")
                guard !runningUUIDs.contains(
                    name.uppercased()),
                      let date = try? file.resourceValues(
                        forKeys: [.contentModificationDateKey]
                      ).contentModificationDate,
                      date < launchDate.addingTimeInterval(-86400)
                else { continue }
                try? fm.removeItem(at: file)
            }
        }
    }

    static func delete(uuid: String) {
        var dirs = directories()
        dirs += guestContainerRoots(uuid: uuid).map {
            $0.appendingPathComponent("Documents",
                                      isDirectory: true)
        }
        for directory in dirs {
            for name in ["\(uuid.uppercased()).jpg",
                         "\(uuid.uppercased())-v2.jpg",
                         "\(uuid.uppercased())-v2.txt"] {
                try? FileManager.default.removeItem(
                    at: directory.appendingPathComponent(name))
            }
        }
    }

    /// Write the diagnostic sidecar without an image, so the
    /// host can tell a guest launched this version even if
    /// capture later fails or is guarded out.
    static func writeInfo(uuid: String, info: String) {
        var targets = [ThumbnailStore.directory()]
            .compactMap { $0 }
        if let home = ProcessInfo.processInfo
            .environment["HOME"] {
            targets.append(URL(fileURLWithPath: home)
                .appendingPathComponent("Documents"))
        }
        for dir in targets {
            do {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                try info.write(
                    to: dir.appendingPathComponent(
                        "\(uuid.uppercased())-v2.txt"),
                    atomically: true, encoding: .utf8)
                return
            } catch { continue }
        }
    }

    static func save(_ image: UIImage, uuid: String,
                     info: String) {
        // Screenshot already happened on the main thread.
        // Encode + write synchronously inside the expiring
        // activity block: the block itself runs async and
        // anti-suspension covers only its execution, so no
        // extra dispatch (that would escape the cover).
        ProcessInfo.processInfo.performExpiringActivity(
            withReason: "LCAB thumbnail save") { expired in
            guard !expired else { return }
            saveSync(image, uuid: uuid, info: info)
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(
                    "\(captureDoneNotification).\(uuid.uppercased())"
                        as CFString),
                nil, nil, true)
        }
    }

    private static func saveSync(_ image: UIImage,
                                 uuid: String,
                                 info: String) {
        guard let data = image.jpegData(compressionQuality: 0.9)
        else { return }
        var targets = [ThumbnailStore.directory()]
            .compactMap { $0 }
        if let home = ProcessInfo.processInfo
            .environment["HOME"] {
            targets.append(URL(fileURLWithPath: home)
                .appendingPathComponent("Documents"))
        }
        for dir in targets {
            do {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                try data.write(
                    to: dir.appendingPathComponent(
                        "\(uuid.uppercased())-v2.jpg"),
                    options: .atomic)
                /* diagnostics: capture sidecar
                let formatter = DateFormatter()
                formatter.locale = Locale(
                    identifier: "en_US_POSIX")
                formatter.dateFormat = "HH:mm:ss"
                let line = info + " dir=" + dir.lastPathComponent
                    + " " + formatter.string(from: Date())
                try? line.write(
                    to: dir.appendingPathComponent(
                        "\(uuid.uppercased())-v2.txt"),
                    atomically: true, encoding: .utf8)
                */
                _ = info
                return
            } catch { continue }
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
    private var lastCaptureAt: Date?

    private override init() { super.init() }

    func start() {
        guard !started else { return }
        started = true
        uuid = Self.dataUUID()
        guard let uuid else { return }

        // Capture on demand: the host posts a Darwin
        // notification named with this guest's UUID the instant
        // the entry strip is tapped, so only the topmost
        // visible app refreshes its thumbnail slot.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let capture = Unmanaged<ThumbnailCapture>
                    .fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { capture.capture() }
            },
            "\(ThumbnailStore.captureNotification)"
                + ".\(uuid.uppercased())" as CFString,
            nil, .deliverImmediately)

        // Also capture as this guest leaves the foreground, so
        // every app that has been visited once keeps a fresh
        // thumbnail without needing a strip tap while it is
        // frontmost. Both notifications fire for one exit;
        // capture() throttles the duplicate.
        /* diagnostics: guest launch marker
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        ThumbnailStore.writeInfo(
            uuid: uuid,
            info: "guest v0.9.0 launched "
                + formatter.string(from: Date()))

        */

        for name in [UIApplication.willResignActiveNotification,
                     UIScene.willDeactivateNotification] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(captureFromNotification),
                name: name, object: nil)
        }
    }

    @objc private func captureFromNotification() {
        capture()
    }

    func capture() {
        // Only the frontmost guest refreshes, once, when the
        // switcher is entered. Background guests keep their
        // previous thumbnail until they are returned to.
        guard let uuid,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow }),
              window.bounds.width > 0
        else { return }

        // willResignActive + willDeactivate (and a strip tap
        // right before them) describe one exit; capture once.
        if let last = lastCaptureAt,
           Date().timeIntervalSince(last) < 1.5 { return }

        // Only full-screen captures: a windowed-mode frame has
        // the wrong aspect and would spoil the card. The guest
        // screen bounds may not match the window's, so accept
        // either near-full screen coverage or a phone-like
        // full-screen ratio.
        let screen = window.screen.bounds
        let coversScreen =
            window.bounds.width >= screen.width * 0.9
            && window.bounds.height >= screen.height * 0.9
        let phoneRatio = window.bounds.height
            / max(window.bounds.width, 1) > 1.9
        guard coversScreen || phoneRatio else { return }
        lastCaptureAt = Date()

        // Native pixel size: the stack focus card is
        // 275.4pt wide (~826px @3x) showing a full-screen
        // capture, so capture at the screen's own scale
        // (402x874 -> 1206x2622) instead of the old fixed
        // 1080px width. Clamp the factor so a guest
        // reporting a bogus scale cannot blow up memory.
        let factor = min(max(window.screen.scale, 2), 3.5)
        let pixelSize = CGSize(
            width: (window.bounds.width * factor).rounded(),
            height: (window.bounds.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(
            size: pixelSize, format: format)
        let image = renderer.image { context in
            context.cgContext.scaleBy(x: factor, y: factor)
            window.drawHierarchy(in: window.bounds,
                                 afterScreenUpdates: false)
        }
        var captured = image
        if Self.isUniformImage(captured) {
            // drawHierarchy can miss Metal/remote content;
            // rendering the layer tree is the fallback.
            let layerImage = renderer.image { context in
                context.cgContext.scaleBy(x: factor, y: factor)
                window.layer.render(in: context.cgContext)
            }
            if !Self.isUniformImage(layerImage) {
                captured = layerImage
            }
        }
        guard !Self.isUniformImage(captured) else { return }
        let info = "b\(Int(window.bounds.width))"
            + "x\(Int(window.bounds.height))"
            + " scr\(window.screen.scale)"
            + " f\(String(format: "%.2f", factor))"
            + " px\(captured.cgImage?.width ?? 0)"
            + "x\(captured.cgImage?.height ?? 0)"
        ThumbnailStore.save(captured, uuid: uuid, info: info)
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

    /// Upstream sets guest HOME to .../Data/Application/<dataUUID>,
    /// so the last component is the data UUID the host registers.
    /// (LP_HOME_PATH's first UUID is the extension/App Group one.)
    private static func dataUUID() -> String? {
        guard let home = ProcessInfo.processInfo
            .environment["HOME"] else { return nil }
        return URL(fileURLWithPath: home)
            .lastPathComponent.uppercased()
    }
}

// MARK: - App icons (fallback card face)

enum AppIconLoader {
    private static var cache: [String: UIImage?] = [:]

    static func icon(appName: String) -> UIImage? {
        if let hit = cache[appName] { return hit }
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
        // Cache failures too: syncWindowBar retries every tick,
        // and rescanning all bundles each time is wasted work.
        cache.updateValue(nil, forKey: appName)
        return nil
    }

    static func applicationsDirectories() -> [URL] {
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

    static func matches(bundle: URL, appName: String) -> Bool {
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
