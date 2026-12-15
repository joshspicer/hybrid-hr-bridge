import Foundation

/// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320) — java.util.zip.CRC32.
/// Used for: transfer integrity (watch acks carry CRC32 of the bytes sent / received),
/// notification package-name hashes and asset file names.
public enum CRC32 {
    private static let table: [UInt32] = makeTable(polynomial: 0xEDB8_8320)

    public static func checksum<D: Sequence>(_ bytes: D) -> UInt32 where D.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes { crc = (crc >> 8) ^ table[Int((crc ^ UInt32(b)) & 0xFF)] }
        return crc ^ 0xFFFF_FFFF
    }

    public static func checksum(_ string: String) -> UInt32 { checksum(Array(string.utf8)) }
}

/// CRC-32C (Castagnoli, reflected polynomial 0x82F63B78) — java.util.zip.CRC32C.
/// Used for the 4-byte trailer of every "file" (FilePutRequest.createFilePayload, .wapp files).
public enum CRC32C {
    private static let table: [UInt32] = makeTable(polynomial: 0x82F6_3B78)

    public static func checksum<D: Sequence>(_ bytes: D) -> UInt32 where D.Element == UInt8 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes { crc = (crc >> 8) ^ table[Int((crc ^ UInt32(b)) & 0xFF)] }
        return crc ^ 0xFFFF_FFFF
    }
}

private func makeTable(polynomial: UInt32) -> [UInt32] {
    (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ polynomial : c >> 1 }
        return c
    }
}
