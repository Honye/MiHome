import Foundation

/// 覆盖安装新版后，系统不一定会结束旧的扩展进程；版本对不上时小组件会一直刷新失败。
/// 因此每次提供内容前核对磁盘上的版本，已被替换就退出，由系统启动新版并重试。
enum StaleProcess {
    private static let launchedVersion = installedVersion()

    /// 进程启动时调用一次，记下当时的版本。
    static func recordLaunch() { _ = launchedVersion }

    static func exitIfReplaced() {
        // 读不到说明正在替换或已卸载，留给下次判断。
        guard let launchedVersion, let now = installedVersion(), now != launchedVersion else { return }
        exit(0)
    }

    /// 直接读文件：Bundle 会缓存 Info.plist 的内容。
    private static func installedVersion() -> String? {
        guard let data = try? Data(contentsOf: Bundle.main.bundleURL.appending(path: "Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["CFBundleVersion"] as? String
    }
}
