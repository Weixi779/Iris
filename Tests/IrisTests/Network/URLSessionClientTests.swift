//
//  URLSessionClientTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import IrisTestSupport
import Testing

@testable import Iris

// Foundation routes URLProtocol subclasses through process-global loading
// state. Plans are request-isolated below, while serialization keeps the
// integration cases from competing for that shared subsystem.
@Suite("URLSession client", .serialized)
struct URLSessionClientTests {
    @Test("Default response cap is finite and positive")
    func defaultResponseCapIsFinite() {
        #expect(URLSessionClient.defaultMaximumResponseByteCount > 0)
        #expect(
            URLSessionClient.defaultMaximumResponseByteCount <= 200 * 1_024 * 1_024,
        )
    }

    @Test(arguments: [0, -1])
    func rejectsInvalidExplicitResponseCap(maximumResponseByteCount: Int) {
        do {
            _ = try URLSessionClient(
                maximumResponseByteCount: maximumResponseByteCount,
            )
            Issue.record("Expected an invalid response cap error")
        } catch let error as NetworkError {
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
        let started = AsyncTestSignal()
        let request = TestURLProtocol.makeRequest { request in
            started.signal()
            request.send(
                statusCode: 200,
                data: Data([1, 2, 3]),
            )
        }
        let client = makeClient()

        let prepared = try await client.request(for: request.url!)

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
        let client = URLSessionClient()

        let request = try await client.request(for: url)

        #expect(request.identity == NetworkRequest.Identity(url))
    }

    @Test(arguments: [200, 204, 299])
    func acceptsSuccessfulHTTPStatus(statusCode: Int) async throws {
        let expectedData = Data([1, 2, 3])
        let request = TestURLProtocol.makeRequest { request in
            request.send(statusCode: statusCode, data: expectedData)
        }
        let client = makeClient()

        let response = try await client.request(for: request.url!).response()

        #expect(response.data == expectedData)
        #expect((response.urlResponse as? HTTPURLResponse)?.statusCode == statusCode)
    }

    @Test("Rejects non-success HTTP status without discarding response")
    func rejectsHTTPFailureStatus() async throws {
        let request = TestURLProtocol.makeRequest { request in
            request.send(statusCode: 404, data: Data([4, 0, 4]))
        }
        let client = makeClient()

        do {
            _ = try await client.request(for: request.url!).response()
            Issue.record("Expected a non-success HTTP status error")
        } catch let error as NetworkError {
            guard case .unacceptableHTTPStatus(let response) = error else {
                Issue.record("Expected an unacceptable HTTP status, got \(error)")
                return
            }
            #expect(response.statusCode == 404)
        }
    }

    @Test("A prepared request outlives the client that created it")
    func preparedRequestRetainsSession() async throws {
        let expectedData = Data([1, 2, 3])
        let request = TestURLProtocol.makeRequest { request in
            request.send(statusCode: 200, data: expectedData)
        }
        var client: URLSessionClient? = makeClient()
        let prepared = try await #require(client).request(for: request.url!)
        client = nil

        let response = try await prepared.response()

        #expect(response.data == expectedData)
    }

    @Test("A cancelled caller does not start URL loading")
    func cancelledCallerDoesNotStartLoading() async throws {
        let started = AsyncTestSignal()
        let request = TestURLProtocol.makeRequest { request in
            started.signal()
            request.send(statusCode: 200, data: Data())
        }
        defer { TestURLProtocol.discardPlan(for: request) }
        let prepared = try await makeClient().request(for: request.url!)
        let gate = TestGate()
        let task = Task {
            await gate.wait()
            return try await prepared.response()
        }

        task.cancel()
        await gate.open()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        #expect(!started.hasSignalled)
    }

    @Test("URL loading errors retain their original type", arguments: [URLError.Code.timedOut, .cancelled])
    func preservesURLLoadingErrors(code: URLError.Code) async throws {
        let request = TestURLProtocol.makeRequest { request in
            request.fail(with: URLError(code))
        }
        let client = makeClient()

        await #expect {
            try await client.request(for: request.url!).response()
        } throws: { error in
            (error as? URLError)?.code == code
        }
    }

    @Test("Cancellation reaches a task registered before or after it", arguments: [false, true])
    func cancellationSurvivesTaskRegistration(cancelBeforeRegistration: Bool) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: TestURL.value)
        let cancellation = URLSessionClient.Cancellation()

        if cancelBeforeRegistration { cancellation.cancel() }
        cancellation.forward(to: task)
        if !cancelBeforeRegistration { cancellation.cancel() }

        #expect(task.state == .canceling || task.state == .completed)
    }

    @Test("Stateless configuration has no hidden response state")
    func statelessConfigurationSnapshot() {
        let configuration = URLSessionClient.statelessConfiguration()

        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpAdditionalHeaders == nil)
        #expect(configuration.protocolClasses?.contains { $0 == TestURLProtocol.self } != true)
    }

    @Test("Collects chunks and returns complete data with original response")
    func returnsCompleteResponse() async throws {
        let expectedData = Data([0, 1, 2, 3, 4, 5])
        let expectedResponse = URLResponse(
            url: TestURL.value,
            mimeType: "image/png",
            expectedContentLength: expectedData.count,
            textEncodingName: nil,
        )
        let request = TestURLProtocol.makeRequest { request in
            request.send(response: expectedResponse)
            request.send(data: expectedData.prefix(2))
            request.send(data: expectedData.dropFirst(2))
            request.finish()
        }
        let client = makeClient(maximumResponseByteCount: expectedData.count)

        let response = try await client.request(for: request.url!).response()

        #expect(response.data == expectedData)
        #expect(response.urlResponse?.url == expectedResponse.url)
        #expect(response.urlResponse?.mimeType == expectedResponse.mimeType)
        #expect(
            response.urlResponse?.expectedContentLength == expectedResponse.expectedContentLength,
        )
    }

    @Test("Task-specific collectors keep responses isolated")
    func taskSpecificCollectorsKeepResponsesIsolated() async throws {
        let firstData = Data([1, 1, 1])
        let secondData = Data([2, 2, 2, 2])
        let firstRequest = TestURLProtocol.makeRequest { request in
            request.send(
                response: URLResponse(
                    url: TestURL.value,
                    mimeType: "image/png",
                    expectedContentLength: firstData.count,
                    textEncodingName: nil,
                ),
            )
            request.send(data: firstData)
            request.finish()
        }
        let secondRequest = TestURLProtocol.makeRequest { request in
            request.send(
                response: URLResponse(
                    url: TestURL.value,
                    mimeType: "image/png",
                    expectedContentLength: secondData.count,
                    textEncodingName: nil,
                ),
            )
            request.send(data: secondData.prefix(2))
            request.send(data: secondData.suffix(2))
            request.finish()
        }
        let client = makeClient(maximumResponseByteCount: 16)

        async let firstResponse = client.request(for: firstRequest.url!).response()
        async let secondResponse = client.request(for: secondRequest.url!).response()
        let responses = try await (firstResponse, secondResponse)

        #expect(responses.0.data == firstData)
        #expect(responses.1.data == secondData)
    }

    @Test("Accumulates a multi-megabyte response from multiple chunks")
    func multiMegabyteChunkedResponseSucceeds() async throws {
        let chunks = (0..<8).map { index in
            Data(repeating: UInt8(index), count: 512 * 1_024)
        }
        let expectedData = chunks.reduce(into: Data()) { result, chunk in
            result.append(chunk)
        }
        let request = TestURLProtocol.makeRequest { request in
            request.send(
                response: URLResponse(
                    url: TestURL.value,
                    mimeType: "image/png",
                    expectedContentLength: -1,
                    textEncodingName: nil,
                ),
            )
            for chunk in chunks {
                request.send(data: chunk)
            }
            request.finish()
        }
        let client = makeClient(
            maximumResponseByteCount: expectedData.count,
        )

        let response = try await client.request(for: request.url!).response()

        #expect(response.data == expectedData)
    }

    @Test("Rejects a multi-megabyte chunk that crosses the response cap")
    func multiMegabyteChunkedResponseBeyondCapFails() async throws {
        let chunkByteCount = 1 * 1_024 * 1_024
        let maximumResponseByteCount = 3 * chunkByteCount
        let stopped = AsyncTestSignal()
        let request = TestURLProtocol.makeRequest(
            start: { request in
                request.send(
                    response: URLResponse(
                        url: TestURL.value,
                        mimeType: "image/png",
                        expectedContentLength: -1,
                        textEncodingName: nil,
                    ),
                )
                for byte in UInt8(0)...UInt8(3) {
                    request.send(data: Data(repeating: byte, count: chunkByteCount))
                }
                request.finish()
            },
            stop: { stopped.signal() },
        )
        let client = makeClient(
            maximumResponseByteCount: maximumResponseByteCount,
        )

        do {
            _ = try await client.request(for: request.url!).response()
            Issue.record("Expected response admission to fail")
        } catch let error as NetworkError {
            expectAccumulatedBytesError(
                error,
                maximumResponseByteCount: maximumResponseByteCount,
            )
        }
        await stopped.wait()
    }

    @Test("Exactly the byte cap is accepted")
    func exactByteCapSucceeds() async throws {
        let data = Data([1, 2, 3, 4])
        let request = TestURLProtocol.makeRequest { request in
            request.send(
                response: URLResponse(
                    url: TestURL.value,
                    mimeType: nil,
                    expectedContentLength: -1,
                    textEncodingName: nil,
                ),
            )
            request.send(data: data.prefix(3))
            request.send(data: data.suffix(1))
            request.finish()
        }
        let client = makeClient(maximumResponseByteCount: data.count)

        let response = try await client.request(for: request.url!).response()

        #expect(response.data == data)
    }

    @Test("One byte beyond the cap cancels and returns no partial response")
    func actualAccumulationBeyondCapFails() async throws {
        let stopped = AsyncTestSignal()
        let request = TestURLProtocol.makeRequest(
            start: { request in
                request.send(
                    response: URLResponse(
                        url: TestURL.value,
                        mimeType: nil,
                        expectedContentLength: -1,
                        textEncodingName: nil,
                    ),
                )
                request.send(data: Data([1, 2, 3, 4]))
                request.send(data: Data([5]))
                request.finish()
            },
            stop: { stopped.signal() },
        )
        let client = makeClient(maximumResponseByteCount: 4)

        do {
            _ = try await client.request(for: request.url!).response()
            Issue.record("Expected response admission to fail")
        } catch let error as NetworkError {
            expectAccumulatedBytesError(
                error,
                maximumResponseByteCount: 4,
            )
        }
        await stopped.wait()
    }

    @Test("Declared content length can reject before body accumulation", arguments: [Int64(5), Int64.max])
    func oversizedExpectedContentLengthFailsEarly(length: Int64) async throws {
        let request = TestURLProtocol.makeRequest { request in
            request.send(
                response: HTTPURLResponse(
                    url: TestURL.value,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": String(length)],
                )!,
            )
            request.finish()
        }
        let client = makeClient(maximumResponseByteCount: 4)

        do {
            _ = try await client.request(for: request.url!).response()
            Issue.record("Expected response admission to fail")
        } catch let error as NetworkError {
            guard
                case .declaredContentLengthExceedsLimit(
                    let maximumResponseByteCount,
                    let declaredContentLength,
                ) = error
            else {
                Issue.record("Expected declared-length admission, got \(error)")
                return
            }
            #expect(maximumResponseByteCount == 4)
            #expect(declaredContentLength == length)
        }
    }

    @Test("Small declared length cannot bypass actual accumulation")
    func misleadingSmallExpectedContentLengthStillFails() async throws {
        let request = TestURLProtocol.makeRequest { request in
            request.send(
                response: HTTPURLResponse(
                    url: TestURL.value,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "1"],
                )!,
            )
            request.send(data: Data([1, 2, 3]))
            request.send(data: Data([4, 5]))
            request.finish()
        }
        let client = makeClient(maximumResponseByteCount: 4)

        do {
            _ = try await client.request(for: request.url!).response()
            Issue.record("Expected actual byte accumulation to enforce the cap")
        } catch let error as NetworkError {
            expectAccumulatedBytesError(
                error,
                maximumResponseByteCount: 4,
            )
        }
    }

    @Test("Swift task cancellation reaches the URL loading task")
    func taskCancellationStopsURLLoading() async throws {
        let started = AsyncTestSignal()
        let stopped = AsyncTestSignal()
        let request = TestURLProtocol.makeRequest(
            start: { request in
                request.send(
                    response: URLResponse(
                        url: TestURL.value,
                        mimeType: nil,
                        expectedContentLength: -1,
                        textEncodingName: nil,
                    ),
                )
                started.signal()
            },
            stop: { stopped.signal() },
        )
        let client = makeClient(maximumResponseByteCount: 16)
        let task = Task {
            try await client.request(for: request.url!).response()
        }

        await started.wait()
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            // Expected.
        }
        await stopped.wait()
    }

    @Test("A protocol instance retains its own stop plan")
    func protocolInstanceStopPlanIsIsolated() {
        let firstStopped = AsyncTestSignal()
        let secondStopped = AsyncTestSignal()
        let firstRequest = TestURLProtocol.makeRequest(
            start: { _ in },
            stop: { firstStopped.signal() },
        )
        let secondRequest = TestURLProtocol.makeRequest(
            start: { _ in },
            stop: { secondStopped.signal() },
        )
        let firstProtocol = TestURLProtocol(
            request: firstRequest,
            cachedResponse: nil,
            client: nil,
        )
        let secondProtocol = TestURLProtocol(
            request: secondRequest,
            cachedResponse: nil,
            client: nil,
        )
        firstProtocol.startLoading()
        secondProtocol.startLoading()

        firstProtocol.stopLoading()

        #expect(firstStopped.hasSignalled)
        #expect(!secondStopped.hasSignalled)
        secondProtocol.stopLoading()
    }

    private func makeClient(
        maximumResponseByteCount: Int = 1_024,
    ) -> URLSessionClient {
        let configuration = URLSessionClient.statelessConfiguration()
        configuration.protocolClasses = [TestURLProtocol.self]
        return URLSessionClient(
            configuration: configuration,
            maximumResponseByteCount: maximumResponseByteCount,
        )
    }

    private func expectAccumulatedBytesError(
        _ error: NetworkError,
        maximumResponseByteCount: Int,
    ) {
        guard
            case .accumulatedBytesExceedLimit(
                let
                    actualMaximumResponseByteCount,
                let
                    receivedByteCount,
                let
                    incomingByteCount,
            ) = error
        else {
            Issue.record("Expected accumulated-byte admission, got \(error)")
            return
        }

        #expect(actualMaximumResponseByteCount == maximumResponseByteCount)
        #expect(receivedByteCount <= maximumResponseByteCount)
        #expect(incomingByteCount > 0)
        #expect(receivedByteCount + incomingByteCount > maximumResponseByteCount)
    }
}

private final class TestURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Start = @Sendable (TestURLProtocol) -> Void
    typealias Stop = @Sendable () -> Void

    private struct Plan: Sendable {
        let start: Start
        let stop: Stop
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var plans: [URL: Plan] = [:]

    private let planLock = NSLock()
    private var plan: Plan?

    static func makeRequest(
        start: @escaping Start,
        stop: @escaping Stop = {},
    ) -> URLRequest {
        let url = TestURL.value.appendingPathComponent(UUID().uuidString)
        lock.lock()
        plans[url] = Plan(start: start, stop: stop)
        lock.unlock()

        return URLRequest(url: url)
    }

    static func discardPlan(for request: URLRequest) {
        _ = takePlan(for: request)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == TestURL.value.host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let plan = Self.takePlan(for: request) else {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.resourceUnavailable),
            )
            return
        }

        planLock.lock()
        self.plan = plan
        planLock.unlock()
        plan.start(self)
    }

    override func stopLoading() {
        planLock.lock()
        let plan = plan
        self.plan = nil
        planLock.unlock()
        plan?.stop()
    }

    func send(response: URLResponse) {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func send(statusCode: Int, data: Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: nil,
        )!
        send(response: response)
        send(data: data)
        finish()
    }

    func send<DataBytes: DataProtocol>(data: DataBytes) {
        client?.urlProtocol(self, didLoad: Data(data))
    }

    func finish() {
        client?.urlProtocolDidFinishLoading(self)
    }

    func fail(with error: any Error) {
        client?.urlProtocol(self, didFailWithError: error)
    }

    private static func takePlan(for request: URLRequest) -> Plan? {
        guard let url = request.url else { return nil }

        lock.lock()
        let plan = plans.removeValue(forKey: url)
        lock.unlock()
        return plan
    }
}

private final class AsyncTestSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isSignalled = false
    private var continuation: CheckedContinuation<Void, Never>?

    var hasSignalled: Bool {
        lock.lock()
        let isSignalled = isSignalled
        lock.unlock()
        return isSignalled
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

private enum TestURL {
    static let value = URL(string: "https://iris.tests/network/image")!
}
