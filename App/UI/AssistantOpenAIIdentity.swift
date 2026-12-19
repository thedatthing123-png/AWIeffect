import Foundation
import Security

enum AssistantOpenAIIdentity {
    private static let issuer = "https://auth.openai.com"

    static func verify(_ token: String, clientID: String, nonce: String) async throws -> String {
        let failure = AssistantFailure.message("The ChatGPT account identity could not be verified.")
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard token.utf8.count <= 65_536, parts.count == 3,
              let header = try object(parts[0]), header["alg"] as? String == "RS256",
              let kid = header["kid"] as? String, !kid.isEmpty,
              let claims = try object(parts[1]), let signature = decode(parts[2]) else { throw failure }

        let request = URLRequest(url: URL(string: issuer + "/.well-known/jwks.json")!, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let keys = json["keys"] as? [[String: Any]] else { throw failure }
        let matches = keys.filter { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" && ($0["alg"] as? String ?? "RS256") == "RS256" }
        guard matches.count == 1, let jwk = matches.first,
              let n = jwk["n"] as? String, let e = jwk["e"] as? String, let modulus = decode(n), let exponent = decode(e),
              modulus.count >= 256, !exponent.isEmpty else { throw failure }
        let keyBytes = der(0x30, integer(modulus) + integer(exponent))
        let attributes = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeyClass as String: kSecAttrKeyClassPublic] as CFDictionary
        guard let key = SecKeyCreateWithData(keyBytes as CFData, attributes, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil) else {
            throw failure
        }

        let audience = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        let now = Date().timeIntervalSince1970
        guard claims["iss"] as? String == issuer, audience.contains(clientID),
              audience.count == 1 || claims["azp"] as? String == clientID,
              claims["nonce"] as? String == nonce,
              let exp = claims["exp"] as? Double, exp > now - 5,
              let issued = claims["iat"] as? Double, issued <= now + 5,
              let subject = claims["sub"] as? String,
              !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw failure }
        return subject
    }

    private static func object(_ part: Substring) throws -> [String: Any]? {
        guard let bytes = decode(part) else { return nil }
        return try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
    }

    private static func decode(_ part: some StringProtocol) -> Data? {
        let encoded = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: encoded + String(repeating: "=", count: (4 - encoded.count % 4) % 4))
    }

    // Security imports RSA public keys as a DER sequence of two positive integers.
    private static func integer(_ bytes: Data) -> Data {
        let value = Data(bytes.drop(while: { $0 == 0 }))
        guard let first = value.first else { return der(0x02, Data([0])) }
        return der(0x02, first & 0x80 == 0 ? value : Data([0]) + value)
    }

    private static func der(_ tag: UInt8, _ value: Data) -> Data {
        if value.count < 128 { return Data([tag, UInt8(value.count)]) + value }
        var count = value.count
        var length: [UInt8] = []
        while count > 0 {
            length.insert(UInt8(count & 0xff), at: 0)
            count >>= 8
        }
        return Data([tag, 0x80 | UInt8(length.count)] + length) + value
    }
}
