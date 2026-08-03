//
//  ImageNetworkProvider.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//

import Foundation

/// Prepares cold executable requests for the image pipeline.
///
/// Implementations own request construction, execution, validation, and
/// cancellation bridging. `request(for:)` must not start response work.
public protocol ImageNetworkProvider: Sendable {
    func request(for url: URL) async throws -> ImageNetworkRequest
}
