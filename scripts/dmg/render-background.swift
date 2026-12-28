#!/usr/bin/env swift
// Renders the Retina DMG background artwork for Otus (Deep Study Ink theme).
// Usage: swift scripts/dmg/render-background.swift [output-dir]
// Outputs background.png (660x440), background@2x.png (1320x880), and
// combined HiDPI background.tiff (requires tiffutil on macOS).

import AppKit
import CoreGraphics
import Foundation

let logicalWidth: CGFloat = 660
let logicalHeight: CGFloat = 440

// Shared layout coordinates (top-left origin, matching Finder AppleScript).
let leftIconCenter = CGPoint(x: 186, y: 212)
let rightIconCenter = CGPoint(x: 474, y: 212)
let pedestalSize: CGFloat = 118
let pedestalRadius: CGFloat = 26
// Finder draws 13pt icon labels ~13pt below the 112pt icon box (y≈281..293 at centerY=212).
// Center the 23pt nameplate pills on the label band while keeping 4pt clear below the pedestals (y=271).
let labelPillTop: CGFloat = leftIconCenter.y + 63
let labelPillHeight: CGFloat = 23

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
  let r = CGFloat((hex >> 16) & 0xFF) / 255.0
  let g = CGFloat((hex >> 8) & 0xFF) / 255.0
  let b = CGFloat(hex & 0xFF) / 255.0
  return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func topDownRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
  CGRect(x: x, y: logicalHeight - y - h, width: w, height: h)
}

func topDownPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
  CGPoint(x: x, y: logicalHeight - y)
}

func drawRadialGlow(
  in ctx: CGContext,
  center: CGPoint,
  radius: CGFloat,
  colors: [(NSColor, CGFloat)]
) {
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let cgColors = colors.map { $0.0.cgColor } as CFArray
  var locations = colors.map { $0.1 }
  guard let gradient = CGGradient(colorsSpace: space, colors: cgColors, locations: &locations) else {
    return
  }
  ctx.saveGState()
  ctx.drawRadialGradient(
    gradient,
    startCenter: center,
    startRadius: 0,
    endCenter: center,
    endRadius: radius,
    options: [.drawsAfterEndLocation]
  )
  ctx.restoreGState()
}

func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
  let base = NSFont.systemFont(ofSize: size, weight: weight)
  if let desc = base.fontDescriptor.withDesign(.rounded),
     let rounded = NSFont(descriptor: desc, size: size) {
    return rounded
  }
  return base
}

func serifFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
  let base = NSFont.systemFont(ofSize: size, weight: weight)
  if let desc = base.fontDescriptor.withDesign(.serif),
     let serif = NSFont(descriptor: desc, size: size) {
    return serif
  }
  return NSFont(name: "Georgia", size: size) ?? base
}

func monoFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
  NSFont.monospacedSystemFont(ofSize: size, weight: weight)
}

// Deterministic xorshift RNG for zero-banding matte grain.
struct LCG {
  var state: UInt64
  mutating func nextByte() -> UInt8 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return UInt8(truncatingIfNeeded: state >> 32)
  }
}

func makeGrainImage(width: Int, height: Int) -> CGImage? {
  var rng = LCG(state: 0x07A5_07A5_C0DE_BEEF)
  var bytes = [UInt8](repeating: 0, count: width * height * 4)
  for i in stride(from: 0, to: bytes.count, by: 4) {
    let v = rng.nextByte()
    bytes[i] = v
    bytes[i + 1] = v
    bytes[i + 2] = v
    bytes[i + 3] = 255
  }
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  guard let data = CFDataCreate(nil, bytes, bytes.count),
        let provider = CGDataProvider(data: data) else {
    return nil
  }
  return CGImage(
    width: width,
    height: height,
    bitsPerComponent: 8,
    bitsPerPixel: 32,
    bytesPerRow: width * 4,
    space: space,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
    provider: provider,
    decode: nil,
    shouldInterpolate: false,
    intent: .defaultIntent
  )
}

func render(scale: CGFloat) -> NSBitmapImageRep {
  let pixelWidth = Int(logicalWidth * scale)
  let pixelHeight = Int(logicalHeight * scale)

  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pixelWidth,
    pixelsHigh: pixelHeight,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
  )!
  rep.size = NSSize(width: logicalWidth, height: logicalHeight)

  NSGraphicsContext.saveGraphicsState()
  let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
  nsCtx.imageInterpolation = .high
  NSGraphicsContext.current = nsCtx
  let ctx = nsCtx.cgContext
  // Note: rep.size = logicalWidth x logicalHeight already configures the HiDPI CTM.

  let space = CGColorSpace(name: CGColorSpace.sRGB)!

  // 1. Base twilight study-ink vertical gradient (echoes owl icon slate + Otus dark canvas).
  let bgColors = [
    color(0x1B1A22).cgColor,
    color(0x131416).cgColor,
    color(0x101110).cgColor,
  ] as CFArray
  var bgLocations: [CGFloat] = [0.0, 0.55, 1.0]
  if let bgGrad = CGGradient(colorsSpace: space, colors: bgColors, locations: &bgLocations) {
    ctx.drawLinearGradient(
      bgGrad,
      start: CGPoint(x: logicalWidth / 2, y: logicalHeight),
      end: CGPoint(x: logicalWidth / 2, y: 0),
      options: []
    )
  }

  // 2. Ambient brand glows (Botanical Moss top-left, Terracotta Book bottom-right, soft slate behind owl).
  drawRadialGlow(
    in: ctx,
    center: topDownPoint(130, 50),
    radius: 360,
    colors: [
      (color(0x2F7452, alpha: 0.28), 0.0),
      (color(0x1B422E, alpha: 0.11), 0.45),
      (color(0x121311, alpha: 0.0), 1.0),
    ]
  )
  drawRadialGlow(
    in: ctx,
    center: topDownPoint(540, 325),
    radius: 330,
    colors: [
      (color(0xB75D42, alpha: 0.22), 0.0),
      (color(0xA84426, alpha: 0.08), 0.50),
      (color(0x121311, alpha: 0.0), 1.0),
    ]
  )
  drawRadialGlow(
    in: ctx,
    center: topDownPoint(leftIconCenter.x, leftIconCenter.y - 6),
    radius: 145,
    colors: [
      (color(0x565068, alpha: 0.22), 0.0),
      (color(0x2D2B37, alpha: 0.08), 0.55),
      (color(0x121311, alpha: 0.0), 1.0),
    ]
  )
  drawRadialGlow(
    in: ctx,
    center: topDownPoint(rightIconCenter.x, rightIconCenter.y),
    radius: 120,
    colors: [
      (color(0x5AB889, alpha: 0.07), 0.0),
      (color(0x121311, alpha: 0.0), 1.0),
    ]
  )

  // 3. Whisper-subtle archival dot grid fading softly toward the outer edges.
  ctx.saveGState()
  let spacing: CGFloat = 22
  for gx in stride(from: CGFloat(33), through: logicalWidth - 33, by: spacing) {
    for gy in stride(from: CGFloat(32), through: logicalHeight - 32, by: spacing) {
      let dx = (gx - logicalWidth / 2) / (logicalWidth * 0.52)
      let dy = (gy - logicalHeight / 2) / (logicalHeight * 0.52)
      let dist = min(1.0, sqrt(dx * dx + dy * dy))
      let alpha = max(0.0, (1.0 - dist * dist)) * 0.052
      if alpha > 0.004 {
        let p = topDownPoint(gx, gy)
        ctx.setFillColor(color(0xEFECE4, alpha: alpha).cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - 0.65, y: p.y - 0.65, width: 1.3, height: 1.3))
      }
    }
  }
  ctx.restoreGState()

  // 4. Matte ceramic/paper micro-grain to eliminate gradient banding.
  if let grain = makeGrainImage(width: 240, height: 240) {
    ctx.saveGState()
    ctx.setBlendMode(.softLight)
    ctx.setAlpha(0.055)
    for x in stride(from: 0, to: logicalWidth, by: 120) {
      for y in stride(from: 0, to: logicalHeight, by: 120) {
        ctx.draw(grain, in: CGRect(x: x, y: y, width: 120, height: 120))
      }
    }
    ctx.restoreGState()
  }

  // 5. Outer bookplate hairline border with tiny corner accents.
  let frameRect = topDownRect(16, 16, logicalWidth - 32, logicalHeight - 32)
  let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 14, yRadius: 14)
  color(0xF5F2EA, alpha: 0.075).setStroke()
  framePath.lineWidth = 0.75
  framePath.stroke()

  // Subtle corner ticks inside the hairline frame (archival press-mark touch).
  let tickInset: CGFloat = 28
  let tickLen: CGFloat = 7
  ctx.saveGState()
  ctx.setStrokeColor(color(0xE8E3D8, alpha: 0.16).cgColor)
  ctx.setLineWidth(0.75)
  ctx.setLineCap(.round)
  let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
    (tickInset, tickInset, 1, 1),
    (logicalWidth - tickInset, tickInset, -1, 1),
    (tickInset, logicalHeight - tickInset, 1, -1),
    (logicalWidth - tickInset, logicalHeight - tickInset, -1, -1),
  ]
  for (cx, cy, dx, dy) in corners {
    let p = topDownPoint(cx, cy)
    ctx.move(to: CGPoint(x: p.x + dx * tickLen, y: p.y))
    ctx.addLine(to: p)
    ctx.addLine(to: CGPoint(x: p.x, y: p.y - dy * tickLen))
  }
  ctx.strokePath()
  ctx.restoreGState()

  // 6. Header brand lockup: lowercase "otus •" + quiet serif subtitle.
  let wmFont = roundedFont(size: 31, weight: .black)
  let wordmarkAttrs: [NSAttributedString.Key: Any] = [
    .font: wmFont,
    .foregroundColor: color(0xF3F0E8, alpha: 0.96),
    .kern: -0.9,
  ]
  let wordmarkStr = NSAttributedString(string: "otus", attributes: wordmarkAttrs)
  let wmSize = wordmarkStr.size()
  let dotDiameter: CGFloat = 7.5
  let dotGap: CGFloat = 5.5
  let lockupWidth = wmSize.width + dotGap + dotDiameter
  let lockupLeft = (logicalWidth - lockupWidth) / 2.0
  let lockupBaselineTop: CGFloat = 46

  let wmOriginY = logicalHeight - lockupBaselineTop - wmSize.height
  wordmarkStr.draw(at: NSPoint(x: lockupLeft, y: wmOriginY))

  // Match ContentView.swift: aligned just above the typographic baseline (offset -2pt scaled).
  let baselineY = wmOriginY - wmFont.descender
  let dotCenter = CGPoint(
    x: lockupLeft + wmSize.width + dotGap + dotDiameter / 2.0,
    y: baselineY + dotDiameter / 2.0 + 2.5
  )
  drawRadialGlow(
    in: ctx,
    center: dotCenter,
    radius: 16,
    colors: [
      (color(0x5AB889, alpha: 0.42), 0.0),
      (color(0x5AB889, alpha: 0.0), 1.0),
    ]
  )
  ctx.setFillColor(color(0x5AB889, alpha: 1.0).cgColor)
  ctx.fillEllipse(in: CGRect(
    x: dotCenter.x - dotDiameter / 2.0,
    y: dotCenter.y - dotDiameter / 2.0,
    width: dotDiameter,
    height: dotDiameter
  ))

  let subtitleAttrs: [NSAttributedString.Key: Any] = [
    .font: serifFont(size: 13.5, weight: .regular),
    .foregroundColor: color(0xC2BEB4, alpha: 0.86),
    .kern: 0.1,
  ]
  let subtitleStr = NSAttributedString(string: "A quiet desk for your Capacities library", attributes: subtitleAttrs)
  let subSize = subtitleStr.size()
  subtitleStr.draw(at: NSPoint(x: (logicalWidth - subSize.width) / 2.0, y: logicalHeight - 86 - subSize.height))

  // 7. Icon pedestals — left matte plinth for Otus.app, right dashed target for Applications.
  let leftPedestal = topDownRect(
    leftIconCenter.x - pedestalSize / 2.0,
    leftIconCenter.y - pedestalSize / 2.0,
    pedestalSize,
    pedestalSize
  )
  ctx.saveGState()
  ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, alpha: 0.48).cgColor)
  let leftPath = NSBezierPath(roundedRect: leftPedestal, xRadius: pedestalRadius, yRadius: pedestalRadius)
  color(0x212128, alpha: 0.62).setFill()
  leftPath.fill()
  ctx.restoreGState()

  // Subtle vertical sheen inside left pedestal.
  ctx.saveGState()
  NSBezierPath(roundedRect: leftPedestal, xRadius: pedestalRadius, yRadius: pedestalRadius).addClip()
  let sheenColors = [
    color(0xFFFFFF, alpha: 0.065).cgColor,
    color(0xFFFFFF, alpha: 0.0).cgColor,
  ] as CFArray
  var sheenLoc: [CGFloat] = [0.0, 0.55]
  if let sheenGrad = CGGradient(colorsSpace: space, colors: sheenColors, locations: &sheenLoc) {
    ctx.drawLinearGradient(
      sheenGrad,
      start: CGPoint(x: leftPedestal.midX, y: leftPedestal.maxY),
      end: CGPoint(x: leftPedestal.midX, y: leftPedestal.minY),
      options: []
    )
  }
  ctx.restoreGState()

  let leftBorder = NSBezierPath(roundedRect: leftPedestal.insetBy(dx: 0.4, dy: 0.4), xRadius: pedestalRadius, yRadius: pedestalRadius)
  color(0xF5F2EA, alpha: 0.11).setStroke()
  leftBorder.lineWidth = 0.85
  leftBorder.stroke()

  // Right drop-zone pedestal (delicate dashed squircle).
  let rightPedestal = topDownRect(
    rightIconCenter.x - pedestalSize / 2.0,
    rightIconCenter.y - pedestalSize / 2.0,
    pedestalSize,
    pedestalSize
  )
  let rightPath = NSBezierPath(roundedRect: rightPedestal, xRadius: pedestalRadius, yRadius: pedestalRadius)
  color(0x191B1A, alpha: 0.42).setFill()
  rightPath.fill()

  ctx.saveGState()
  let rightDash = NSBezierPath(roundedRect: rightPedestal.insetBy(dx: 0.5, dy: 0.5), xRadius: pedestalRadius, yRadius: pedestalRadius)
  let dashPattern: [CGFloat] = [4.5, 4.5]
  rightDash.setLineDash(dashPattern, count: dashPattern.count, phase: 0)
  color(0xE8E3D8, alpha: 0.22).setStroke()
  rightDash.lineWidth = 1.0
  rightDash.stroke()
  ctx.restoreGState()

  // Mid-tone warm ceramic stone nameplate pills behind Finder's icon labels.
  // With custom background pictures Finder can render near-black labels even in Dark Mode
  // (observed rgb(2,0,0) when backgroundColor defaults to white) or white labels in Dark Mode.
  // #7F7B74 keeps both dark (~4.9:1) and white (~4.25:1) labels crisp.
  for center in [leftIconCenter, rightIconCenter] {
    let pillW: CGFloat = center == leftIconCenter ? 76 : 112
    let labelPill = topDownRect(center.x - pillW / 2.0, labelPillTop, pillW, labelPillHeight)
    let lp = NSBezierPath(roundedRect: labelPill, xRadius: labelPillHeight / 2.0, yRadius: labelPillHeight / 2.0)
    color(0x7F7B74, alpha: 0.96).setFill()
    lp.fill()
    color(0xFFFFFF, alpha: 0.16).setStroke()
    lp.lineWidth = 0.75
    lp.stroke()
  }

  // 8. Bridge between pedestals: "Drag to install" caption + moss→ivory→terracotta arrow.
  let dragAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
    .foregroundColor: color(0xB8B6AE, alpha: 0.88),
    .kern: 0.15,
  ]
  let dragStr = NSAttributedString(string: "Drag to install", attributes: dragAttrs)
  let dragSize = dragStr.size()
  dragStr.draw(at: NSPoint(x: (logicalWidth - dragSize.width) / 2.0, y: logicalHeight - 182 - dragSize.height))

  let arrowY = topDownPoint(0, leftIconCenter.y).y
  let arrowStartX: CGFloat = 276
  let arrowEndX: CGFloat = 384

  // Starting origin dot (Botanical Moss).
  ctx.setFillColor(color(0x5AB889, alpha: 0.92).cgColor)
  ctx.fillEllipse(in: CGRect(x: arrowStartX - 3, y: arrowY - 3, width: 6, height: 6))

  // Leading dashed trail.
  ctx.saveGState()
  ctx.setLineCap(.round)
  ctx.setLineWidth(1.5)
  ctx.setLineDash(phase: 0, lengths: [3, 5])
  ctx.setStrokeColor(color(0x5AB889, alpha: 0.45).cgColor)
  ctx.move(to: CGPoint(x: arrowStartX + 9, y: arrowY))
  ctx.addLine(to: CGPoint(x: arrowStartX + 34, y: arrowY))
  ctx.strokePath()
  ctx.restoreGState()

  // Main gradient arrow shaft.
  ctx.saveGState()
  let shaftStart = arrowStartX + 38
  let shaftEnd = arrowEndX - 1
  ctx.setLineCap(.round)
  ctx.setLineWidth(1.85)
  ctx.move(to: CGPoint(x: shaftStart, y: arrowY))
  ctx.addLine(to: CGPoint(x: shaftEnd, y: arrowY))
  ctx.replacePathWithStrokedPath()
  ctx.clip()
  let arrowColors = [
    color(0x5AB889, alpha: 0.85).cgColor,
    color(0xEAE6DC, alpha: 0.92).cgColor,
    color(0xE67B5A, alpha: 0.95).cgColor,
  ] as CFArray
  var arrowLocs: [CGFloat] = [0.0, 0.55, 1.0]
  if let arrowGrad = CGGradient(colorsSpace: space, colors: arrowColors, locations: &arrowLocs) {
    ctx.drawLinearGradient(
      arrowGrad,
      start: CGPoint(x: shaftStart, y: arrowY),
      end: CGPoint(x: shaftEnd, y: arrowY),
      options: []
    )
  }
  ctx.restoreGState()

  // Crisp chevron arrowhead tinted terracotta to echo the owl's book.
  ctx.saveGState()
  ctx.setStrokeColor(color(0xE67B5A, alpha: 0.96).cgColor)
  ctx.setLineWidth(1.9)
  ctx.setLineCap(.round)
  ctx.setLineJoin(.round)
  ctx.move(to: CGPoint(x: arrowEndX - 8.5, y: arrowY + 7))
  ctx.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
  ctx.addLine(to: CGPoint(x: arrowEndX - 8.5, y: arrowY - 7))
  ctx.strokePath()
  ctx.restoreGState()

  // Subtle hairline divider + breathing room above the bottom bookplate border.
  ctx.saveGState()
  ctx.setStrokeColor(color(0xF5F2EA, alpha: 0.08).cgColor)
  ctx.setLineWidth(0.75)
  let divY = topDownPoint(0, 344).y
  ctx.move(to: CGPoint(x: 64, y: divY))
  ctx.addLine(to: CGPoint(x: logicalWidth - 64, y: divY))
  ctx.strokePath()
  ctx.restoreGState()

  let prefixAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
    .foregroundColor: color(0xB8B6AE, alpha: 0.90),
  ]
  let cmdAttrs: [NSAttributedString.Key: Any] = [
    .font: monoFont(size: 12, weight: .medium),
    .foregroundColor: color(0xF2EFE7, alpha: 0.95),
  ]
  let prefixStr = NSAttributedString(string: "First launch  ", attributes: prefixAttrs)
  let cmdStr = NSAttributedString(string: "xattr -cr /Applications/Otus.app", attributes: cmdAttrs)
  let preSize = prefixStr.size()
  let cmdSize = cmdStr.size()
  let dotSpace: CGFloat = 14
  let pillPadX: CGFloat = 16
  let pillW = pillPadX * 2 + dotSpace + preSize.width + cmdSize.width
  let pillH: CGFloat = 30
  let pillTop: CGFloat = 360
  let pillRect = topDownRect((logicalWidth - pillW) / 2.0, pillTop, pillW, pillH)
  let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2.0, yRadius: pillH / 2.0)
  color(0x1B1D1B, alpha: 0.78).setFill()
  pillPath.fill()
  color(0xF5F2EA, alpha: 0.10).setStroke()
  pillPath.lineWidth = 0.75
  pillPath.stroke()

  let ochreDotX = pillRect.minX + pillPadX + 3
  let ochreDotY = pillRect.midY
  ctx.setFillColor(color(0xE3A258, alpha: 0.95).cgColor)
  ctx.fillEllipse(in: CGRect(x: ochreDotX - 3, y: ochreDotY - 3, width: 6, height: 6))

  let textBaseX = pillRect.minX + pillPadX + dotSpace
  prefixStr.draw(at: NSPoint(x: textBaseX, y: pillRect.midY - preSize.height / 2.0))
  cmdStr.draw(at: NSPoint(x: textBaseX + preSize.width, y: pillRect.midY - cmdSize.height / 2.0))

  // Quiet single-line meta caption under pill (respecting 12pt floor).
  let metaAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
    .foregroundColor: color(0x8C8A82, alpha: 0.85),
    .kern: 0.15,
  ]
  let metaStr = NSAttributedString(string: "macOS 26+  ·  Apple Silicon  ·  Ad-hoc signed", attributes: metaAttrs)
  let metaSize = metaStr.size()
  metaStr.draw(at: NSPoint(x: (logicalWidth - metaSize.width) / 2.0, y: logicalHeight - 398 - metaSize.height))

  NSGraphicsContext.restoreGraphicsState()
  return rep
}

let outputDir = CommandLine.arguments.count > 1
  ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
  : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

let rep1x = render(scale: 1.0)
let rep2x = render(scale: 2.0)

let png1x = rep1x.representation(using: .png, properties: [:])!
let png2x = rep2x.representation(using: .png, properties: [:])!

let url1x = outputDir.appendingPathComponent("background.png")
let url2x = outputDir.appendingPathComponent("background@2x.png")
let urlTiff = outputDir.appendingPathComponent("background.tiff")

try png1x.write(to: url1x)
try png2x.write(to: url2x)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
proc.arguments = ["-cathidpicheck", url1x.path, url2x.path, "-out", urlTiff.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
  fputs("error: tiffutil failed with status \(proc.terminationStatus)\n", stderr)
  exit(1)
}

// Keep only the combined HiDPI TIFF and remove intermediate PNGs unless requested.
if ProcessInfo.processInfo.environment["KEEP_PNGS"] != "1" {
  try? FileManager.default.removeItem(at: url1x)
  try? FileManager.default.removeItem(at: url2x)
}

print("Generated \(urlTiff.path)")
