import Foundation
import HarborCore

/// The only network code in the app: signed POST /v1/days, and POST /v1/pair once.
struct ReceiverTransport: Transport {
    let settings: SettingsStore

    private static let http = ReceiverHTTP()

    func send(_ body: Data) async throws {
        guard let base = settings.baseURL, let receiverID = settings.receiverID else {
            throw TransportError.notConfigured
        }
        let path = "/v1/days"
        // Signed right before sending: the receiver accepts a signature for a few minutes only.
        let headers = try HarborSignature.headers(signer: try DeviceKey.load(), receiverID: receiverID,
                                                  method: "POST", path: path, body: body)
        _ = try await post(base, path: path, body: body, headers: headers)
    }

    /// One-time pairing with the code shown on the receiver computer. Stores the receiver id on success.
    func pair(code: String) async throws {
        guard let base = settings.baseURL else { throw TransportError.notConfigured }
        let signer = try DeviceKey.loadOrCreate()
        let body = try Pairing.request(code: code, signer: signer, name: "iPhone")
        let answer = try await post(base, path: "/v1/pair", body: body, headers: [:])
        settings.receiverID = try Pairing.receiverID(from: answer, code: code, signer: signer)
    }

    private func post(_ base: URL, path: String, body: Data, headers: [String: String]) async throws -> Data {
        try await Self.http.post(base, path: path, body: body, headers: headers)
    }
}
