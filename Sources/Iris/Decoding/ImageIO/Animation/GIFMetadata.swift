//
//  GIFMetadata.swift
//  Iris
//
//  Created by weixi on 2026/8/6.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation

enum GIFMetadata {
    static func canvasSize(in data: Data) throws -> PixelSize {
        guard data.count >= 10 else {
            throw ImageDecodingError.corruptedData
        }
        let width = UInt64(data[data.startIndex + 6])
            | (UInt64(data[data.startIndex + 7]) << 8)
        let height = UInt64(data[data.startIndex + 8])
            | (UInt64(data[data.startIndex + 9]) << 8)
        guard width > 0, height > 0 else {
            throw ImageDecodingError.invalidImageMetadata
        }
        return PixelSize(validWidth: width, height: height)
    }

    static func repetition(in data: Data) -> ImageAnimationRepetition {
        let loopCount = data.withUnsafeBytes { Self.loopCount(in: $0) }
        guard let loopCount else {
            return .finite(additionalRepeatCount: 0)
        }
        return loopCount == 0
            ? .infinite
            : .finite(additionalRepeatCount: UInt(loopCount))
    }

    private static func loopCount(in bytes: UnsafeRawBufferPointer) -> UInt16? {
        guard bytes.count >= 13, bytes.prefix(3).elementsEqual("GIF".utf8) else {
            return nil
        }

        // The global color table follows the logical screen descriptor.
        var offset = 13 + colorTableByteCount(flags: bytes[10])
        while offset < bytes.count {
            switch bytes[offset] {
            case 0x21: // Extension.
                guard bytes.count - offset >= 2 else { return nil }
                let label = bytes[offset + 1]
                offset += 2
                if label == 0xFF, let count = applicationLoopCount(in: bytes, at: offset) {
                    return count
                }
            case 0x2C: // Image.
                guard bytes.count - offset >= 10 else { return nil }
                // Skip the descriptor, local color table and LZW code size.
                let headerBytes = 10 + colorTableByteCount(flags: bytes[offset + 9]) + 1
                guard headerBytes <= bytes.count - offset else { return nil }
                offset += headerBytes
            default:
                return nil
            }

            guard let next = offsetAfterSubBlocks(in: bytes, from: offset) else { return nil }
            offset = next
        }
        return nil
    }

    private static func applicationLoopCount(
        in bytes: UnsafeRawBufferPointer,
        at offset: Int,
    ) -> UInt16? {
        // Identifier block, three-byte loop sub-block, then its terminator.
        guard bytes.count - offset >= 17,
              bytes[offset] == 11,
              bytes[offset + 12] == 3,
              bytes[offset + 13] == 1,
              bytes[offset + 16] == 0
        else {
            return nil
        }
        let identifier = bytes[(offset + 1) ..< (offset + 12)]
        guard identifier.elementsEqual("NETSCAPE2.0".utf8)
            || identifier.elementsEqual("ANIMEXTS1.0".utf8)
        else {
            return nil
        }
        return UInt16(bytes[offset + 14]) | (UInt16(bytes[offset + 15]) << 8)
    }

    private static func offsetAfterSubBlocks(
        in bytes: UnsafeRawBufferPointer,
        from start: Int,
    ) -> Int? {
        var offset = start
        while offset < bytes.count {
            let length = Int(bytes[offset])
            offset += 1
            guard length != 0 else { return offset }
            guard length <= bytes.count - offset else { return nil }
            offset += length
        }
        return nil
    }

    private static func colorTableByteCount(flags: UInt8) -> Int {
        guard flags & 0x80 != 0 else { return 0 }
        return 3 * (1 << (Int(flags & 0x07) + 1))
    }
}
