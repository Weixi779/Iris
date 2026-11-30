//
//  RequestTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/3.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import Testing

@testable import Iris

@Suite("Network request")
struct RequestTests {
    @Test("Request erases a cold response operation")
    func requestErasesResponseOperation() async throws {
        let response = ImageNetworkResponse(data: Data([1, 2, 3]), urlResponse: nil)
        let request = ImageNetworkRequest(identity: .unique()) {
            response
        }

        let output = try await request.response()

        #expect(output.data == response.data)
    }
}
