import Foundation

public enum MiHomeError: LocalizedError, Equatable {
    case notLoggedIn
    case sessionExpired
    case qrCodeExpired
    case invalidResponse(String)
    case http(Int)
    case api(code: Int64, message: String)
    case keychain(OSStatus)
    case unconfirmed

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn: "尚未登录"
        case .sessionExpired: "登录已失效，请重新扫码"
        case .qrCodeExpired: "二维码已过期，请刷新"
        case .invalidResponse(let d): "服务器返回了无法识别的内容：\(d)"
        case .http(let c): "网络请求失败（HTTP \(c)）"
        case .unconfirmed: "指令已发出，但设备没有确认"
        case .api(code: -704042011, _): "设备离线"
        case .api(code: -704010000, _): "没有权限操作该设备"
        case .api(let c, let m): "米家云返回错误 \(c)：\(m)"
        case .keychain(let s): "钥匙串访问失败（\(s)）"
        }
    }
}
