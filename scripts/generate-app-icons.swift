#!/usr/bin/env swift
// Derive both platform icon sets from the user's selected AX-01 brand artwork.
// No new artwork, dependencies, or edits to the original design sheet.
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("品牌/第一轮原稿.png")
guard let provider = CGDataProvider(url: source as CFURL),
      let sheet = CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
      sheet.width == 1254, sheet.height == 1254,
      let tile = sheet.cropping(to: CGRect(x: 83, y: 62, width: 508, height: 495)) else {
  fatalError("Unexpected AX-01 source sheet; do not silently crop another design.")
}
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let base = CGColor(srgbRed: 4/255.0, green: 15/255.0, blue: 47/255.0, alpha: 1)
struct Catalog: Decodable {
  struct Entry: Decodable { let filename: String; let size: String; let scale: String }
  let images: [Entry]
}
func render(_ px: Int, mac: Bool, output: URL) throws {
  guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8,
    bytesPerRow: 0, space: colorSpace,
    bitmapInfo: (mac ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue) else {
    fatalError("Unable to allocate image")
  }
  let box = CGRect(x: 0, y: 0, width: px, height: px)
  if mac { ctx.clear(box) } else { ctx.setFillColor(base); ctx.fill(box) }
  let pad = mac ? CGFloat(px) * 0.075 : 0
  let rect = box.insetBy(dx: pad, dy: pad)
  // Mask the extracted original rounded tile. Mac has transparent breathing
  // room; iOS needs opaque full-bleed artwork and applies its own system mask.
  let radius = rect.width * 0.212
  ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
  ctx.clip()
  ctx.setFillColor(base); ctx.fill(rect)
  ctx.interpolationQuality = .high
  ctx.draw(tile, in: rect)
  guard let image = ctx.makeImage(), let out = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("Unable to write " + output.lastPathComponent)
  }
  CGImageDestinationAddImage(out, image, nil)
  guard CGImageDestinationFinalize(out) else { fatalError("PNG write failed") }
}
for platform in ["macos", "ios"] {
  let dir = root.appendingPathComponent("apps/axis_client/" + platform + "/Runner/Assets.xcassets/AppIcon.appiconset")
  let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: dir.appendingPathComponent("Contents.json")))
  var generated = Set<String>()
  for item in catalog.images {
    guard generated.insert(item.filename).inserted else { continue }
    let size = Double(item.size.split(separator: "x")[0])!
    let scale = Double(item.scale.dropLast())!
    let px = Int((size * scale).rounded())
    try render(px, mac: platform == "macos", output: dir.appendingPathComponent(item.filename))
  }
  print(platform + ": " + String(generated.count) + " native icon assets")
}
