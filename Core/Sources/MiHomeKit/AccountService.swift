import CryptoKit
import Foundation

public struct LoginQRCode: Sendable {
    public let imageData: Data
    public let expiresAt: Date
    let pollURL: URL
    let deviceId: String
}

/// 小米账号扫码登录与会话续期。
public struct AccountService: Sendable {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15"
    private static let sid = "xiaomiio"

    public init() {}

    public func requestQRCode() async throws -> LoginQRCode {
        let session = makeSession()
        let first = try await json(session, Self.serviceLoginURL)
        guard let qs = first["qs"]?.stringValue, let callback = first["callback"]?.stringValue,
              let sign = first["_sign"]?.stringValue else {
            throw MiHomeError.invalidResponse("登录参数缺失")
        }
        let query = formEncode([
            ("_qrsize", "480"), ("qs", qs), ("callback", callback), ("_sign", sign), ("sid", Self.sid),
            ("serviceParam", first["serviceParam"]?.stringValue ?? ""), ("_hasLogo", "false"), ("_locale", "zh_CN"),
            ("_dc", String(Int64(Date.now.timeIntervalSince1970 * 1000))),
        ])
        let info = try await json(session, URL(string: "https://account.xiaomi.com/longPolling/loginUrl?\(query)")!)
        guard let qr = info["qr"]?.stringValue.flatMap(Self.xiaomiURL),
              let lp = info["lp"]?.stringValue.flatMap(Self.xiaomiURL) else {
            throw MiHomeError.invalidResponse("未取得二维码")
        }
        let (image, response) = try await session.data(from: qr)
        try Self.checkHTTP(response)
        return LoginQRCode(
            imageData: image,
            expiresAt: .now.addingTimeInterval(info["timeout"]?.doubleValue ?? 300),
            pollURL: lp,
            deviceId: String((0..<16).map { _ in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".randomElement()! })
        )
    }

    /// 等待用户扫码确认。二维码过期时抛出 `qrCodeExpired`。
    public func waitForScan(_ code: LoginQRCode) async throws -> Credentials {
        let session = makeSession()
        while code.expiresAt > .now {
            try Task.checkCancellation()
            var request = URLRequest(url: code.pollURL)
            request.timeoutInterval = max(5, code.expiresAt.timeIntervalSinceNow + 5)
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
                continue
            }
            try Self.checkHTTP(response)
            let result = try Self.parse(data)
            guard let passToken = result["passToken"]?.stringValue, let userId = result["userId"]?.stringValue,
                  let ssecurity = result["ssecurity"]?.stringValue,
                  let location = result["location"]?.stringValue.flatMap(Self.xiaomiURL) else {
                // 尚未确认或本轮长轮询结束，稍后重试。
                try await Task.sleep(for: .seconds(2))
                continue
            }
            let token = try await serviceToken(session, location)
            return Credentials(userId: userId, passToken: passToken, ssecurity: ssecurity, serviceToken: token,
                               deviceId: code.deviceId, loggedInAt: .now, renewedAt: .now)
        }
        throw MiHomeError.qrCodeExpired
    }

    /// 使用长期凭据静默换取新的服务令牌。
    public func renew(_ old: Credentials) async throws -> Credentials {
        let session = makeSession()
        for (name, value) in [("userId", old.userId), ("passToken", old.passToken), ("deviceId", old.deviceId)] {
            if let cookie = HTTPCookie(properties: [.name: name, .value: value, .domain: "account.xiaomi.com",
                                                    .path: "/", .secure: "TRUE"]) {
                session.configuration.httpCookieStorage?.setCookie(cookie)
            }
        }
        let result = try await json(session, Self.serviceLoginURL)
        guard result["code"]?.intValue == 0, let ssecurity = result["ssecurity"]?.stringValue,
              let nonce = result["nonce"]?.intValue, let location = result["location"]?.stringValue else {
            throw MiHomeError.sessionExpired
        }
        let sign = Data(Insecure.SHA1.hash(data: Data("nonce=\(nonce)&\(ssecurity)".utf8))).base64EncodedString()
        guard let url = Self.xiaomiURL("\(location)&\(formEncode([("clientSign", sign)]))") else {
            throw MiHomeError.invalidResponse("续期地址无效")
        }
        var new = old
        new.ssecurity = ssecurity
        new.serviceToken = try await serviceToken(session, url)
        if let token = result["passToken"]?.stringValue, !token.isEmpty { new.passToken = token }
        new.renewedAt = .now
        return new
    }

    // MARK: -

    private static let serviceLoginURL =
        URL(string: "https://account.xiaomi.com/pass/serviceLogin?sid=\(sid)&_json=true")!

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }

    private func json(_ session: URLSession, _ url: URL) async throws -> JSONValue {
        let (data, response) = try await session.data(from: url)
        try Self.checkHTTP(response)
        return try Self.parse(data)
    }

    private func serviceToken(_ session: URLSession, _ url: URL) async throws -> String {
        let (_, response) = try await session.data(from: url)
        try Self.checkHTTP(response)
        guard let token = session.configuration.httpCookieStorage?.cookies?
            .first(where: { $0.name == "serviceToken" && !$0.value.isEmpty })?.value else {
            throw MiHomeError.invalidResponse("未取得服务令牌")
        }
        return token
    }

    static func parse(_ data: Data) throws -> JSONValue {
        let prefix = Data("&&&START&&&".utf8)
        let body = data.starts(with: prefix) ? data.dropFirst(prefix.count) : data[...]
        do { return try JSONDecoder().decode(JSONValue.self, from: Data(body)) }
        catch { throw MiHomeError.invalidResponse("登录响应不是 JSON") }
    }

    /// 登录流程会跟随服务器给出的地址，只允许小米域名的 HTTPS。
    static func xiaomiURL(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", let host = url.host()?.lowercased(),
              ["xiaomi.com", "mi.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        return url
    }

    private static func checkHTTP(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw MiHomeError.http(code) }
    }
}
