import Foundation
import Swifter

extension APIResponse {
    /// Swifter の応答に写す．
    var swifterResponse: HttpResponse {
        switch self {
        case .json(let data, let noStore):
            if noStore {
                return .raw(200, "OK", ["Content-Type": "application/json", "Cache-Control": "no-store"], { try? $0.write([UInt8](data)) })
            }
            return .ok(.data(data, contentType: "application/json"))
        case .text(let message):
            return .ok(.text(message))
        case .webVTT(let vtt):
            return .raw(200, "OK", ["Content-Type": "text/vtt; charset=utf-8"], { try? $0.write(Array(vtt.utf8)) })
        case .badRequest(let message):
            return .badRequest(.text(message))
        case .notFound:
            return .notFound
        case .conflict(let message):
            return .raw(409, "Conflict", ["Content-Type": "text/plain"], { try? $0.write(Array(message.utf8)) })
        case .payloadTooLarge(let message):
            return .raw(413, "Payload Too Large", ["Content-Type": "text/plain"], { try? $0.write(Array(message.utf8)) })
        case .serviceUnavailable(let data):
            return .raw(503, "Service Unavailable", ["Content-Type": "application/json", "Cache-Control": "no-store"], { try? $0.write([UInt8](data)) })
        case .internalError:
            return .internalServerError
        }
    }
}
