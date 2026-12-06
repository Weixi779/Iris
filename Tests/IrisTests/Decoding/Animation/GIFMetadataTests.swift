//
//  GIFMetadataTests.swift
//  IrisTests
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
@testable import Iris
import Testing

@Suite("GIF metadata")
struct GIFMetadataTests {
    @Test(
        "Recognizes standard loop application identifiers",
        arguments: ["NETSCAPE2.0", "ANIMEXTS1.0"],
    )
    func loopIdentifier(_ identifier: String) {
        let loop = gifLoopBlock(
            identifier: identifier,
            loopCount: 2,
        )
        let data = gifData(loop)

        #expect(
            GIFMetadata.repetition(in: data)
                == .finite(additionalRepeatCount: 2),
        )
    }

    @Test("A truncated loop application falls back to one play")
    func truncatedLoopApplication() {
        let loop = gifLoopBlock(
            identifier: "NETSCAPE2.0",
            loopCount: 2,
            includesTerminator: false,
        )
        let data = gifData(loop)

        #expect(
            GIFMetadata.repetition(in: data)
                == .finite(additionalRepeatCount: 0),
        )
    }

    @Test("The loop scan skips comment bytes, color tables, and image data")
    func loopExtensionAfterImage() {
        let embeddedLoop = gifLoopBlock(identifier: "NETSCAPE2.0", loopCount: 9)
        let comment = [0x21, 0xFE, UInt8(embeddedLoop.count)] + embeddedLoop + [0x00]
        let image: [UInt8] = [
            0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x80,
            0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, // Local color table.
            0x02, 0x02, 0x44, 0x01, 0x00, // LZW code size and image data.
        ]
        let actualLoop = gifLoopBlock(identifier: "ANIMEXTS1.0", loopCount: .max)
        let data = gifData(comment + image + actualLoop, hasGlobalColorTable: true)

        #expect(GIFMetadata.repetition(in: data) == .finite(additionalRepeatCount: UInt(UInt16.max)))
    }
}

@Suite("ImageIO animation metadata")
struct ImageIOAnimationMetadataTests {
    @Test("Frame limit rejects before per-frame metadata is read")
    func frameLimitPrecedesMetadataScan() {
        var scannedIndices: [Int] = []

        #expect(
            throws: ImageDecodingError.animationFrameLimitExceeded(
                maximumFrameCount: 2,
                requestedFrameCount: 3,
            ),
        ) {
            _ = try readAnimationFrameDurations(
                frameCount: 3,
                maximumFrameCount: 2,
            ) { index in
                scannedIndices.append(index)
                return .milliseconds(100)
            }
        }
        #expect(scannedIndices.isEmpty)
    }

    @Test("Frame metadata scan checks task cancellation between frames")
    func frameMetadataCancellation() async {
        let task = Task<[Duration], Error> {
            try readAnimationFrameDurations(
                frameCount: 3,
                maximumFrameCount: 3,
            ) { index in
                if index == 0 {
                    withUnsafeCurrentTask { task in
                        task?.cancel()
                    }
                }
                return .milliseconds(100)
            }
        }

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}

private func gifLoopBlock(
    identifier: String,
    loopCount: UInt16,
    includesTerminator: Bool = true,
) -> [UInt8] {
    var bytes: [UInt8] = [0x21, 0xFF, 0x0B]
    bytes += identifier.utf8
    bytes += [
        0x03,
        0x01,
        UInt8(truncatingIfNeeded: loopCount),
        UInt8(truncatingIfNeeded: loopCount >> 8),
    ]
    if includesTerminator {
        bytes.append(0x00)
    }
    return bytes
}

private func gifData(_ blocks: [UInt8], hasGlobalColorTable: Bool = false) -> Data {
    var bytes = Array("GIF89a".utf8)
    bytes += [
        0x01, 0x00, // Logical screen width.
        0x01, 0x00, // Logical screen height.
        hasGlobalColorTable ? 0x80 : 0x00,
        0x00, 0x00, // Background color index and pixel aspect ratio.
    ]
    if hasGlobalColorTable {
        bytes += [0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF]
    }
    bytes += blocks
    bytes.append(0x3B)
    return Data(bytes)
}
