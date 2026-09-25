import Foundation
import Testing
@testable import LLMBar

/// Intercepts all requests made through a session configured with this
/// protocol and answers them from routes registered by host + path.
/// Route-based registration keeps parallel tests from stealing each
/// other's responses.
final class MockURLProtocol: URLProtocol {
    private static let lock = NSLock()

    /// Guarded by `lock`; the annotation silences Swift 6's check for
    /// externally synchronized state.
    nonisolated(unsafe) private static var routes: [String: (URLRequest) -> (Int, String)] = [:]

    static func register(path: String, respond: @escaping (URLRequest) -> (Int, String)) {
        lock.lock()
        defer { lock.unlock() }
        routes[path] = respond
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        routes = [:]
    }

    private static func respond(to request: URLRequest) -> (Int, String)? {
        guard let url = request.url else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let key = "\(url.host ?? "")\(url.path)"
        let route = routes[key] ?? routes[url.path]
        return route?(request)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let (status, body) = MockURLProtocol.respond(to: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

enum Fixtures {
    /// Points ProviderClient at a session backed by MockURLProtocol.
    /// Tests that can reach more than one endpoint must register every
    /// path they touch, since routes persist across the whole run.
    static func activate() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        ProviderClient.urlSession = URLSession(configuration: configuration)
    }

    static func route(_ path: String, respond: @escaping (URLRequest) -> (Int, String)) {
        MockURLProtocol.register(path: path, respond: respond)
    }

    static func routeOK(_ path: String, body: String) {
        route(path) { _ in (200, body) }
    }

    static func ok(_ body: String) -> (Int, String) { (200, body) }
}
