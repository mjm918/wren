import AVFoundation
import AppKit
import CoreImage
import CoreText
import Foundation

// The picture of a meeting's recording: the shown screens large with the
// people beside them, or the people in a grid. It is drawn from the call's own
// video only, never from anything on the desktop.

/// Where a video comes from: a camera or a shown screen of the call.
protocol PictureSource: AnyObject {
  /// The newest picture, and a number that is new for every new picture.
  func newest() -> (image: CIImage, number: Int)?
}

/// What the recording shows and plays right now. Sent by the app on every change.
struct CallScene: Equatable {
  struct Person: Equatable {
    var id = ""
    var name = ""
    var initials = ""
    var color: UInt32 = 0xFF5E_6472
    /// The camera's track, or nil when it is off.
    var video: String?
    var mic: String?
    var micOn = false
    var speaking = false
  }

  struct Screen: Equatable {
    var track = ""
    var label = ""
  }

  var people: [Person] = []
  var screens: [Screen] = []

  init(people: [Person] = [], screens: [Screen] = []) {
    self.people = people
    self.screens = screens
  }

  init(_ data: [String: Any]) {
    people = (data["people"] as? [[String: Any]] ?? []).map { p in
      Person(
        id: p["id"] as? String ?? "",
        name: p["name"] as? String ?? "",
        initials: p["initials"] as? String ?? "",
        color: UInt32(truncatingIfNeeded: (p["color"] as? NSNumber)?.int64Value ?? 0xFF5E_6472),
        video: p["video"] as? String,
        mic: p["mic"] as? String,
        micOn: p["micOn"] as? Bool ?? false,
        speaking: p["speaking"] as? Bool ?? false)
    }
    screens = (data["screens"] as? [[String: Any]] ?? []).map { s in
      Screen(track: s["track"] as? String ?? "", label: s["label"] as? String ?? "")
    }
  }

  var videoTracks: Set<String> { Set(people.compactMap(\.video) + screens.map(\.track)) }
  var micTracks: Set<String> { Set(people.compactMap(\.mic)) }
  var openMics: Set<String> { Set(people.filter(\.micOn).compactMap(\.mic)) }
}

/// Where everything goes. Rectangles count from the top left.
struct CallLayout: Equatable {
  var screens: [CGRect] = []
  var people: [CGRect] = []

  /// How many people did not fit. They get one tile together, the last one.
  var more = 0

  static let margin: CGFloat = 24
  static let gap: CGFloat = 16
  static let strip: CGFloat = 320
  static let mostInGrid = 16
  static let mostInStrip = 5
  static let mostScreens = 4

  init(people count: Int, screens screenCount: Int, size: CGSize) {
    let all = CGRect(origin: .zero, size: size).insetBy(dx: Self.margin, dy: Self.margin)
    guard screenCount > 0 else {
      let shown = min(count, Self.mostInGrid)
      more = count > shown ? count - shown + 1 : 0
      people = Self.grid(shown, in: all, shape: 16 / 9)
      return
    }
    var stage = all
    if count > 0 {
      stage.size.width -= Self.strip + Self.gap
      let shown = min(count, Self.mostInStrip)
      more = count > shown ? count - shown + 1 : 0
      let tall = (Self.strip * 9 / 16).rounded()
      let used = CGFloat(shown) * tall + CGFloat(shown - 1) * Self.gap
      var y = (all.midY - used / 2).rounded()
      for _ in 0..<shown {
        people.append(CGRect(x: all.maxX - Self.strip, y: y, width: Self.strip, height: tall))
        y += tall + Self.gap
      }
    }
    screens = Self.grid(min(screenCount, Self.mostScreens), in: stage, shape: nil)
  }

  /// [count] equal tiles in the middle of [area], as big as they can be.
  /// Without a [shape] the tiles fill the area.
  static func grid(_ count: Int, in area: CGRect, shape: CGFloat?) -> [CGRect] {
    guard count > 0 else { return [] }
    var best = CGSize.zero
    var columns = 1
    for c in 1...count {
      let rows = (count + c - 1) / c
      var w = (area.width - gap * CGFloat(c - 1)) / CGFloat(c)
      var h = (area.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
      // What counts is how big a 16:9 picture is in the tile.
      let seen = min(w, h * 16 / 9)
      if let shape {
        w = min(w, h * shape)
        h = w / shape
      }
      if seen > min(best.width, best.height * 16 / 9) + 0.5 {
        best = CGSize(width: w.rounded(.down), height: h.rounded(.down))
        columns = c
      }
    }
    let rows = (count + columns - 1) / columns
    let tall = CGFloat(rows) * best.height + CGFloat(rows - 1) * gap
    return (0..<count).map { i in
      let row = i / columns
      let inRow = min(columns, count - row * columns)
      let wide = CGFloat(inRow) * best.width + CGFloat(inRow - 1) * gap
      return CGRect(
        x: (area.midX - wide / 2 + CGFloat(i % columns) * (best.width + gap)).rounded(),
        y: (area.midY - tall / 2 + CGFloat(row) * (best.height + gap)).rounded(),
        width: best.width, height: best.height)
    }
  }
}

/// Draws the scene into pictures for the video file.
final class CallPictureMaker {
  let size: CGSize
  private let context: CIContext
  private var cover: (CallScene, Set<String>, CIImage)?
  private let ground = CIImage(color: CIColor(red: 0.075, green: 0.078, blue: 0.09))

  init(size: CGSize) {
    self.size = size
    // No colour changes on the way: what the call shows is what is recorded.
    let options: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .cacheIntermediates: false]
    if let device = MTLCreateSystemDefaultDevice() {
      context = CIContext(mtlDevice: device, options: options)
    } else {
      context = CIContext(options: options)
    }
  }

  func draw(_ scene: CallScene, sources: [String: PictureSource], into buffer: CVPixelBuffer) {
    let layout = CallLayout(people: scene.people.count, screens: scene.screens.count, size: size)
    let all = CGRect(origin: .zero, size: size)
    var picture = ground.cropped(to: all)
    var live = Set<String>()

    for (screen, spot) in zip(scene.screens, layout.screens) {
      guard let image = sources[screen.track]?.newest()?.image else { continue }
      live.insert(screen.track)
      picture = place(image, in: spot, fill: false).composited(over: picture)
    }
    let faces = layout.people.count - (layout.more > 0 ? 1 : 0)
    for (person, spot) in zip(scene.people, layout.people.prefix(faces)) {
      guard let track = person.video, let image = sources[track]?.newest()?.image else { continue }
      live.insert(track)
      picture = place(image, in: spot, fill: true).composited(over: picture)
    }

    // Names, corners and initials only change now and then.
    if cover == nil || cover!.0 != scene || cover!.1 != live {
      cover = (scene, live, drawCover(scene, layout, live))
    }
    picture = cover!.2.composited(over: picture)
    context.render(picture, to: buffer, bounds: all, colorSpace: nil)
  }

  /// [spot] counts from the top left, Core Image from the bottom left.
  private func place(_ image: CIImage, in spot: CGRect, fill: Bool) -> CIImage {
    let from = image.extent
    guard from.width > 0, from.height > 0, !from.isInfinite else { return CIImage.empty() }
    let target = CGRect(x: spot.minX, y: size.height - spot.maxY, width: spot.width, height: spot.height)
    let sx = target.width / from.width
    let sy = target.height / from.height
    let scale = fill ? max(sx, sy) : min(sx, sy)
    let source = scale < 0.6 ? image.samplingLinear().applyingFilter("CILanczosScaleTransform", parameters: ["inputScale": scale, "inputAspectRatio": 1.0]) : image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let e = source.extent
    return source
      .transformed(by: CGAffineTransform(translationX: target.midX - e.midX, y: target.midY - e.midY))
      .cropped(to: target)
  }

  // MARK: - What lies over the videos

  private func drawCover(_ scene: CallScene, _ layout: CallLayout, _ live: Set<String>) -> CIImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard let g = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return CIImage.empty() }
    // From here on everything counts from the top left.
    g.translateBy(x: 0, y: size.height)
    g.scaleBy(x: 1, y: -1)
    g.setFillColor(CGColor(srgbRed: 0.075, green: 0.078, blue: 0.09, alpha: 1))
    g.fill(CGRect(origin: .zero, size: size))

    for (screen, spot) in zip(scene.screens, layout.screens) {
      let shape = CGPath(roundedRect: spot, cornerWidth: 14, cornerHeight: 14, transform: nil)
      if live.contains(screen.track) {
        cut(shape, from: g)
      } else {
        fill(shape, g, CGColor(srgbRed: 0.13, green: 0.135, blue: 0.15, alpha: 1))
      }
      nameTag(screen.label, in: spot, muted: false, g, size: 20)
    }

    let last = layout.people.count - 1
    for (i, spot) in layout.people.enumerated() {
      let round = min(20, spot.height * 0.09)
      let shape = CGPath(roundedRect: spot, cornerWidth: round, cornerHeight: round, transform: nil)
      if layout.more > 0, i == last {
        fill(shape, g, CGColor(srgbRed: 0.17, green: 0.175, blue: 0.195, alpha: 1))
        text("+\(layout.more)", at: CGPoint(x: spot.midX, y: spot.midY), size: spot.height * 0.24, weight: .semibold, g, centred: true)
        continue
      }
      let person = scene.people[i]
      if let track = person.video, live.contains(track) {
        cut(shape, from: g)
      } else {
        fill(shape, g, CGColor(srgbRed: 0.17, green: 0.175, blue: 0.195, alpha: 1))
        let r = min(110, spot.height * 0.24)
        g.setFillColor(color(person.color))
        g.fillEllipse(in: CGRect(x: spot.midX - r, y: spot.midY - r, width: r * 2, height: r * 2))
        text(person.initials, at: CGPoint(x: spot.midX, y: spot.midY), size: r * 0.78, weight: .semibold, g, centred: true)
      }
      nameTag(person.name, in: spot, muted: !person.micOn, g, size: max(18, min(26, spot.height * 0.06)))
      if person.speaking && person.micOn {
        let line: CGFloat = 5
        g.addPath(CGPath(roundedRect: spot.insetBy(dx: line / 2, dy: line / 2), cornerWidth: round - line / 2, cornerHeight: round - line / 2, transform: nil))
        g.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1))
        g.setLineWidth(line)
        g.strokePath()
      }
    }
    guard let image = g.makeImage() else { return CIImage.empty() }
    return CIImage(cgImage: image, options: [.colorSpace: NSNull()])
  }

  private func color(_ argb: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((argb >> 16) & 255) / 255, green: CGFloat((argb >> 8) & 255) / 255, blue: CGFloat(argb & 255) / 255, alpha: 1)
  }

  private func fill(_ path: CGPath, _ g: CGContext, _ color: CGColor) {
    g.addPath(path)
    g.setFillColor(color)
    g.fillPath()
  }

  /// A hole with the video behind it.
  private func cut(_ path: CGPath, from g: CGContext) {
    g.saveGState()
    g.setBlendMode(.clear)
    g.addPath(path)
    g.fillPath()
    g.restoreGState()
  }

  private func line(_ words: String, size: CGFloat, weight: NSFont.Weight, most: CGFloat) -> CTLine {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let look: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)]
    let full = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: look))
    let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: look))
    return CTLineCreateTruncatedLine(full, Double(most), .end, dots) ?? full
  }

  private func text(_ words: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight, _ g: CGContext, centred: Bool, most: CGFloat = 4000) {
    let l = line(words, size: size, weight: weight, most: most)
    let wide = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
    g.saveGState()
    // Letters stand on their feet: the page is upside down here.
    g.translateBy(x: centred ? point.x - wide / 2 : point.x, y: point.y + size * 0.352)
    g.scaleBy(x: 1, y: -1)
    g.textPosition = .zero
    CTLineDraw(l, g)
    g.restoreGState()
  }

  private func nameTag(_ name: String, in spot: CGRect, muted: Bool, _ g: CGContext, size: CGFloat) {
    guard !name.isEmpty else { return }
    let inset = size * 0.6
    let icon = muted ? size * 1.25 : 0
    let most = spot.width - inset * 4 - icon
    let l = line(name, size: size, weight: .medium, most: most)
    let wide = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) + inset * 2 + icon
    let tall = (size * 1.75).rounded()
    let tag = CGRect(x: spot.minX + inset, y: spot.maxY - inset - tall, width: wide, height: tall)
    fill(CGPath(roundedRect: tag, cornerWidth: tall * 0.28, cornerHeight: tall * 0.28, transform: nil), g, CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.58))
    if muted { micOff(CGRect(x: tag.minX + inset * 0.8, y: tag.midY - size / 2, width: size, height: size), g) }
    text(name, at: CGPoint(x: tag.minX + inset + icon, y: tag.midY), size: size, weight: .medium, g, centred: false, most: most)
  }

  /// A small microphone with a line through it.
  private func micOff(_ box: CGRect, _ g: CGContext) {
    let u = box.width / 16
    g.saveGState()
    g.translateBy(x: box.minX, y: box.minY)
    g.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    g.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    g.addPath(CGPath(roundedRect: CGRect(x: 5.5 * u, y: 1 * u, width: 5 * u, height: 8.5 * u), cornerWidth: 2.5 * u, cornerHeight: 2.5 * u, transform: nil))
    g.fillPath()
    g.setLineCap(.round)
    g.setLineWidth(1.5 * u)
    g.addArc(center: CGPoint(x: 8 * u, y: 7.5 * u), radius: 4.6 * u, startAngle: 0, endAngle: .pi, clockwise: false)
    g.strokePath()
    g.move(to: CGPoint(x: 8 * u, y: 12.2 * u))
    g.addLine(to: CGPoint(x: 8 * u, y: 14.6 * u))
    g.strokePath()
    g.move(to: CGPoint(x: 2.4 * u, y: 1.8 * u))
    g.addLine(to: CGPoint(x: 13.6 * u, y: 14.2 * u))
    g.strokePath()
    g.restoreGState()
  }
}
