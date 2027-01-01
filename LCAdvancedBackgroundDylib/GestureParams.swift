import Foundation

@_silgen_name("notify_register_check")
private func notify_register_check(
    _ name: UnsafePointer<CChar>,
    _ outToken: UnsafeMutablePointer<Int32>) -> UInt32
@_silgen_name("notify_set_state")
private func notify_set_state(
    _ token: Int32, _ state: UInt64) -> UInt32
@_silgen_name("notify_get_state")
private func notify_get_state(
    _ token: Int32,
    _ state: UnsafeMutablePointer<UInt64>) -> UInt32
@_silgen_name("notify_post")
private func notify_post(
    _ name: UnsafePointer<CChar>) -> UInt32

/// Tunable gesture parameters. Host stores values in
/// UserDefaults and publishes each via notify state
/// (value * 1000) so guest processes read them live.
enum GestureParams {
    struct Def {
        let key: String
        let zh: String
        let en: String
        let def: Double
        let lo: Double
        let hi: Double
        let step: Double
        let group: Int
    }

    static let groups = [
        ("触发灵敏度", "Trigger Sensitivity"),
        ("误触抑制", "False-touch Suppression"),
        ("系统时序", "System Timing"),
        ("自动隐藏", "Auto-hide"),
    ]

    static let defs: [Def] = [
        Def(key: "zone", zh: "触发区高度 pt",
            en: "Zone height pt", def: 96, lo: 34, hi: 100,
            step: 2, group: 0),
        Def(key: "dist", zh: "触发距离 pt",
            en: "Trigger distance pt", def: 20, lo: 10, hi: 50,
            step: 1, group: 0),
        Def(key: "fallback", zh: "松手兜底距离 pt",
            en: "Release fallback pt", def: 16, lo: 10, hi: 50,
            step: 1, group: 0),
        Def(key: "vel", zh: "速度阈值 pt/s",
            en: "Velocity pt/s", def: 600, lo: 200, hi: 1000,
            step: 50, group: 0),
        Def(key: "ratio", zh: "方向比例",
            en: "Direction ratio", def: 2, lo: 1, hi: 3,
            step: 0.1, group: 0),
        Def(key: "hold", zh: "按住等待 秒",
            en: "Hold window s", def: 0.042, lo: 0, hi: 0.3,
            step: 0.001, group: 1),
        Def(key: "hfail", zh: "横滑放弃 pt",
            en: "Horizontal fail pt", def: 30, lo: 2, hi: 50,
            step: 1, group: 1),
        Def(key: "dfail", zh: "下滑放弃 pt",
            en: "Downward fail pt", def: 2, lo: 2, hi: 30,
            step: 1, group: 1),
        Def(key: "cool", zh: "连续触发冷却 秒",
            en: "Cooldown s", def: 0, lo: 0, hi: 1,
            step: 0.05, group: 2),
        Def(key: "reset", zh: "延迟声明重置 秒",
            en: "Deferral reset s", def: 0, lo: 0, hi: 1,
            step: 0.05, group: 2),
        Def(key: "rollback", zh: "退后台回滚窗口 秒",
            en: "Resign rollback s", def: 0, lo: 0, hi: 1,
            step: 0.05, group: 2),
        Def(key: "hideDelay", zh: "隐藏延迟 秒",
            en: "Hide delay s", def: 3, lo: 0, hi: 5,
            step: 0.5, group: 3),
        Def(key: "hideW", zh: "隐藏触摸区宽 pt",
            en: "Hidden touch width pt", def: 36, lo: 20,
            hi: 48, step: 2, group: 3),
        Def(key: "hideH", zh: "隐藏触摸区高 pt",
            en: "Hidden touch height pt", def: 120, lo: 60,
            hi: 180, step: 2, group: 3),
    ]

    private static var tokens: [String: Int32] = [:]

    private static func token(_ key: String) -> Int32 {
        if let t = tokens[key] { return t }
        var t: Int32 = 0
        _ = notify_register_check(
            "com.jhon.lcab.param." + key, &t)
        tokens[key] = t
        return t
    }

    /// Host-side value (UserDefaults).
    static func hostValue(_ key: String) -> Double {
        let d = defs.first { $0.key == key }!
        return UserDefaults.standard.object(
            forKey: "LCAB.param." + key) as? Double ?? d.def
    }

    static func setHostValue(_ key: String, _ v: Double) {
        UserDefaults.standard.set(
            v, forKey: "LCAB.param." + key)
        publish(key)
    }

    static func effectiveHostValue(_ key: String) -> Double {
        let base = hostValue(key)
        guard key == "dist", AutoTune.enabled else {
            return base
        }
        let d = defs.first { $0.key == "dist" }!
        return min(d.hi, max(d.lo, base + AutoTune.offset))
    }

    static func publish(_ key: String) {
        _ = notify_set_state(
            token(key),
            UInt64(max(0, effectiveHostValue(key)) * 1000) + 1)
        _ = notify_post("com.jhon.lcab.param." + key)
    }

    static func publishAll() {
        // Build 53: zone default 64 -> 96 so a swipe can
        // start on the lower half of a custom bottom bar.
        // A stored value from the old parameter panel
        // would override the new default and there is no
        // slider anymore, so clear it once.
        let migrated = "LCAB.zoneMigrated53"
        if !UserDefaults.standard.bool(forKey: migrated) {
            UserDefaults.standard.removeObject(
                forKey: "LCAB.param.zone")
            UserDefaults.standard.set(true, forKey: migrated)
        }
        for d in defs { publish(d.key) }
    }

    /// Guest-side live value via notify state; falls back
    /// to the default before the host publishes.
    static func value(_ key: String) -> Double {
        var state: UInt64 = 0
        _ = notify_get_state(token(key), &state)
        let d = defs.first { $0.key == key }!
        guard state > 0, state <= 10_000_000 else {
            return d.def
        }
        let v = Double(state - 1) / 1000
        return min(d.hi, max(d.lo, v))
    }

    static func resetDefaults() {
        AutoTune.reset()
        for d in defs {
            UserDefaults.standard.removeObject(
                forKey: "LCAB.param." + d.key)
            publish(d.key)
        }
    }
}

/// Calibration samples sent from guests, packed into one
/// notify state: startFromBottom, travel, peakVel/10,
/// ratio*10, fired — 8 bits each (clamped).
enum Calibration {
    struct Sample {
        var start: Int
        var travel: Int
        var vel: Int
        var ratio: Double
        var fired: Bool
    }

    private(set) static var samples: [Sample] = []
    private static var token: Int32 = 0

    static func send(start: CGFloat, travel: CGFloat,
                     vel: CGFloat, ratio: CGFloat,
                     fired: Bool) {
        func c(_ v: CGFloat) -> UInt64 {
            UInt64(min(255, max(0, Int(v))))
        }
        let packed = c(start) | c(travel) << 8
            | c(abs(vel) / 10) << 16
            | c(ratio * 10) << 24
            | (fired ? 1 : 0) << 32
        if token == 0 {
            _ = notify_register_check(
                "com.jhon.lcab.calib", &token)
        }
        _ = notify_set_state(token, packed)
        _ = notify_post("com.jhon.lcab.calib")
    }

    static func receive() {
        if token == 0 {
            _ = notify_register_check(
                "com.jhon.lcab.calib", &token)
        }
        var state: UInt64 = 0
        _ = notify_get_state(token, &state)
        guard state != 0 else { return }
        let s = Sample(
            start: Int(state & 0xff),
            travel: Int((state >> 8) & 0xff),
            vel: Int((state >> 16) & 0xff) * 10,
            ratio: Double((state >> 24) & 0xff) / 10,
            fired: (state >> 32) & 1 == 1)
        samples.append(s)
        AutoTune.observe(s)
        if samples.count > 20 { samples.removeFirst() }
    }

    static func suggestions() -> [String: Double] {
        guard samples.count >= 3 else { return [:] }
        let pos = samples.filter { $0.fired }
        let neg = samples.filter { !$0.fired }
        var out: [String: Double] = [:]
        if !pos.isEmpty {
            let starts = pos.map(\.start).sorted()
            out["zone"] = Double(min(100, max(34,
                (starts.last! + 8) / 2 * 2)))
            // Shortest successful travel bounds the trigger
            // distance; suggest slightly below it.
            let travels = pos.map(\.travel).sorted()
            out["dist"] = Double(min(30, max(10,
                travels.first! - 2)))
            out["fallback"] = Double(min(30, max(10,
                travels.first! - 6)))
            let ratios = pos.map(\.ratio).sorted()
            // Cap at 2: higher only makes diagonal
            // swipes fail, samples are already vertical.
            out["ratio"] = min(2, max(1,
                (ratios.first! * 0.8 * 10).rounded() / 10))
            let vels = pos.map(\.vel).sorted()
            // Velocity is a fallback path; suggest below
            // the low quartile, capped at 600.
            out["vel"] = Double(min(600, max(200,
                Int(Double(vels[vels.count / 4]) * 0.8)
                    / 50 * 50)))
        }
        _ = neg
        // No data-driven algorithm yet for hold/hfail/dfail:
        // no suggestion, never reset by one-tap apply.
        return out
    }

    static func suggestionText(chinese: Bool) -> String {
        guard samples.count >= 3 else {
            return chinese
                ? "校准样本 \(samples.count)/3，继续上滑几次"
                : "Calibration samples \(samples.count)/3"
        }
        let firedCount = samples.filter(\.fired).count
        var lines = [chinese
            ? "样本 \(samples.count)，触发 \(firedCount) 次"
            : "Samples \(samples.count), fired \(firedCount)"]
        for def in GestureParams.defs {
            if let v = suggestions()[def.key] {
                let name = chinese ? def.zh : def.en
                lines.append((chinese ? "建议 " : "Suggest ")
                    + name + ": "
                    + String(format: "%g", v))
            }
        }
        if chinese {
            lines.append("系统时序与自动隐藏为偏好/经验值，"
                + "无数据建议")
        }
        return lines.joined(separator: "\n")
    }

    static func applySuggestion() {
        AutoTune.reset()
        // Zone is hint-only: samples can only come from
        // inside the current zone, so auto-applying would
        // expand it monotonically.
        for (key, v) in suggestions() where key != "zone" {
            GestureParams.setHostValue(key, v)
        }
    }
}


/// Auto-tune: 2-bit saturation counter adjusting a
/// bounded offset on top of the user's dist base.
/// The base value is never overwritten.
enum AutoTune {
    static var enabled: Bool {
        get {
            UserDefaults.standard.object(
                forKey: "LCAB.autoTune") as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(
                newValue, forKey: "LCAB.autoTune")
            bias = 0
            GestureParams.publish("dist")
        }
    }

    static var offset: Double {
        get {
            UserDefaults.standard.object(
                forKey: "LCAB.autoTuneOffset") as? Double ?? 0
        }
        set {
            UserDefaults.standard.set(
                newValue, forKey: "LCAB.autoTuneOffset")
        }
    }

    private static var bias = 0
    private static let limit = 2

    static func reset() {
        offset = 0
        bias = 0
    }

    static func noteMiss() { step(+1) }
    static func noteFalse() { step(-1) }
    static func noteHit() {
        bias += bias > 0 ? -1 : (bias < 0 ? 1 : 0)
    }

    private static func step(_ d: Int) {
        guard enabled else { return }
        bias = max(-limit, min(limit, bias + d))
        guard abs(bias) == limit else { return }
        offset = min(6, max(-6,
            offset + (bias > 0 ? -2 : 2)))
        bias = 0
        GestureParams.publish("dist")
    }

    static func observe(_ s: Calibration.Sample) {
        guard enabled, !s.fired else { return }
        let ratio = GestureParams.hostValue("ratio")
        let eff = GestureParams.effectiveHostValue("dist")
        if Double(s.ratio) >= ratio
            && Double(s.travel) > max(14, eff * 0.65) {
            noteMiss()
        }
    }
}
