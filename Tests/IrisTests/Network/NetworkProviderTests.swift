//
//  NetworkProviderTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import Foundation
import Testing

@testable import Iris

@Suite("Iris network provider", .serialized)
struct NetworkProviderTests {
    @Test("Default response cap is finite and positive")
    func defaultResponseCapIsFinite() {
        #expect(IrisNetworkProvider.defaultMaximumResponseByteCount > 0)
        #expect(
            IrisNetworkProvider.defaultMaximumResponseByteCount <= 200 * 1_024 * 1_024,
        )
    }

    @Test(arguments: [0, -1])
    func rejectsInvalidExplicitResponseCap(maximumResponseByteCount: Int) {
        do {
            _ = try IrisNetworkProvider(
                maximumResponseByteCount: maximumResponseByteCount,
            )
            Issue.record("Expected an invalid response cap error")
        } catch let error as IrisNetworkProvider.Error {
            guard case .invalidMaximumResponseByteCount(let actualValue) = error else {
                Issue.record("Expected an invalid response cap, got \(error)")
                return
            }
            #expect(actualValue == maximumResponseByteCount)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Preparing a request does not start response work")
    func requestPreparationIsCold() async throws {
        let started = ProviderTestSignal()
        let request = ProviderURLProtocol.makeRequest { request in
            started.signal()
            request.send(
                statusCode: 200,
                data: Data([1, 2, 3]),
            )
        }
        let provider = try makeProvider()

        let prepared = try await provider.request(for: request.url!)

        #expect(!started.hasSignalled)
        let responseTask = Task { try await prepared.response() }
        await started.wait()
        let response = try await responseTask.value
        #expect(response.data == Data([1, 2, 3]))
    }

    @Test("Default request identity uses the complete URL")
    func requestIdentityUsesCompleteURL() async throws {
        let url = try #require(
            URL(string: "https://cdn.example.com/image@200x200.png?quality=80&v=2"),
        )
        let provider = IrisNetworkProvider()

        let request = try await provider.request(for: url)

        #expect(request.identity == ImageNetworkRequestIdentity(url))
    }

    @Test(arguments: [200, 204, 299])
    func acceptsSuccessfulHTTPStatus(statusCode: Int) async throws {
        let expectedData = Data([1, 2, 3])
        let request = ProviderURLProtocol.makeRequest { request in
            request.send(statusCode: statusCode, data: expectedData)
        }
        let provider = try makeProvider()

        let response = try await provider.request(for: request.url!).response()

        #expect(response.data == expectedData)
        #expect((response.urlResponse as? HTTPURLResponse)?.statusCode == statusCode)
    }

    @Test("Rejects non-success HTTP status without discarding response")
    func rejectsHTTPFailureStatus() async throws {
        let request = ProviderURLProtocol.makeRequest { request in
            request.send(statusCode: 404, data: Data([4, 0, 4]))
        }
        let provider = try makeProvider()

        do {
            _ = try await provider.request(for: request.url!).response()
            Issue.record("Expected a non-success HTTP status error")
        } catch let error as IrisNetworkProvider.Error {
            guard case .unacceptableHTTPStatus(let response) = error else {
                Issue.record("Expected an unacceptable HTTP status, got \(error)")
                return
            }
            #expect(response.statusCode == 404)
        }
    }

    @Test("A prepared request keeps the internal transport alive")
    func requestOwnsTransportUntilReleased() async throws {
        var transport: IrisSessionTransport? = try makeTransport()
        weak let weakTransport = transport
        var provider: IrisNetworkProvider? = IrisNetworkProvider(transport: transport!)
        var request: ImageNetworkRequest? = try await provider?.request(
            for: ProviderTestURL.value,
        )

        transport = nil
        provider = nil
        #expect(weakTransport != nil)

        request = nil
        #expect(request == nil)
        #expect(weakTransport == nil)
    }

    private func makeProvider() throws -> IrisNetworkProvider {
        try IrisNetworkProvider(transport: makeTransport())
    }

    private func makeTransport() throws -> IrisSessionTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProviderURLProtocol.self]
        return IrisSessionTransport(
            configuration: configuration,
            maximumResponseByteCount: 1_024,
        )
    }
}

private final class ProviderURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Start = @Sendable (ProviderURLProtocol) -> Void

    private static let lock = NSLock()
    nonisolated(unsafe) private static var starts: [URL: Start] = [:]

    static func makeRequest(start: @escaping Start) -> URLRequest {
        let url = URL(
            string: "https://iris.tests/provider/\(UUID().uuidString)",
        )!
        lock.lock()
        starts[url] = start
        lock.unlock()
        return URLRequest(url: url)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == ProviderTestURL.value.host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        let start = Self.starts.removeValue(forKey: url)
        Self.lock.unlock()
        start?(self)
    }

    override func stopLoading() {}

    func send(statusCode: Int, data: Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil,
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class ProviderTestSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isSignalled = false
    private var continuation: CheckedContinuation<Void, Never>?

    var hasSignalled: Bool {
        lock.withLock { isSignalled }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isSignalled {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func signal() {
        lock.lock()
        guard !isSignalled else {
            lock.unlock()
            return
        }
        isSignalled = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}

private enum ProviderTestURL {
    static let value = URL(string: "https://iris.tests/provider")!
}
