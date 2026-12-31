// 说哪种话：跟着系统，或者在设置里自己选，选了马上换，不用重开。界面、报给别的设备的 message 和 error 都用它；日志只写中文。
import Foundation
import os

public enum Tongue: String, CaseIterable {
    case system = "", chinese = "zh-Hans", english = "en", japanese = "ja", spanish = "es", french = "fr"

    public var label: String {
        switch self {
        case .system: return W("Automatic")
        case .chinese: return "简体中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .spanish: return "Español"
        case .french: return "Français"
        }
    }

    private struct Now { var real = "en", bundle = Bundle.main }
    private static let now = OSAllocatedUnfairLock(uncheckedState: made(.system))
    private static func made(_ t: Tongue) -> Now {
        let real = t == .system ? Bundle.main.preferredLocalizations.first ?? "en" : t.rawValue
        return Now(real: real, bundle: Bundle.main.path(forResource: real, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main)
    }
    public static func use(_ t: Tongue) { let n = made(t); now.withLockUnchecked { $0 = n } }
    static var bundle: Bundle { now.withLockUnchecked { $0.bundle } }
    /// 界面里写死的 Text 靠它挑语言：放进 environment
    public static var locale: Locale { Locale(identifier: now.withLockUnchecked { $0.real }) }
    /// 界面语言短码，写进状态的 lang：对方看是不是自己那种，不是就照短码自己说
    public static var code: String { now.withLockUnchecked { String($0.real.prefix(2)) } }
}

/// 一句话。键就是英文，各语言在 Resources；查漏用 test/strings.py
public func W(_ s: String.LocalizationValue) -> String { String(localized: s, bundle: Tongue.bundle, locale: Tongue.locale) }
