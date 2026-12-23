import Foundation

/// The requests to the relay.
struct Relay: Sendable {
    struct Failure: Error, Equatable { let status: Int }

    struct Device: Decodable {
        let id, name: String
        let approved: Bool
        let publicKey, commitment, nonce, reveal, sealedKey: String?
    }

    struct Change: Decodable {
        let id: String
        let seq: Int64
        let deleted: Bool
    }

    let url: URL
    let token: String

    func request(_ method: String, _ path: String, _ body: Data? = nil, type: String = "application/json") -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: url)!)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    @discardableResult
    static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await System.fetch(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard 200..<300 ~= status else { throw Failure(status: status) }
        return data
    }

    func get<T: Decodable>(_ path: String) async throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: await Self.send(request("GET", path)))
    }

    func put(_ path: String, _ body: [String: String]) async throws {
        try await Self.send(request("PUT", path, JSONEncoder().encode(body)))
    }

    func object(_ name: String) async throws -> Data { try await Self.send(request("GET", "/objects/\(name)")) }

    func put(object name: String, _ sealed: Data) async throws -> Int64 {
        struct Answer: Decodable { let seq: Int64 }
        let request = request("PUT", "/objects/\(name)", sealed, type: "application/octet-stream")
        return try JSONDecoder().decode(Answer.self, from: await Self.send(request)).seq
    }

    /// A thing that is gone already is not an error.
    func delete(_ path: String) async throws {
        do { try await Self.send(request("DELETE", path)) } catch let failure as Failure where failure.status == 404 {}
    }
}
