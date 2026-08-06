//
//  ImageDecodingSizeTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/2.
//

import CoreGraphics
@testable import Iris
import Testing

@Suite("Image decoding size")
struct ImageDecodingSizeTests {
    @Test("Rejects a non-positive or non-finite size")
    func invalidSize() {
        for size in [
            CGSize(width: 0, height: 1),
            CGSize(width: -1, height: 1),
            CGSize(width: CGFloat.infinity, height: 1),
            CGSize(width: CGFloat.nan, height: 1),
        ] {
            do {
                _ = try ImageDecodingSize(size: size, scale: 1)
                Issue.record("Expected an invalid size error")
            } catch let error as ImageDecodingSizeError {
                #expect(error == .invalidSize)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test("Rejects a non-positive or non-finite scale")
    func invalidScale() {
        for scale in [CGFloat.zero, -1, CGFloat.infinity, CGFloat.nan] {
            do {
                _ = try ImageDecodingSize(
                    size: CGSize(width: 1, height: 1),
                    scale: scale
                )
                Issue.record("Expected an invalid scale error")
            } catch let error as ImageDecodingSizeError {
                #expect(error == .invalidScale)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test("Rejects pixel dimensions at the UInt64 conversion boundary")
    func pixelOverflow() {
        do {
            _ = try ImageDecodingSize(
                size: CGSize(width: CGFloat(UInt64.max), height: 1),
                scale: 1
            )
            Issue.record("Expected a pixel overflow error")
        } catch let error as ImageDecodingSizeError {
            #expect(error == .pixelDimensionsOverflow)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Rounds a positive fractional pixel boundary upward")
    func fractionalPixels() throws {
        let size = try ImageDecodingSize(
            size: CGSize(width: 1.1, height: 2.1),
            scale: 2
        )

        #expect(size.maximumPixelWidth == 3)
        #expect(size.maximumPixelHeight == 5)
    }
}
