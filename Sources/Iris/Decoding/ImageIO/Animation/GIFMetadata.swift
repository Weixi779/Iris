//
//  GIFMetadata.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO

enum GIFMetadata {
    private static let fallbackFrameDuration: Duration = .milliseconds(100)
    private static let minimumFrameDuration: TimeInterval = 0.011

    static func frameDuration(
        at index: Int,
        in source: CGImageSource,
    ) -> Duration {
        guard let seconds = source.gifDelayTime(at: index),
              seconds.isFinite,
              seconds > minimumFrameDuration
        else {
            return fallbackFrameDuration
        }

        return .milliseconds(
            max(1, Int64((seconds * 1_000).rounded())),
        )
    }

    static func frameDurations(
        in source: CGImageSource,
        frameCount: Int,
        maximumFrameCount: Int,
    ) throws -> [Duration] {
        try frameDurations(
            frameCount: frameCount,
            maximumFrameCount: maximumFrameCount,
        ) { index in
            frameDuration(at: index, in: source)
        }
    }

    static func frameDurations(
        frameCount: Int,
        maximumFrameCount: Int,
        durationAtIndex: (Int) -> Duration,
    ) throws -> [Duration] {
        guard frameCount <= maximumFrameCount else {
            throw ImageDecodingError.animationFrameLimitExceeded(
                maximumFrameCount: maximumFrameCount,
                requestedFrameCount: frameCount,
            )
        }

        var durations: [Duration] = []
        durations.reserveCapacity(frameCount)
        for index in 0 ..< frameCount {
            try Task.checkCancellation()
            durations.append(durationAtIndex(index))
        }
        try Task.checkCancellation()
        return durations
    }

    static func repetition(in data: Data) -> ImageAnimationRepetition {
        guard let loopCount = loopCount(in: data) else {
            return .finite(additionalRepeatCount: 0)
        }
        return loopCount == 0
            ? .infinite
            : .finite(additionalRepeatCount: UInt(loopCount))
    }

    private static func loopCount(in data: Data) -> UInt16? {
        data.withUnsafeBytes { bytes in
            var parser = GIFLoopExtensionParser(bytes: bytes)
            return parser.parse()
        }
    }
}

private struct GIFLoopExtensionParser {
    private static let signature = Array("GIF".utf8)
    private static let netscapeIdentifier = Array("NETSCAPE2.0".utf8)
    private static let animationIdentifier = Array("ANIMEXTS1.0".utf8)

    private var cursor: GIFByteCursor

    init(bytes: UnsafeRawBufferPointer) {
        cursor = GIFByteCursor(bytes: bytes)
    }

    mutating func parse() -> UInt16? {
        guard cursor.consume(Self.signature),
              cursor.skip(7),
              let globalColorTableFields = cursor.readByte(),
              cursor.skip(2),
              skipColorTable(describedBy: globalColorTableFields)
        else {
            return nil
        }

        while let blockIntroducer = cursor.readByte() {
            switch blockIntroducer {
            case 0x21:
                guard let label = cursor.readByte() else {
                    return nil
                }
                if label == 0xFF,
                   let loopCount = applicationLoopCount(startingAt: cursor)
                {
                    return loopCount
                }
                guard cursor.skipSubBlocks() else {
                    return nil
                }

            case 0x2C:
                guard cursor.skip(8),
                      let localColorTableFields = cursor.readByte(),
                      skipColorTable(describedBy: localColorTableFields),
                      cursor.skip(1),
                      cursor.skipSubBlocks()
                else {
                    return nil
                }

            case 0x3B:
                return nil

            default:
                return nil
            }
        }

        return nil
    }

    private func applicationLoopCount(
        startingAt start: GIFByteCursor,
    ) -> UInt16? {
        var application = start
        guard application.readByte() == 11,
              application.consume(Self.netscapeIdentifier)
              || application.consume(Self.animationIdentifier),
              application.readByte() == 3,
              application.readByte() == 1,
              let loopCount = application.readLittleEndianUInt16(),
              application.readByte() == 0
        else {
            return nil
        }
        return loopCount
    }

    private mutating func skipColorTable(describedBy fields: UInt8) -> Bool {
        guard fields & 0x80 != 0 else {
            return true
        }
        let entryCount = 1 << (Int(fields & 0x07) + 1)
        return cursor.skip(3 * entryCount)
    }
}

private struct GIFByteCursor {
    private let bytes: UnsafeRawBufferPointer
    private var offset = 0

    init(bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
    }

    mutating func readByte() -> UInt8? {
        guard offset < bytes.count else {
            return nil
        }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func readLittleEndianUInt16() -> UInt16? {
        guard let low = readByte(),
              let high = readByte()
        else {
            return nil
        }
        return UInt16(low) | UInt16(high) << 8
    }

    mutating func consume(_ expected: [UInt8]) -> Bool {
        guard expected.count <= remainingCount else {
            return false
        }
        for (index, byte) in expected.enumerated()
            where bytes[offset + index] != byte {
            return false
        }
        offset += expected.count
        return true
    }

    mutating func skip(_ byteCount: Int) -> Bool {
        guard byteCount >= 0,
              byteCount <= remainingCount
        else {
            return false
        }
        offset += byteCount
        return true
    }

    mutating func skipSubBlocks() -> Bool {
        while let byteCount = readByte() {
            guard byteCount != 0 else {
                return true
            }
            guard skip(Int(byteCount)) else {
                return false
            }
        }
        return false
    }

    private var remainingCount: Int {
        bytes.count - offset
    }
}

private extension CGImageSource {
    func gifDelayTime(at index: Int) -> TimeInterval? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(
            self,
            index,
            nil,
        ) as? [CFString: Any],
            let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any],
            let delay = (
                gif[kCGImagePropertyGIFUnclampedDelayTime]
                    ?? gif[kCGImagePropertyGIFDelayTime],
            ) as? NSNumber
        else {
            return nil
        }
        return delay.doubleValue
    }
}
