import Foundation

// Placeholder. CI overwrites this from a GitHub Actions secret; never commit a real key.
enum EmbeddedSecrets {
    static let xaiMask: [UInt8] = []
    static let xaiObf: String = ""

    static var xaiKey: String {
        guard !xaiMask.isEmpty, let data = Data(base64Encoded: xaiObf) else { return "" }
        let bytes = data.enumerated().map { $0.element ^ xaiMask[$0.offset % xaiMask.count] }
        return String(decoding: bytes, as: UTF8.self)
    }
}
