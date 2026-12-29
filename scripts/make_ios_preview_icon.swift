// Makes the app icon of Suniye Preview, the Debug build of the iPhone app: the mark of the App
// Store icon on an orange background, and an orange mark for dark mode. Run it from the repo root
// after a change to the App Store icon:
//
//   swift scripts/make_ios_preview_icon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let catalog = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("iOS/App/Assets.xcassets", isDirectory: true)
let source = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
let target = catalog.appendingPathComponent("AppIconPreview.appiconset", isDirectory: true)

let orange: [UInt8] = [255, 149, 0]
let ink: [UInt8] = [47, 51, 60]

struct Mark {
    let width: Int
    let height: Int
    /// The part of each pixel, from 0 to 255, that the mark covers.
    let coverage: [UInt8]
}

enum IconError: Error {
    case unreadable(URL)
    case unwritable(URL)
}

/// The dark icon is the mark alone on a clear background, so its alpha is the shape of the mark.
func readMark(from url: URL) throws -> Mark {
    guard let file = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(file, 0, nil),
          let space = CGColorSpace(name: CGColorSpace.sRGB)
    else { throw IconError.unreadable(url) }
    let width = image.width
    let height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(
            data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { throw IconError.unreadable(url) }
    let coverage = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    return Mark(width: width, height: height, coverage: coverage)
}

func blend(_ under: UInt8, _ over: UInt8, _ coverage: UInt8) -> UInt8 {
    let a = Double(coverage) / 255
    return UInt8((Double(under) * (1 - a) + Double(over) * a).rounded())
}

func writePNG(_ bytes: [UInt8], mark: Mark, hasAlpha: Bool, to url: URL) throws {
    let channels = hasAlpha ? 4 : 3
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(
              width: mark.width, height: mark.height, bitsPerComponent: 8, bitsPerPixel: 8 * channels,
              bytesPerRow: mark.width * channels, space: space,
              bitmapInfo: CGBitmapInfo(rawValue: (hasAlpha ? CGImageAlphaInfo.last : CGImageAlphaInfo.none).rawValue),
              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
          ),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw IconError.unwritable(url) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw IconError.unwritable(url) }
}

let mark = try readMark(from: source.appendingPathComponent("AppIcon-Dark.png"))
let light = mark.coverage.flatMap { coverage in (0..<3).map { blend(orange[$0], ink[$0], coverage) } }
let dark = mark.coverage.flatMap { coverage in orange + [coverage] }

try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
try writePNG(light, mark: mark, hasAlpha: false, to: target.appendingPathComponent("AppIcon.png"))
try writePNG(dark, mark: mark, hasAlpha: true, to: target.appendingPathComponent("AppIcon-Dark.png"))
let contents = target.appendingPathComponent("Contents.json")
try? FileManager.default.removeItem(at: contents)
try FileManager.default.copyItem(at: source.appendingPathComponent("Contents.json"), to: contents)
