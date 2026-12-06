//
//  ImageFormatProbe.swift
//  Iris
//
//  Created by weixi on 2026/8/4.
//  Copyright © 2026 Iris. All rights reserved.
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageFormatProbe {
    enum AnimationKind: Equatable {
        case none
        case supported(ImageIOAnimationFormat)
        case unsupported
    }

    static func recognizesRuntimeSupportedFormat(in data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(32))
        guard let family = family(for: bytes) else { return false }

        let supportedTypes = Set(
            (CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [],
        )
        return !family.typeIdentifiers.isDisjoint(with: supportedTypes)
    }

    static func animationKind(
        typeIdentifier: String,
        frameCount: Int,
    ) -> AnimationKind {
        guard frameCount > 1 else {
            return .none
        }
        if typeIdentifier == UTType.gif.identifier
            || UTType(typeIdentifier)?.conforms(to: .gif) == true {
            return .supported(.gif)
        }
        if typeIdentifier == UTType.webP.identifier {
            return .supported(.webP)
        }

        // A count greater than one can also mean pages (PDF/TIFF), which are
        // not animations. Only formats whose extra images carry animation
        // semantics are rejected until their animation decoding is implemented.
        let animatedTypeIdentifiers: Set<String> = [
            "public.png", // APNG at runtime still reports the PNG UTI.
            "public.heics",
            "public.avis",
        ]
        return animatedTypeIdentifiers.contains(typeIdentifier) ? .unsupported : .none
    }

    private static func family(for bytes: [UInt8]) -> Family? {
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return .png
        }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            return .jpeg
        }
        if bytes.starts(with: Array("GIF87a".utf8))
            || bytes.starts(with: Array("GIF89a".utf8)) {
            return .gif
        }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00])
            || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) {
            return .tiff
        }
        if bytes.starts(with: Array("BM".utf8)) {
            return .bmp
        }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0x00]) {
            return .ico
        }
        if bytes.starts(with: Array("%PDF-".utf8)) {
            return .pdf
        }
        if isWebP(bytes) {
            return .webP
        }
        if isKnownISOBaseMediaImage(bytes) {
            return .isoBaseMediaImage
        }
        return nil
    }

    private static func isWebP(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 12 else { return false }
        return Array(bytes[0 ..< 4]) == Array("RIFF".utf8)
            && Array(bytes[8 ..< 12]) == Array("WEBP".utf8)
    }

    private static func isKnownISOBaseMediaImage(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 12,
              Array(bytes[4 ..< 8]) == Array("ftyp".utf8)
        else {
            return false
        }
        let brand = String(decoding: bytes[8 ..< 12], as: UTF8.self)
        return ["heic", "heix", "hevc", "hevx", "mif1", "msf1", "avif", "avis"]
            .contains(brand)
    }
}

private extension ImageFormatProbe {
    enum Family {
        case png
        case jpeg
        case gif
        case tiff
        case bmp
        case ico
        case pdf
        case webP
        case isoBaseMediaImage

        var typeIdentifiers: Set<String> {
            switch self {
            case .png:
                ["public.png"]
            case .jpeg:
                ["public.jpeg"]
            case .gif:
                ["com.compuserve.gif"]
            case .tiff:
                ["public.tiff"]
            case .bmp:
                ["com.microsoft.bmp"]
            case .ico:
                ["com.microsoft.ico"]
            case .pdf:
                ["com.adobe.pdf"]
            case .webP:
                ["org.webmproject.webp"]
            case .isoBaseMediaImage:
                ["public.heic", "public.heics", "public.heif", "public.avif", "public.avis"]
            }
        }
    }
}
