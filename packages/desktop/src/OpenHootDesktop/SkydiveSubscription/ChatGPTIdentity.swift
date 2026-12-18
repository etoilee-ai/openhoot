import Foundation
import Security

/// Only keys from OpenAI's fixed JWKS URL are eligible. Never follow URLs in a JWT header.
enum ChatGPTIdentity {
    struct Account: Equatable, Codable, Sendable {
        let subject: String
        let email: String?
    }

    static func verify(
        _ jwt: String, keys: Data, client: String, nonce: String, now: Date = Date()
    ) throws -> Account {
        guard jwt.utf8.count <= 64 * 1024 else { throw VoiceServiceError.identity }
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let invalid = VoiceServiceError.identity
        guard parts.count == 3,
            let header = Data(voiceBase64URL: parts[0]), let payload = Data(voiceBase64URL: parts[1]),
            let signature = Data(voiceBase64URL: parts[2]),
            let fields = try? JSONSerialization.jsonObject(with: header) as? [String: Any],
            fields["alg"] as? String == "RS256", fields["crit"] == nil,
            let kid = fields["kid"] as? String, !kid.isEmpty,
            let key = publicKey(kid, keys: keys),
            SecKeyVerifySignature(
                key, .rsaSignatureMessagePKCS1v15SHA256, Data((parts[0] + "." + parts[1]).utf8) as CFData,
                signature as CFData, nil),
            let claims = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
            claims["iss"] as? String == ChatGPTLogin.issuer, claims["nonce"] as? String == nonce,
            let sub = claims["sub"] as? String, !sub.isEmpty,
            let expiry = claims["exp"] as? Double, expiry > now.timeIntervalSince1970,
            (claims["nbf"] as? Double ?? 0) <= now.timeIntervalSince1970 + 30
        else { throw invalid }
        let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
        guard audiences.contains(client),
            (audiences.count == 1 && claims["azp"] == nil) || claims["azp"] as? String == client
        else { throw invalid }
        return Account(subject: sub, email: claims["email"] as? String)
    }

    static func publicKey(_ id: String, keys: Data) -> SecKey? {
        guard let jwks = try? JSONSerialization.jsonObject(with: keys) as? [String: Any],
            let list = jwks["keys"] as? [[String: Any]],
            let key = list.first(where: { $0["kid"] as? String == id }),
            key["kty"] as? String == "RSA",
            key["alg"] == nil || key["alg"] as? String == "RS256",
            key["use"] == nil || key["use"] as? String == "sig",
            let modulus = Data(voiceBase64URL: key["n"] as? String ?? ""), (256...1024).contains(modulus.count),
            let exponent = Data(voiceBase64URL: key["e"] as? String ?? ""), exponent.count <= 8
        else { return nil }
        func der(_ tag: UInt8, _ value: Data) -> Data {
            let count = value.count
            var result = Data([tag])
            if count < 128 {
                result.append(UInt8(count))
            } else if count < 256 {
                result += Data([0x81, UInt8(count)])
            } else {
                result += Data([0x82, UInt8(count >> 8), UInt8(count & 255)])
            }
            return result + value
        }
        func integer(_ bytes: Data) -> Data {
            der(2, (bytes.first ?? 0) >= 128 ? Data([0]) + bytes : bytes)
        }
        let rsa = der(0x30, integer(modulus) + integer(exponent))
        return SecKeyCreateWithData(
            rsa as CFData,
            [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
    }
}
