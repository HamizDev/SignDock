import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum IPAIcon {
    struct Variant {
        let suffix: String
        let pixels: Int
    }

    static let variants: [Variant] = [
        .init(suffix: "-60@2x.png", pixels: 120), .init(suffix: "-60@3x.png", pixels: 180),
        .init(suffix: "-76@2x~ipad.png", pixels: 152), .init(suffix: "-83.5@2x~ipad.png", pixels: 167)
    ]

    static func prepare(_ bytes: Data) throws -> Data {
        guard bytes.count <= 25_000_000 else { throw DockError.invalid("图标原图不能超过 25 MB。") }
        return try render(bytes, pixels: 180)
    }

    static func render(_ bytes: Data, pixels: Int) throws -> Data {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1_024
              ] as CFDictionary),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw DockError.invalid("无法读取图标图片。")
        }
        let size = CGFloat(pixels)
        let scale = max(size / CGFloat(image.width), size / CGFloat(image.height))
        let width = CGFloat(image.width) * scale
        let height = CGFloat(image.height) * scale
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (size - width) / 2, y: (size - height) / 2, width: width, height: height))
        guard let output = context.makeImage(),
              let encoded = CFDataCreateMutable(nil, 0),
              let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil) else {
            throw DockError.invalid("无法生成 PNG 图标。")
        }
        CGImageDestinationAddImage(destination, output, nil)
        guard CGImageDestinationFinalize(destination) else { throw DockError.invalid("无法保存 PNG 图标。") }
        return encoded as Data
    }

    static func updatePlist(_ plist: inout [String: Any], icon: String) {
        for (key, files) in [
            ("CFBundleIcons", [icon + "-60"]),
            ("CFBundleIcons~ipad", [icon + "-60", icon + "-76", icon + "-83.5"])
        ] {
            var icons = plist[key] as? [String: Any] ?? [:]
            icons["CFBundlePrimaryIcon"] = ["CFBundleIconFiles": files]
            plist[key] = icons
        }
        plist.removeValue(forKey: "CFBundleIconFile")
        plist["CFBundleIconFiles"] = [icon + "-60"]
    }
}
