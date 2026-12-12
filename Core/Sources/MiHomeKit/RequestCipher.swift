import CryptoKit
import Foundation

struct RC4 {
    private var s = Array(UInt8.min...UInt8.max)
    private var i: UInt8 = 0
    private var j: UInt8 = 0

    init(key: [UInt8], drop: Int = 0) {
        precondition(!key.isEmpty)
        var j = 0
        for i in 0..<256 {
            j = (j + Int(s[i]) + Int(key[i % key.count])) & 255
            s.swapAt(i, j)
        }
        for _ in 0..<drop { _ = next() }
    }

    private mutating func next() -> UInt8 {
        i &+= 1
        j &+= s[Int(i)]
        s.swapAt(Int(i), Int(j))
        return s[Int(s[Int(i)] &+ s[Int(j)])]
    }

    mutating func apply(_ data: Data) -> Data { Data(data.map { $0 ^ next() }) }
}

/// 米家云请求的签名与加解密。每个请求使用一次性 nonce。
struct RequestCipher {
    let nonce: String
    let signedNonce: String
    private let ssecurity: String
    private let key: [UInt8]

    init(ssecurity: String, nonce: String = RequestCipher.makeNonce()) throws {
        guard let a = Data(base64Encoded: ssecurity), let b = Data(base64Encoded: nonce) else {
            throw MiHomeError.invalidResponse("ssecurity 格式错误")
        }
        let digest = Data(SHA256.hash(data: a + b))
        self.ssecurity = ssecurity
        self.nonce = nonce
        signedNonce = digest.base64EncodedString()
        key = [UInt8](digest)
    }

    static func makeNonce(now: Date = .now) -> String {
        var data = Data((0..<8).map { _ in UInt8.random(in: .min ... .max) })
        withUnsafeBytes(of: UInt32(now.timeIntervalSince1970 / 60).bigEndian) { data.append(contentsOf: $0) }
        return data.base64EncodedString()
    }

    func signature(path: String, params: [(String, String)]) -> String {
        let parts = ["POST", path] + params.map { "\($0)=\($1)" } + [signedNonce]
        return Data(Insecure.SHA1.hash(data: Data(parts.joined(separator: "&").utf8))).base64EncodedString()
    }

    func encrypt(_ text: String) -> String {
        var rc4 = RC4(key: key, drop: 1024)
        return rc4.apply(Data(text.utf8)).base64EncodedString()
    }

    func decrypt(_ body: Data) -> Data? {
        guard let raw = Data(base64Encoded: body, options: .ignoreUnknownCharacters) else { return nil }
        var rc4 = RC4(key: key, drop: 1024)
        return rc4.apply(raw)
    }

    func form(path: String, json: String) -> [(String, String)] {
        let plain = [("data", json)]
        let hash = signature(path: path, params: plain)
        let encrypted = (plain + [("rc4_hash__", hash)]).map { ($0, encrypt($1)) }
        return encrypted + [
            ("signature", signature(path: path, params: encrypted)),
            ("ssecurity", ssecurity),
            ("_nonce", nonce),
        ]
    }
}

func formEncode(_ fields: [(String, String)]) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func esc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed)! }
    return fields.map { "\(esc($0))=\(esc($1))" }.joined(separator: "&")
}
