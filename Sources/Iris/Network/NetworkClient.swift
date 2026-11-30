//
//  NetworkClient.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// Prepares cold executable requests for the image pipeline.
///
/// Implementations own request construction, execution, validation, and
/// cancellation bridging. `request(for:)` must not start response work.
public protocol NetworkClient: Sendable {
    func request(for url: URL) async throws -> NetworkRequest
}
