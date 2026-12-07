import Foundation
import ReaderCore

enum JSONSupport {
    static func data(_ object: JSONObject) -> Data {
        object.canonicalJSONData()
    }

    static func jsonObject(from data: Data) throws -> JSONObject {
        guard let object = JSONValue.parseObject(data: data) else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "expected a JSON object")
        }
        return object
    }

    static func extras(from object: JSONObject) -> JSONObject {
        object.object("extras") ?? [:]
    }
}
