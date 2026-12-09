import CommonCrypto
import CryptoKit
import Foundation
import Security

enum NeteaseCrypto {
    enum Failure: LocalizedError {
        case encryption
        var errorDescription: String? { "无法构造网易云音乐请求。" }
    }

    static func eapiEncrypt(path: String, json: Data) throws -> [String: String] {
        let body = String(decoding: json, as: UTF8.self)
        // 摘要 = MD5("nobody" + /api 路径 + "use" + 原始 JSON + "md5forencrypt") 的小写十六进制。
        // 路径、同一份 JSON 和摘要以 -36cd479b6b5- 分隔，AES-128-ECB 后转为大写十六进制。
        let digest = Insecure.MD5.hash(data: Data("nobody\(path)use\(body)md5forencrypt".utf8))
            .map { String(format: "%02x", $0) }.joined()
        let plaintext = Data([path, body, digest].joined(separator: "-36cd479b6b5-").utf8)
        let ciphertext = try encrypt(plaintext, key: "e82ckenh8dichen8", iv: nil)
        return ["params": ciphertext.map { String(format: "%02X", $0) }.joined()]
    }

    static func weapiEncrypt(json: Data) throws -> [String: String] {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        var rng = SystemRandomNumberGenerator()
        let secret = String((0..<16).map { _ in alphabet[Int.random(in: alphabet.indices, using: &rng)] })
        let iv = "0102030405060708"
        let firstPass = try encrypt(json, key: "0CoJUm6Qyw8W8jud", iv: iv)
        let secondPass = try encrypt(Data(firstPass.base64EncodedString().utf8), key: secret, iv: iv)
        return ["params": secondPass.base64EncodedString(), "encSecKey": try wrap(secret)]
    }

    private static func encrypt(_ plaintext: Data, key: String, iv: String?) throws -> Data {
        var output = Data(count: plaintext.count + kCCBlockSizeAES128)
        var length = 0
        let ivBytes = Data((iv ?? "").utf8)
        let keyBytes = Data(key.utf8)
        let options = iv == nil ? kCCOptionPKCS7Padding | kCCOptionECBMode : kCCOptionPKCS7Padding
        let status = output.withUnsafeMutableBytes { destination in
            plaintext.withUnsafeBytes { source in
                keyBytes.withUnsafeBytes { keyBuffer in
                    ivBytes.withUnsafeBytes { ivBuffer in
                        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(options), keyBuffer.baseAddress, keyBuffer.count,
                                iv == nil ? nil : ivBuffer.baseAddress, source.baseAddress, source.count,
                                destination.baseAddress, destination.count, &length)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw Failure.encryption }
        return Data(output.prefix(length))
    }

    private static let rsaPublicKey: SecKey? = {
        let modulus = "e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152" +
            "b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda" +
            "92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cf" +
            "e4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"
        // PKCS#1 公钥 DER。模数以 00 保持为正整数，公开指数为 65537。
        let hex = "30818902818100" + modulus + "0203010001"
        let bytes = Array(hex.utf8)
        var der = Data()
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let pair = String(decoding: bytes[index...index + 1], as: UTF8.self)
            guard let byte = UInt8(pair, radix: 16) else { return nil }
            der.append(byte)
        }
        let attributes = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic
        ] as CFDictionary
        return SecKeyCreateWithData(der as CFData, attributes, nil)
    }()

    private static func wrap(_ secret: String) throws -> String {
        guard let rsaPublicKey else { throw Failure.encryption }
        // 将反转后的密钥视为大端整数，执行协议规定的无填充 RSA。
        let reversed = Array(secret.utf8.reversed())
        var block = Data(repeating: 0, count: SecKeyGetBlockSize(rsaPublicKey) - reversed.count)
        block.append(contentsOf: reversed)
        guard let encrypted = SecKeyCreateEncryptedData(rsaPublicKey, .rsaEncryptionRaw, block as CFData, nil) else {
            throw Failure.encryption
        }
        return (encrypted as Data).map { String(format: "%02x", $0) }.joined()
    }
}
