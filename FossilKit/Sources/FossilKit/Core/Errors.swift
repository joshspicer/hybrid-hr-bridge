import Foundation

/// Result codes reported by the watch in file-operation responses.
/// Source: requests/fossil_hr/file/ResultCode.java
public enum ResultCode: UInt8, CustomStringConvertible, Sendable {
    case success = 0
    case invalidOperationData = 1
    case operationInProgress = 2
    case missPacket = 3
    case socketBusy = 4
    case verificationFail = 5
    case overflow = 6
    case sizeOverLimit = 7
    case firmwareInternalError = 128
    case firmwareInternalErrorNotOpen = 129
    case firmwareInternalErrorAccessError = 130
    case firmwareInternalErrorNotFound = 131
    case firmwareInternalErrorNotValid = 132
    case firmwareInternalErrorAlreadyCreate = 133
    case firmwareInternalErrorNotEnoughMemory = 134
    case firmwareInternalErrorNotImplemented = 135
    case firmwareInternalErrorNotSupport = 136
    case firmwareInternalErrorSocketBusy = 137
    case firmwareInternalErrorSocketAlreadyOpen = 138
    case firmwareInternalErrorInputDataInvalid = 139
    case firmwareInternalNotAuthenticate = 140
    case firmwareInternalSizeOverLimit = 141

    public var isSuccess: Bool { self == .success }

    public var description: String {
        switch self {
        case .success: return "SUCCESS"
        case .invalidOperationData: return "INVALID_OPERATION_DATA"
        case .operationInProgress: return "OPERATION_IN_PROGRESS"
        case .missPacket: return "MISS_PACKET"
        case .socketBusy: return "SOCKET_BUSY"
        case .verificationFail: return "VERIFICATION_FAIL"
        case .overflow: return "OVERFLOW"
        case .sizeOverLimit: return "SIZE_OVER_LIMIT"
        case .firmwareInternalError: return "FIRMWARE_INTERNAL_ERROR"
        case .firmwareInternalErrorNotOpen: return "FIRMWARE_INTERNAL_ERROR_NOT_OPEN"
        case .firmwareInternalErrorAccessError: return "FIRMWARE_INTERNAL_ERROR_ACCESS_ERROR"
        case .firmwareInternalErrorNotFound: return "FIRMWARE_INTERNAL_ERROR_NOT_FOUND"
        case .firmwareInternalErrorNotValid: return "FIRMWARE_INTERNAL_ERROR_NOT_VALID"
        case .firmwareInternalErrorAlreadyCreate: return "FIRMWARE_INTERNAL_ERROR_ALREADY_CREATE"
        case .firmwareInternalErrorNotEnoughMemory: return "FIRMWARE_INTERNAL_ERROR_NOT_ENOUGH_MEMORY"
        case .firmwareInternalErrorNotImplemented: return "FIRMWARE_INTERNAL_ERROR_NOT_IMPLEMENTED"
        case .firmwareInternalErrorNotSupport: return "FIRMWARE_INTERNAL_ERROR_NOT_SUPPORT"
        case .firmwareInternalErrorSocketBusy: return "FIRMWARE_INTERNAL_ERROR_SOCKET_BUSY"
        case .firmwareInternalErrorSocketAlreadyOpen: return "FIRMWARE_INTERNAL_ERROR_SOCKET_ALREADY_OPEN"
        case .firmwareInternalErrorInputDataInvalid: return "FIRMWARE_INTERNAL_ERROR_INPUT_DATA_INVALID"
        case .firmwareInternalNotAuthenticate: return "FIRMWARE_INTERNAL_NOT_AUTHENTICATE"
        case .firmwareInternalSizeOverLimit: return "FIRMWARE_INTERNAL_SIZE_OVER_LIMIT"
        }
    }

    public static func describe(_ raw: UInt8) -> String {
        ResultCode(rawValue: raw)?.description ?? "UNKNOWN(\(raw))"
    }
}

public enum FossilError: Error, LocalizedError, Equatable {
    case truncated(String)
    case crypto(String)
    case notConnected
    case timeout(String)
    case cancelled
    case unexpectedResponse(String)
    case watchStatus(operation: String, code: UInt8)
    case crcMismatch(expected: UInt32, actual: UInt32)
    case missingKey
    case invalidKey
    case authenticationRejected(UInt8)
    case notAuthenticated
    case invalidFile(String)
    case fileEmpty
    case unsupported(String)
    case appNotInstalled(String)

    public var errorDescription: String? {
        switch self {
        case .truncated(let s): return "Truncated data (\(s))"
        case .crypto(let s): return "Crypto error: \(s)"
        case .notConnected: return "Watch is not connected"
        case .timeout(let s): return "Timed out waiting for the watch (\(s))"
        case .cancelled: return "Operation cancelled"
        case .unexpectedResponse(let s): return "Unexpected response from watch: \(s)"
        case .watchStatus(let op, let code): return "\(op) failed: watch returned \(ResultCode.describe(code))"
        case .crcMismatch(let e, let a): return String(format: "CRC mismatch (expected %08x, got %08x)", e, a)
        case .missingKey: return "No authentication key configured for this watch"
        case .invalidKey: return "Key must be 32 hex characters (16 bytes)"
        case .authenticationRejected(let c): return "Watch rejected the key (\(ResultCode.describe(c))). Double-check the key for this watch."
        case .notAuthenticated: return "This action needs an authenticated connection (set the watch key)"
        case .invalidFile(let s): return "Invalid file: \(s)"
        case .fileEmpty: return "File is empty on the watch"
        case .unsupported(let s): return "Unsupported: \(s)"
        case .appNotInstalled(let s): return "App \(s) is not installed on the watch"
        }
    }
}
