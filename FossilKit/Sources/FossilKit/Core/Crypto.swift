import Foundation
import CommonCrypto

/// AES primitives used by the Hybrid HR protocol.
///
/// - Authentication (VerifyPrivateKeyRequest.java): AES-128/CBC/NoPadding with an all-zero IV.
/// - Encrypted file transfer (FileEncryptedGetRequest / FileEncryptedPutRequest.java): AES-128/CTR/NoPadding.
///   Java's CTR implementation increments the whole 16-byte counter as a big-endian integer, which is
///   CommonCrypto's `kCCModeOptionCTR_BE`.
public enum AES {
    public static func cbcEncrypt(_ data: Data, key: Data) throws -> Data {
        try cbc(CCOperation(kCCEncrypt), data, key: key)
    }

    public static func cbcDecrypt(_ data: Data, key: Data) throws -> Data {
        try cbc(CCOperation(kCCDecrypt), data, key: key)
    }

    /// CTR is symmetric — the same call encrypts and decrypts.
    public static func ctr(_ data: Data, key: Data, iv: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128 else { throw FossilError.crypto("key must be 16 bytes") }
        guard iv.count == kCCBlockSizeAES128 else { throw FossilError.crypto("iv must be 16 bytes") }
        var cryptor: CCCryptorRef?
        var status = key.withUnsafeBytes { k in
            iv.withUnsafeBytes { v in
                CCCryptorCreateWithMode(
                    CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), v.baseAddress, k.baseAddress, key.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        guard status == kCCSuccess, let cryptor else { throw FossilError.crypto("CTR init failed (\(status))") }
        defer { CCCryptorRelease(cryptor) }
        var out = Data(count: data.count)
        var moved = 0
        status = data.withUnsafeBytes { input in
            out.withUnsafeMutableBytes { output in
                CCCryptorUpdate(cryptor, input.baseAddress, data.count, output.baseAddress, data.count, &moved)
            }
        }
        guard status == kCCSuccess else { throw FossilError.crypto("CTR update failed (\(status))") }
        return out.prefix(moved)
    }

    private static func cbc(_ op: CCOperation, _ data: Data, key: Data) throws -> Data {
        guard key.count == kCCKeySizeAES128 else { throw FossilError.crypto("key must be 16 bytes") }
        guard data.count % kCCBlockSizeAES128 == 0 else { throw FossilError.crypto("CBC input must be block aligned") }
        let iv = Data(count: kCCBlockSizeAES128)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var moved = 0
        let outCapacity = out.count
        let status = key.withUnsafeBytes { k in
            iv.withUnsafeBytes { v in
                data.withUnsafeBytes { input in
                    out.withUnsafeMutableBytes { output in
                        CCCrypt(op, CCAlgorithm(kCCAlgorithmAES), 0, k.baseAddress, key.count, v.baseAddress,
                                input.baseAddress, data.count, output.baseAddress, outCapacity, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw FossilError.crypto("CBC failed (\(status))") }
        return out.prefix(moved)
    }

    public static func randomBytes(_ count: Int) -> Data {
        var d = Data(count: count)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        return d
    }
}
