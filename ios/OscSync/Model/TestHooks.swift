#if DEBUG
import Foundation

/// Debug builds only: lets the UI tests start from a known state
enum TestHooks {
    static func prepare() {
        let env = ProcessInfo.processInfo.environment
        if env["OSCSYNC_FRESH"] != nil || env["XCTestConfigurationFilePath"] != nil { SharedStore.defaults.dictionaryRepresentation().keys.forEach { SharedStore.defaults.removeObject(forKey: $0) } }
        if let a = env["OSCSYNC_ADDRESS"] { SharedStore.computer = .init(name: env["OSCSYNC_NAME"] ?? a, address: a) }
    }
}
#endif
