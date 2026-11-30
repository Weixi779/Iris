//
//  IrisSessionTransportTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import Foundation
import Testing

@testable import Iris

// Foundation routes URLProtocol subclasses through process-global loading
// state. Plans are request-isolated below, while serialization keeps the
// integration cases from competing for that shared subsystem.
@Suite("Iris session transport", .serialized)
struct IrisSessionTransportTests {
    @Test("Iris stateless configuration has no hidden response state")
    func statelessConfigurationSnapshot() {
        let configuration = IrisNetworkProvider.irisStatelessConfiguration()

        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpAdditionalHeaders == nil)
        #expect(configuration.protocolClasses?.contains { $0 == TestURLProtocol.self } != true)
    }

    @Test("Streams chunks and returns complete data with original response")
    func returnsCompleteStreamedResponse() async throws {
        let expectedData = Data([0, 1, 2, 3, 4, 5])
        let expectedResponse = URLResponse(
            url: TransportTestURL.value,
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
        let transport = try makeTransport(maximumResponseByteCount: expectedData.count)

        let response = try await transport.send(request)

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
                    url: TransportTestURL.value,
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
                    url: TransportTestURL.value,
                    mimeType: "image/png",
                    expectedContentLength: secondData.count,
                    textEncodingName: nil,
                ),
            )
            request.send(data: secondData.prefix(2))
            request.send(data: secondData.suffix(2))
            request.finish()
        }
        let transport = try makeTransport(maximumResponseByteCount: 16)

        async let firstResponse = transport.send(firstRequest)
        async let secondResponse = transport.send(secondRequest)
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
                    url: TransportTestURL.value,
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
        let transport = try makeTransport(
            maximumResponseByteCount: expectedData.count,
        )

        let response = try await transport.send(
            request,
        )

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
                        url: TransportTestURL.value,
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
        let transport = try makeTransport(
            maximumResponseByteCount: maximumResponseByteCount,
        )

        do {
            _ = try await transport.send(request)
            Issue.record("Expected response admission to fail")
        } catch let error as IrisNetworkProvider.Error {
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
                    url: TransportTestURL.value,
                    mimeType: nil,
                    expectedContentLength: -1,
                    textEncodingName: nil,
                ),
            )
            request.send(data: data.prefix(3))
            request.send(data: data.suffix(1))
            request.finish()
        }
        let transport = try makeTransport(maximumResponseByteCount: data.count)

        let response = try await transport.send(request)

        #expect(response.data == data)
    }

    @Test("One byte beyond the cap cancels and returns no partial response")
    func actualAccumulationBeyondCapFails() async throws {
        let stopped = AsyncTestSignal()
        let request = TestURLProtocol.makeRequest(
            start: { request in
                request.send(
                    response: URLResponse(
                        url: TransportTestURL.value,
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
        let transport = try makeTransport(maximumResponseByteCount: 4)

        do {
            _ = try await transport.send(request)
            Issue.record("Expected response admission to fail")
        } catch let error as IrisNetworkProvider.Error {
            expectAccumulatedBytesError(
                error,
                maximumResponseByteCount: 4,
            )
        }
        await stopped.wait()
    }

    @Test("Declared content length can reject before body accumulation")
    func oversizedExpectedContentLengthFailsEarly() async throws {
        let request = TestURLProtocol.makeRequest { request in
            request.send(
                response: HTTPURLResponse(
                    url: TransportTestURL.value,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "5"],
                )!,
            )
            request.finish()
        }
        let transport = try makeTransport(maximumResponseByteCount: 4)

        do {
            _ = try await transport.send(request)
            Issue.record("Expected response admission to fail")
        } catch let error as IrisNetworkProvider.Error {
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
            #expect(declaredContentLength == 5)
        }
    }

    @Test("Declared response length remains Int64 in admission diagnostics")
    func declaredContentLengthDiagnosticDoesNotNarrow() {
        let error = IrisSessionTransport.admissionError(
            expectedContentLength: Int64.max,
            maximumResponseByteCount: 4,
        )

        guard
            case .declaredContentLengthExceedsLimit(
                let maximumResponseByteCount,
                let declaredContentLength,
            ) = error
        else {
            Issue.record("Expected declared-length admission, got \(String(describing: error))")
            return
        }
        #expect(maximumResponseByteCount == 4)
        #expect(declaredContentLength == Int64.max)
    }

    @Test("Small declared length cannot bypass actual accumulation")
    func misleadingSmallExpectedContentLengthStillFails() async throws {
        let request = TestURLProtocol.makeRequest { request in
            request.send(
                response: HTTPURLResponse(
                    url: TransportTestURL.value,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "1"],
                )!,
            )
            request.send(data: Data([1, 2, 3]))
            request.send(data: Data([4, 5]))
            request.finish()
        }
        let transport = try makeTransport(maximumResponseByteCount: 4)

        do {
            _ = try await transport.send(request)
            Issue.record("Expected actual byte accumulation to enforce the cap")
        } catch let error as IrisNetworkProvider.Error {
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
                        url: TransportTestURL.value,
                        mimeType: nil,
                        expectedContentLength: -1,
                        textEncodingName: nil,
                    ),
                )
                started.signal()
            },
            stop: { stopped.signal() },
        )
        let transport = try makeTransport(maximumResponseByteCount: 16)
        let task = Task {
            try await transport.send(request)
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

    private func makeTransport(
        maximumResponseByteCount: Int,
    ) throws -> IrisSessionTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TestURLProtocol.self]
        return IrisSessionTransport(
            configuration: configuration,
            maximumResponseByteCount: maximumResponseByteCount,
        )
    }

    private func expectAccumulatedBytesError(
        _ error: IrisNetworkProvider.Error,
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

    private static let planHeaderField = "X-Iris-Test-Plan"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var plans: [String: Plan] = [:]

    private let planLock = NSLock()
    private var plan: Plan?

    static func makeRequest(
        start: @escaping Start,
        stop: @escaping Stop = {},
    ) -> URLRequest {
        let identifier = UUID().uuidString
        lock.lock()
        plans[identifier] = Plan(start: start, stop: stop)
        lock.unlock()

        var request = URLRequest(url: TransportTestURL.value)
        request.setValue(identifier, forHTTPHeaderField: planHeaderField)
        return request
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: planHeaderField) != nil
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

    func send<DataBytes: DataProtocol>(data: DataBytes) {
        client?.urlProtocol(self, didLoad: Data(data))
    }

    func finish() {
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func takePlan(for request: URLRequest) -> Plan? {
        guard
            let identifier = request.value(
                forHTTPHeaderField: planHeaderField,
            )
        else {
            return nil
        }

        lock.lock()
        let plan = plans.removeValue(forKey: identifier)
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

private enum TransportTestURL {
    static let value = URL(string: "https://iris.tests/network/image")!
}
