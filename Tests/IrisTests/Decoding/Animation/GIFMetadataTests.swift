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
        let data = gifLoopExtension(
            identifier: identifier,
            loopCount: 2,
        )

        #expect(
            GIFMetadata.repetition(in: data)
                == .finite(additionalRepeatCount: 2),
        )
    }

    @Test("A truncated loop application falls back to one play")
    func truncatedLoopApplication() {
        let data = gifLoopExtension(
            identifier: "NETSCAPE2.0",
            loopCount: 2,
            includesTerminator: false,
        )

        #expect(
            GIFMetadata.repetition(in: data)
                == .finite(additionalRepeatCount: 0),
        )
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
            _ = try ImageIOAnimationFormat.frameDurations(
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
            try ImageIOAnimationFormat.frameDurations(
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

private func gifLoopExtension(
    identifier: String,
    loopCount: UInt16,
    includesTerminator: Bool = true,
) -> Data {
    var bytes = Array("GIF89a".utf8)
    bytes += [
        0x01, 0x00, // Logical screen width.
        0x01, 0x00, // Logical screen height.
        0x00,       // No global color table.
        0x00,       // Background color index.
        0x00,       // Pixel aspect ratio.
        0x21, 0xFF, 0x0B,
    ]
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
    bytes.append(0x3B)
    return Data(bytes)
}
