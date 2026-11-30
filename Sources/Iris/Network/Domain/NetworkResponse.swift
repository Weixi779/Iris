//
//  NetworkResponse.swift
//  Iris
//
//  Created by weixi on 2026/8/3.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

/// The complete byte response produced by a network client.
public struct NetworkResponse: Sendable {
    public let data: Data
    public let urlResponse: URLResponse?

    public init(data: Data, urlResponse: URLResponse?) {
        self.data = data
        self.urlResponse = urlResponse
    }
}
