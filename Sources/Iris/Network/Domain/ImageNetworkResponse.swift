//
//  ImageNetworkResponse.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//

import Foundation

/// The complete byte response produced by a network provider.
public struct ImageNetworkResponse: Sendable {
    public let data: Data
    public let urlResponse: URLResponse?

    public init(data: Data, urlResponse: URLResponse?) {
        self.data = data
        self.urlResponse = urlResponse
    }
}
