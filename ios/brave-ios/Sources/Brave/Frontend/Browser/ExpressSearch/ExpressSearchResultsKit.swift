// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import BraveUI
import CoreText
import ExpressCore
import QuartzCore
import SDWebImage
import SwiftUI
import UIKit

// The pieces the results page and its heroes share (Android's `SearchStyle`, `SearchGlyph` and
// the helpers in `TakeTile`/`CompiledHero`): motion maths, the frame clock, the hero title, the
// wasabi pill, eyebrows, faces, take stills and small glyphs. Values are the handoff's, in points
// at the 402 × 893 reference phone.

// MARK: - Motion

enum ExpressSearchPageMotion {
  /// The page opens from the Comments button over this long (Android's `REVEAL_MS`).
  static let reveal: TimeInterval = 0.45
  /// Reduced motion: everything is a crossfade this long (`REDUCED_MS`).
  static let reduced: TimeInterval = 0.2

  /// Whether to animate at all (Reduce Motion off).
  static var isOn: Bool { !UIAccessibility.isReduceMotionEnabled }

  /// `x` clamped to 0...1 (the reference's `cl`).
  static func cl(_ x: Double) -> Double { min(1, max(0, x)) }

  /// Ease-out cubic (`eo`).
  static func eo(_ x: Double) -> Double {
    let c = 1 - cl(x)
    return 1 - c * c * c
  }

  /// Ease-in-out cubic (`eio`).
  static func eio(_ x: Double) -> Double {
    let x = cl(x)
    return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
  }

  /// Ease-out-back, as the reference's `ob()`.
  static func ob(_ x: Double) -> Double {
    let x = cl(x)
    guard x > 0 else { return 0 }
    let m = x - 1
    return 1 + 2.5 * m * m * m + 1.5 * m * m
  }

  /// The default ease-out, `cubic-bezier(.2,.9,.3,1)`.
  static let easeOut = ExpressSearchPageCurve(0.2, 0.9, 0.3, 1)
  /// CSS `ease`.
  static let cssEase = ExpressSearchPageCurve(0.25, 0.1, 0.25, 1)
  /// CSS `ease-in-out`.
  static let cssEaseInOut = ExpressSearchPageCurve(0.42, 0, 0.58, 1)
  /// The reference's ease-in-out for reveals, closes and the tile expansion.
  static let easeInOut = ExpressSearchPageCurve(0.65, 0, 0.35, 1)

  /// The tile expansion and other ease-in-outs as a SwiftUI animation.
  static func easeInOutAnimation(_ duration: Double) -> Animation {
    .timingCurve(0.65, 0, 0.35, 1, duration: duration)
  }

  /// Android's `DecelerateInterpolator(1.5)` (ease-out cubic) as a SwiftUI animation.
  static func decelerate(_ duration: Double) -> Animation {
    .timingCurve(0.215, 0.61, 0.355, 1, duration: duration)
  }
}

/// A CSS `cubic-bezier(x1, y1, x2, y2)` timing function, evaluated at a progress 0...1.
struct ExpressSearchPageCurve {
  let x1: Double
  let y1: Double
  let x2: Double
  let y2: Double

  init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
    self.x1 = x1
    self.y1 = y1
    self.x2 = x2
    self.y2 = y2
  }

  func callAsFunction(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    if x <= 0 || x >= 1 { return x }
    // Newton's method for the curve parameter whose x is `x`, bisection if it stalls.
    var u = x
    for _ in 0..<8 {
      let dx = Self.sample(u, x1, x2) - x
      if abs(dx) < 1e-5 { return Self.sample(u, y1, y2) }
      let slope = Self.slope(u, x1, x2)
      if abs(slope) < 1e-6 { break }
      u = min(1, max(0, u - dx / slope))
    }
    var lo = 0.0
    var hi = 1.0
    u = x
    for _ in 0..<30 {
      let value = Self.sample(u, x1, x2)
      if abs(value - x) < 1e-5 { break }
      if value < x { lo = u } else { hi = u }
      u = (lo + hi) / 2
    }
    return Self.sample(u, y1, y2)
  }

  private static func sample(_ u: Double, _ p1: Double, _ p2: Double) -> Double {
    let v = 1 - u
    return 3 * v * v * u * p1 + 3 * v * u * u * p2 + u * u * u
  }

  private static func slope(_ u: Double, _ p1: Double, _ p2: Double) -> Double {
    let v = 1 - u
    return 3 * v * v * p1 + 6 * v * u * (p2 - p1) + 3 * u * u * (1 - p2)
  }
}

/// A frame clock (Android's `TimeAnimator`): calls `tick` with the seconds since `start` on every
/// screen refresh until it returns false or `stop()` runs.
@MainActor
final class ExpressSearchPageClock {
  private var link: CADisplayLink?
  private var startedAt: CFTimeInterval = 0
  private var tick: ((TimeInterval) -> Bool)?

  var isRunning: Bool { link != nil }

  func start(_ tick: @escaping (TimeInterval) -> Bool) {
    stop()
    self.tick = tick
    startedAt = CACurrentMediaTime()
    let proxy = Proxy()
    proxy.owner = self
    let link = CADisplayLink(target: proxy, selector: #selector(Proxy.step(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
    tick = nil
  }

  fileprivate func step() {
    guard let tick else {
      stop()
      return
    }
    if !tick(CACurrentMediaTime() - startedAt) { stop() }
  }

  /// The display link's target: it keeps the link from retaining the clock, and ends the link
  /// once the clock is gone.
  private final class Proxy: NSObject {
    weak var owner: ExpressSearchPageClock?

    @objc func step(_ link: CADisplayLink) {
      MainActor.assumeIsolated {
        guard let owner else {
          link.invalidate()
          return
        }
        owner.step()
      }
    }
  }
}

// MARK: - Formats and copy

enum ExpressSearchPageFormat {
  private static let decimal: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.numberStyle = .decimal
    return formatter
  }()

  /// Counts on pills: "2,431", compact ("123K") past 99,999 (Android's `SearchStyle.count`).
  static func count(_ n: Int) -> String {
    if n < 100_000 { return decimal.string(from: NSNumber(value: n)) ?? "\(n)" }
    return ExpressNumberFormat.compact(n)
  }

  /// "1:02" for a length in milliseconds; nil when unknown.
  static func duration(milliseconds ms: Int) -> String? {
    guard ms > 0 else { return nil }
    let seconds = Int((Double(ms) / 1000).rounded())
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }

  /// The lead's caption (Android's `CompiledHero.clip`): at most `max` characters, cut at a word
  /// boundary with trailing punctuation dropped, then "…".
  static func clip(_ text: String, max: Int) -> String {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    guard clean.count > max else { return clean }
    var cut = String(clean.prefix(max))
    if let space = cut.lastIndex(of: " "), space > cut.startIndex {
      cut = String(cut[..<space])
    }
    cut = cut.replacingOccurrences(of: "[\\s.,;:!?\\-–—]+$", with: "", options: .regularExpression)
    return cut + "…"
  }

  /// "#Topic" for a hashtag with or without its "#"; empty for none.
  static func hashtagTitle(_ hashtag: String?) -> String {
    guard let hashtag, !hashtag.isEmpty else { return "" }
    return hashtag.hasPrefix("#") ? hashtag : "#" + hashtag
  }
}

enum ExpressSearchPageFonts {
  /// Inter at `weight` with tabular numbers (pills and counts).
  static func tabular(_ size: CGFloat, _ weight: CGFloat) -> Font {
    let base = ExpressSearchStyle.uiInter(size, weight)
    let descriptor = base.fontDescriptor.addingAttributes([
      .featureSettings: [
        [
          UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
          UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]
      ]
    ])
    return Font(UIFont(descriptor: descriptor, size: size))
  }
}

// MARK: - Takes

extension ExpressComment {
  /// No picture or video: shown as a warm-white quote (Android's `SearchUgc.isText`).
  var searchPageIsText: Bool { imageURL == nil && videoURL == nil }

  var searchPageIsVideo: Bool { videoURL != nil }

  /// The author's handle (`SearchUgc.handleOf`).
  var searchPageHandle: String { authorName }

  /// "0:18" for a video take with a known length (`SearchUgc.durationOf`).
  var searchPageDuration: String? {
    guard videoURL != nil else { return nil }
    return ExpressSearchPageFormat.duration(milliseconds: audioDurationMs)
  }

  var searchPageText: String { content.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// The tile's screen reader label (spec/08): "<handle>'s video take, 0:18" or
  /// "<handle>: <text>".
  var searchPageDescription: String {
    if searchPageIsText { return "\(searchPageHandle): \(searchPageText)" }
    if let duration = searchPageDuration { return "\(searchPageHandle)’s video take, \(duration)" }
    return "\(searchPageHandle)’s video take"
  }
}

/// Take stills (Android's `TakeTile.loadStill`): the take's picture or poster, else the video's
/// first frame. A still that can't load leaves the frame as it is.
@MainActor
enum ExpressSearchPageStills {
  private static let cache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = 60
    return cache
  }()
  private static let framePixels: CGFloat = 720

  /// The still if it's in memory already.
  static func cached(_ take: ExpressComment) -> UIImage? {
    if let image = cache.object(forKey: take.id as NSString) { return image }
    if let url = take.imageURL,
      let image = SDImageCache.shared.imageFromMemoryCache(
        forKey: SDWebImageManager.shared.cacheKey(for: url)
      )
    {
      return image
    }
    if let video = take.videoURL,
      let frame = ExpressVideoFrames.cachedFrame(of: video, maxPixels: framePixels)
    {
      return frame
    }
    return nil
  }

  static func load(_ take: ExpressComment) async -> UIImage? {
    if let hit = cached(take) { return hit }
    var image: UIImage?
    if let url = take.imageURL {
      image = await SDWebImageManager.shared.downloadImage(url: url)
    }
    if image == nil, let video = take.videoURL {
      image = await ExpressVideoFrames.frame(of: video, maxPixels: framePixels)
    }
    if let image { cache.setObject(image, forKey: take.id as NSString) }
    return image
  }
}

/// A take's still filling its frame (clear until it loads, and if it never does).
struct ExpressSearchPageStill: View {
  let take: ExpressComment
  var blur: CGFloat = 0
  /// Called once the still shows.
  var onReady: (() -> Void)? = nil

  @State private var image: UIImage?

  var body: some View {
    Color.clear
      .overlay {
        if let image {
          Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .blur(radius: blur, opaque: blur > 0)
        }
      }
      .clipped()
      .accessibilityHidden(true)
      .task(id: take.id) {
        if image == nil { image = ExpressSearchPageStills.cached(take) }
        if image == nil { image = await ExpressSearchPageStills.load(take) }
        if image != nil { onReady?() }
      }
  }
}

// MARK: - Matched words

extension ExpressSearchMarks {
  /// `text` with the wasabi marker behind `words`, swept in left to right to `progress` (0...1):
  /// each matched word is marked up to that share of its characters (Android's `MarkerSpan`).
  static func swept(_ text: String, words: [String], progress: CGFloat) -> AttributedString {
    var attributed = AttributedString(text)
    guard progress > 0, !words.isEmpty else { return attributed }
    for range in ranges(of: words, in: text) {
      let length = text[range].count
      guard length > 0 else { continue }
      let shown = progress >= 1 ? length : min(length, Int((CGFloat(length) * progress).rounded(.up)))
      guard shown > 0 else { continue }
      let end = text.index(range.lowerBound, offsetBy: shown)
      guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
        let upper = AttributedString.Index(end, within: attributed)
      else { continue }
      attributed[lower..<upper].backgroundColor = ExpressSearchStyle.wasabiMarker
    }
    return attributed
  }
}

// MARK: - Hero title

/// The hero title's type (spec/00 "Title"): Inter 800 22/1.15, −.03em, two lines at most with
/// balanced wrapping and an ellipsis. Laid out with TextKit so the two-line clamp, the balanced
/// break and case 3's 2 pt underline are exact.
@MainActor
enum ExpressSearchPageTitleLayout {
  static let lineHeight: CGFloat = 22 * 1.15
  static let maxLines = 2
  static var font: UIFont { ExpressSearchStyle.uiInter(22, 800) }

  private static var lineCounts: [String: Int] = [:]

  static func attributed(_ text: String, color: UIColor) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
    paragraph.lineBreakMode = .byWordWrapping
    return NSAttributedString(
      string: text,
      attributes: [
        .font: font,
        .kern: -0.03 * 22,
        .foregroundColor: color,
        .paragraphStyle: paragraph,
      ]
    )
  }

  /// A TextKit stack for `text` at `width`, `maxLines` (0 for any) with a tail ellipsis.
  static func make(
    _ text: String,
    color: UIColor,
    width: CGFloat,
    maxLines: Int
  ) -> (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer) {
    let storage = NSTextStorage(attributedString: attributed(text, color: color))
    let manager = NSLayoutManager()
    let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.maximumNumberOfLines = maxLines
    container.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
    manager.addTextContainer(container)
    storage.addLayoutManager(manager)
    manager.ensureLayout(for: container)
    return (storage, manager, container)
  }

  /// How many lines `text` takes at `width`, uncapped.
  static func lineCount(_ text: String, width: CGFloat) -> Int {
    guard !text.isEmpty else { return 0 }
    // SwiftUI proposes an infinite width when it asks for the ideal size.
    guard width.isFinite, width > 1 else { return 1 }
    let key = "\(Int(width * 2))|\(text)"
    if let known = lineCounts[key] { return known }
    let stack = make(text, color: .white, width: width, maxLines: 0)
    var lines = 0
    var index = 0
    let glyphs = stack.manager.numberOfGlyphs
    while index < glyphs {
      var range = NSRange()
      stack.manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
      guard range.length > 0 else { break }
      index = NSMaxRange(range)
      lines += 1
    }
    lines = max(lines, 1)
    if lineCounts.count > 200 { lineCounts.removeAll() }
    lineCounts[key] = lines
    return lines
  }

  /// Balanced wrapping: for a title that takes two lines, the narrowest width that keeps it on
  /// two, so the lines come out about even.
  static func balancedWidth(_ text: String, width: CGFloat) -> CGFloat {
    guard lineCount(text, width: width) == 2 else { return width }
    var lo = width / 2
    var hi = width
    for _ in 0..<10 {
      let mid = (lo + hi) / 2
      if lineCount(text, width: mid) <= 2 { hi = mid } else { lo = mid }
    }
    return min(width, ceil(hi) + 1)
  }

  /// The width of `text` on one line.
  static func singleLineWidth(_ text: String) -> CGFloat {
    ceil(attributed(text, color: .white).boundingRect(
      with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: lineHeight * 2),
      options: [.usesLineFragmentOrigin],
      context: nil
    ).width)
  }
}

/// Draws the hero title: the balanced, clamped text and case 3's matched-word underlines.
final class ExpressSearchPageTitleView: UIView {
  var text = "" {
    didSet {
      guard text != oldValue else { return }
      accessibilityLabel = text
      setNeedsDisplay()
    }
  }
  var color: UIColor = .white {
    didSet { if color != oldValue { setNeedsDisplay() } }
  }
  /// Ranges of `text` (UTF-16) that get case 3's 2 pt underline.
  var underlines: [NSRange] = [] {
    didSet { if underlines != oldValue { setNeedsDisplay() } }
  }
  var underlineProgress: CGFloat = 1 {
    didSet { if underlineProgress != oldValue { setNeedsDisplay() } }
  }
  /// Cases 3 and 4: `0 2px 16px rgba(0,0,0,.3)`.
  var hasShadow = false {
    didSet {
      layer.shadowOpacity = hasShadow ? 0.3 : 0
      layer.shadowRadius = 8
      layer.shadowOffset = CGSize(width: 0, height: 2)
      layer.shadowColor = UIColor.black.cgColor
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    contentMode = .redraw
    isAccessibilityElement = true
    accessibilityTraits = .staticText
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard !text.isEmpty, bounds.width > 1 else { return }
    let width = ExpressSearchPageTitleLayout.balancedWidth(text, width: bounds.width)
    let stack = ExpressSearchPageTitleLayout.make(
      text,
      color: color,
      width: width,
      maxLines: ExpressSearchPageTitleLayout.maxLines
    )
    let glyphs = stack.manager.glyphRange(for: stack.container)
    if underlineProgress > 0, !underlines.isEmpty {
      drawUnderlines(stack.manager, stack.container, glyphs)
    }
    stack.manager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
  }

  /// A 2 pt soft wasabi bar under each matched run, per line, trailing spaces left out (Android's
  /// `SearchStyle.UnderlineSpan`).
  private func drawUnderlines(_ manager: NSLayoutManager, _ container: NSTextContainer, _ shown: NSRange) {
    guard let context = UIGraphicsGetCurrentContext() else { return }
    let font = ExpressSearchPageTitleLayout.font
    let string = text as NSString
    context.setFillColor(ExpressSearchStyle.uiWasabi.withAlphaComponent(0.85 * min(1, underlineProgress)).cgColor)
    for range in underlines {
      let wanted = NSIntersectionRange(
        manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
        shown
      )
      guard wanted.length > 0 else { continue }
      manager.enumerateLineFragments(forGlyphRange: wanted) { lineRect, _, _, lineGlyphs, _ in
        let part = NSIntersectionRange(wanted, lineGlyphs)
        guard part.length > 0 else { return }
        let characters = manager.characterRange(forGlyphRange: part, actualGlyphRange: nil)
        let piece = string.substring(with: characters)
        let trimmed = piece.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let length = (trimmed as NSString).length
        guard length > 0 else { return }
        let glyphRange = manager.glyphRange(
          forCharacterRange: NSRange(location: characters.location, length: length),
          actualCharacterRange: nil
        )
        // Selection rects follow the glyph advances. `boundingRect(forGlyphRange:)` unions ink
        // boxes, and for the variable Inter on iOS those fall back to the font's whole bounding
        // box, which made every bar ~50 pt too wide.
        var box = CGRect.null
        manager.enumerateEnclosingRects(
          forGlyphRange: glyphRange,
          withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
          in: container
        ) { rect, _ in
          box = box.union(rect)
        }
        guard !box.isNull, box.width > 0 else { return }
        let baseline = lineRect.minY + manager.location(forGlyphAt: glyphRange.location).y
        let y = baseline + (-font.descender) * 0.55
        context.fill(CGRect(x: box.minX, y: y, width: box.width, height: 2))
      }
    }
  }
}

/// The hero title in SwiftUI. It takes the width it's offered and is as tall as its lines.
struct ExpressSearchPageTitle: UIViewRepresentable {
  let text: String
  /// Cases 3 and 4: pure white with a soft shadow; otherwise warm white.
  var onCard = false
  var underlines: [NSRange] = []
  var underlineProgress: CGFloat = 1
  var isHeading = false
  /// False where a parent speaks for the title (the case 3/4 card).
  var isAccessible = true

  func makeUIView(context: Context) -> ExpressSearchPageTitleView {
    let view = ExpressSearchPageTitleView()
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
  }

  func updateUIView(_ view: ExpressSearchPageTitleView, context: Context) {
    view.text = text
    view.color = onCard ? .white : UIColor(expressRGB: 0xFAF9F2)
    view.hasShadow = onCard
    view.underlines = underlines
    view.underlineProgress = underlineProgress
    view.isAccessibilityElement = isAccessible
    view.accessibilityTraits = isHeading ? [.staticText, .header] : .staticText
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    uiView: ExpressSearchPageTitleView,
    context: Context
  ) -> CGSize? {
    // nil or infinite (an ideal-size proposal): the width of one unwrapped line.
    let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
    let width = proposed ?? ExpressSearchPageTitleLayout.singleLineWidth(text)
    let lines = min(
      ExpressSearchPageTitleLayout.lineCount(text, width: width),
      ExpressSearchPageTitleLayout.maxLines
    )
    return CGSize(width: width, height: CGFloat(max(lines, 1)) * ExpressSearchPageTitleLayout.lineHeight)
  }
}

// MARK: - Pill, eyebrow, face

/// The wasabi pill (spec/00 "Primary pill"): 36 tall, radius 18, padding 0 14 0 12, Inter 600 13.5
/// ink with tabular numbers, the 11 pt play triangle when `play`. Its hit area reaches 44 pt.
struct ExpressSearchPagePill: View {
  let label: String
  var play = false
  var accessibilityText: String? = nil
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ExpressSearchPagePillLabel(label: label, play: play)
        // The hit area reaches 44 tall.
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .padding(.vertical, -4)
    }
    .buttonStyle(ExpressSearchPagePressStyle())
    .fixedSize()
    .accessibilityLabel(accessibilityText ?? label)
  }
}

/// The pill's look alone, for a pill inside a larger button (cases 3 and 4).
struct ExpressSearchPagePillLabel: View {
  let label: String
  var play = false

  var body: some View {
    HStack(spacing: 6) {
      if play {
        ExpressSearchPagePlayTriangle(color: ExpressSearchStyle.ink)
          .frame(width: 11, height: 11)
      }
      Text(label)
        .font(ExpressSearchPageFonts.tabular(13.5, 600))
        .foregroundColor(ExpressSearchStyle.ink)
        .lineLimit(1)
    }
    .padding(.leading, play ? 12 : 14)
    .padding(.trailing, 14)
    .frame(height: 36)
    .background(Capsule().fill(ExpressSearchStyle.wasabi))
    .fixedSize()
  }
}

/// A light press: the control dims a little while held.
struct ExpressSearchPagePressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.82 : 1)
  }
}

/// The hero eyebrow (spec/00): the 12 pt search glyph and the label, Inter 600 11.5/14, .08em,
/// uppercase, gap 6.
struct ExpressSearchPageEyebrow: View {
  let text: String
  let color: Color
  var glyphRotation: Double = 0

  var body: some View {
    HStack(spacing: 6) {
      ExpressSearchPageGlyph(size: 12, color: color, svgStroke: 3)
        .rotationEffect(.degrees(glyphRotation))
      ExpressSearchPageEyebrowText(text: text, color: color)
    }
  }
}

struct ExpressSearchPageEyebrowText: View {
  let text: String
  let color: Color

  var body: some View {
    Text(text.uppercased())
      .font(ExpressSearchStyle.inter(11.5, 600))
      .tracking(11.5 * 0.08)
      .foregroundColor(color)
      .lineLimit(1)
  }
}

/// A round face; `ring` adds the 1.5 pt white ring the video surfaces use (3 pt wider overall).
struct ExpressSearchPageFace: View {
  let url: URL?
  let size: CGFloat
  var ring = false

  var body: some View {
    ExpressAvatarView(url: url, size: size)
      .padding(ring ? 1.5 : 0)
      .background(Circle().fill(Color.white.opacity(ring ? 0.9 : 0)))
      .accessibilityHidden(true)
  }
}

// MARK: - Glyphs

/// `ExpressSearchGlyph` with the reference SVG's stroke (given in its 24-unit box), so a 12 pt
/// eyebrow glyph with stroke 3 draws 1.5 pt like the handoff and Android.
struct ExpressSearchPageGlyph: View {
  var size: CGFloat
  var color: Color
  var svgStroke: CGFloat

  var body: some View {
    ExpressSearchGlyph(size: size, color: color, lineWidth: svgStroke * 18 / 24)
  }
}

/// Case 2's found glyph (Android's `SearchGlyph.setCheck`): the lens fades and shrinks while a
/// check draws itself (`M5 12.5l4.5 4.5L19 7.5`), `check` 0...1.
struct ExpressSearchPageCheckGlyph: View {
  var size: CGFloat
  var color: Color
  var check: CGFloat
  var svgStroke: CGFloat = 3

  var body: some View {
    Canvas { context, canvas in
      let s = canvas.width / 24
      let style = StrokeStyle(lineWidth: svgStroke * s, lineCap: .round, lineJoin: .round)
      if check < 1 {
        var lens = context
        lens.opacity = 1 - min(1, Double(check) * 2)
        let shrink = 1 - 0.3 * check
        lens.translateBy(x: canvas.width / 2, y: canvas.height / 2)
        lens.scaleBy(x: shrink, y: shrink)
        lens.translateBy(x: -canvas.width / 2, y: -canvas.height / 2)
        var ring = Path()
        ring.addEllipse(in: CGRect(x: 4 * s, y: 4 * s, width: 13 * s, height: 13 * s))
        var handle = Path()
        handle.move(to: CGPoint(x: 15.5 * s, y: 15.5 * s))
        handle.addLine(to: CGPoint(x: 21 * s, y: 21 * s))
        lens.stroke(ring, with: .color(color), style: style)
        lens.stroke(handle, with: .color(color), style: style)
      }
      if check > 0 {
        var tick = Path()
        tick.move(to: CGPoint(x: 5 * s, y: 12.5 * s))
        tick.addLine(to: CGPoint(x: 9.5 * s, y: 17 * s))
        tick.addLine(to: CGPoint(x: 19 * s, y: 7.5 * s))
        context.stroke(tick.trimmedPath(from: 0, to: min(1, check)), with: .color(color), style: style)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// The top bar's Back arrow: 24 pt, 2 pt stroke, round caps.
struct ExpressSearchPageBackArrow: View {
  var color: Color = ExpressSearchStyle.warmWhite

  var body: some View {
    Canvas { context, canvas in
      let s = canvas.width / 24
      var arrow = Path()
      arrow.move(to: CGPoint(x: 19 * s, y: 12 * s))
      arrow.addLine(to: CGPoint(x: 5 * s, y: 12 * s))
      arrow.move(to: CGPoint(x: 12 * s, y: 5 * s))
      arrow.addLine(to: CGPoint(x: 5 * s, y: 12 * s))
      arrow.addLine(to: CGPoint(x: 12 * s, y: 19 * s))
      context.stroke(
        arrow,
        with: .color(color),
        style: StrokeStyle(lineWidth: 2 * s, lineCap: .round, lineJoin: .round)
      )
    }
    .frame(width: 24, height: 24)
    .accessibilityHidden(true)
  }
}

/// The play triangle on pills and tiles (`M7 4.5v15l12.5-7.5z` in a 24 box).
struct ExpressSearchPagePlayTriangle: View {
  var color: Color

  var body: some View {
    Canvas { context, canvas in
      let s = canvas.width / 24
      var path = Path()
      path.move(to: CGPoint(x: 7 * s, y: 4.5 * s))
      path.addLine(to: CGPoint(x: 7 * s, y: 19.5 * s))
      path.addLine(to: CGPoint(x: 19.5 * s, y: 12 * s))
      path.closeSubpath()
      context.fill(path, with: .color(color))
    }
    .accessibilityHidden(true)
  }
}

/// A circle at rgba(0,0,0,.38) with a white play triangle (tiles).
struct ExpressSearchPagePlayCircle: View {
  let size: CGFloat
  let triangle: CGFloat

  var body: some View {
    Circle()
      .fill(Color.black.opacity(0.38))
      .frame(width: size, height: size)
      .overlay {
        ExpressSearchPagePlayTriangle(color: .white)
          .frame(width: triangle, height: triangle)
      }
      .accessibilityHidden(true)
  }
}

/// The muted mark: a white speaker with an x, in a 24 box.
struct ExpressSearchPageMutedIcon: View {
  var body: some View {
    Canvas { context, canvas in
      let s = canvas.width / 24
      var speaker = Path()
      speaker.move(to: CGPoint(x: 11 * s, y: 5 * s))
      speaker.addLine(to: CGPoint(x: 6 * s, y: 9 * s))
      speaker.addLine(to: CGPoint(x: 2 * s, y: 9 * s))
      speaker.addLine(to: CGPoint(x: 2 * s, y: 15 * s))
      speaker.addLine(to: CGPoint(x: 6 * s, y: 15 * s))
      speaker.addLine(to: CGPoint(x: 11 * s, y: 19 * s))
      speaker.closeSubpath()
      context.fill(speaker, with: .color(.white))
      var cross = Path()
      cross.move(to: CGPoint(x: 16 * s, y: 9 * s))
      cross.addLine(to: CGPoint(x: 22 * s, y: 15 * s))
      cross.move(to: CGPoint(x: 22 * s, y: 9 * s))
      cross.addLine(to: CGPoint(x: 16 * s, y: 15 * s))
      context.stroke(cross, with: .color(.white), style: StrokeStyle(lineWidth: 2.2 * s, lineCap: .round))
    }
    .accessibilityHidden(true)
  }
}

// MARK: - Window

enum ExpressSearchPageWindow {
  /// The key window's safe area, for when the page's own geometry doesn't report it.
  @MainActor static var safeAreaInsets: UIEdgeInsets {
    UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow }
      .first?.safeAreaInsets ?? .zero
  }
}
