//
//  PipelineFeatureTestSupport.swift
//  IrisCacheTests
//
//  Created by weixi on 2026/9/12.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Iris
import IrisTestSupport

enum FeatureFailure: Error { case expected }

actor FeatureCalls {
    private(set) var names: [String] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func record(_ name: String) {
        names.append(name)
        let ready = waiters.filter { names.count >= $0.0 }
        waiters.removeAll { names.count >= $0.0 }
        ready.forEach { $0.1.resume() }
    }

    func wait(for count: Int) async {
        guard names.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

actor FeatureProvider: ImageNetworkProvider {
    let data: Data
    let failures: Set<URL>
    let release: TestGate?
    let compared: TestGate?
    let started = FeatureCalls()
    let cancelled = TestGate()
    private(set) var active = 0
    private(set) var peakActive = 0

    init(data: Data, failures: Set<URL> = [], release: TestGate? = nil, compared: TestGate? = nil) {
        self.data = data
        self.failures = failures
        self.release = release
        self.compared = compared
    }

    func request(for url: URL) -> ImageNetworkRequest {
        let identity = ImageNetworkRequestIdentity(FeatureNetworkIdentity(url: url, compared: compared))
        return ImageNetworkRequest(identity: identity) { try await self.response(for: url) }
    }

    private func response(for url: URL) async throws -> ImageNetworkResponse {
        active += 1
        peakActive = max(peakActive, active)
        defer { active -= 1 }
        await started.record(url.absoluteString)
        try await withTaskCancellationHandler {
            await release?.wait()
            try Task.checkCancellation()
        } onCancel: {
            Task { await self.cancelled.open() }
        }
        if failures.contains(url) { throw FeatureFailure.expected }
        return ImageNetworkResponse(data: data, urlResponse: nil)
    }
}

private struct FeatureNetworkIdentity: Hashable, Sendable {
    let url: URL
    let compared: TestGate?

    static func == (lhs: Self, rhs: Self) -> Bool {
        if let compared = lhs.compared { Task { await compared.open() } }
        return lhs.url == rhs.url
    }

    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

func featureRequest(_ name: String, processors: [ImageProcessor] = []) -> ImageRequest {
    ImageRequest(url: URL(string: "https://example.test/\(name).png")!, processors: processors)
}
