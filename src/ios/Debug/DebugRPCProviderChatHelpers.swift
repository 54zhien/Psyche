#if DEBUG
import Foundation
import UIKit

// MARK: - Error helpers

struct DebugRPCErr: Error {
    let code: Int
    let message: String
    init(_ code: Int, _ message: String) {
        self.code = code
        self.message = message
    }
}

func require<T>(_ value: T?, _ name: String) throws -> T {
    guard let v = value else {
        throw DebugRPCErr(-32602, "Missing required param: \(name)")
    }
    return v
}

func iso8601(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: date)
}


#endif
