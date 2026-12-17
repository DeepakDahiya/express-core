// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreText
import QuartzCore
import UIKit
import os.log

// The UGC sign-up's look (Android `browser_express_ugc_signup_*` colours and fonts, from
// ugc-signup-handoff src/theme.ts): dark in both themes, Space Grotesk for display text and
// Inter for the rest.

// MARK: - Colours

enum UgcSignupColors {
  static let background = UIColor(ugcARGB: 0xFF0B_0F09)
  /// The panel's fade into the hero, 55% of the way down its top 40 pt.
  static let panelFade = UIColor(ugcARGB: 0xF00B_0F09)
  static let ink = UIColor(ugcARGB: 0xFFEE_F3E2)
  static let inkStrong = UIColor(ugcARGB: 0xFFF4_F8EA)
  static let sub = UIColor(ugcARGB: 0xFFB4_BDA3)
  static let muted = UIColor(ugcARGB: 0xFF9A_A58A)
  static let dim = UIColor(ugcARGB: 0xFF8F_9A80)
  static let faint = UIColor(ugcARGB: 0xFF6F_7A62)
  static let placeholder = UIColor(ugcARGB: 0xFF7F_8A70)
  static let field = UIColor(ugcARGB: 0xFF14_1A10)
  static let line = UIColor(ugcARGB: 0xFF27_3021)
  static let lineFilled = UIColor(ugcARGB: 0xFF3E_4A33)
  static let accent = UIColor(ugcARGB: 0xFFBF_D957)
  static let onAccent = UIColor(ugcARGB: 0xFF0E_1309)
  static let pop = UIColor(ugcARGB: 0xFFFF_5FA2)
  static let error = UIColor(ugcARGB: 0xFFF2_A65A)
  static let pillText = UIColor(ugcARGB: 0xFFC9_D2B8)
  static let toastBackground = UIColor(ugcARGB: 0xEB1B_2316)
  static let toastBorder = UIColor(ugcARGB: 0xFF2A_3423)
}

extension UIColor {
  /// A colour from an Android `#AARRGGBB` value.
  convenience init(ugcARGB argb: UInt32) {
    self.init(
      red: CGFloat((argb >> 16) & 0xFF) / 255,
      green: CGFloat((argb >> 8) & 0xFF) / 255,
      blue: CGFloat(argb & 0xFF) / 255,
      alpha: CGFloat((argb >> 24) & 0xFF) / 255
    )
  }
}

// MARK: - Fonts

/// Android's `browser_express_ugc_display_*` (Space Grotesk) and `browser_express_ugc_text_*`
/// (Inter), both variable fonts at a CSS weight. Space Grotesk ships as the data asset
/// `ugc-signup-space-grotesk` (the Android app's own file); Inter is the app's bundled
/// `Inter-Variable.ttf`. Either falls back to the system font if it can't be loaded.
@MainActor
enum UgcSignupFonts {
  private static let wghtAxis = 0x7767_6874  // 'wght'
  private static var cache: [String: UIFont] = [:]
  private static var registered = false

  /// Space Grotesk at `weight` (600 or 700 on Android).
  static func display(_ size: CGFloat, _ weight: CGFloat) -> UIFont {
    font(family: "Space Grotesk", size: size, weight: weight)
  }

  /// Inter at `weight` (400, 500 or 600 on Android).
  static func text(_ size: CGFloat, _ weight: CGFloat) -> UIFont {
    font(family: "Inter", size: size, weight: weight)
  }

  private static func font(family: String, size: CGFloat, weight: CGFloat) -> UIFont {
    let key = "\(family)|\(size)|\(weight)"
    if let cached = cache[key] { return cached }
    registerFonts()
    let descriptor = UIFontDescriptor(fontAttributes: [
      .family: family,
      UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [
        wghtAxis: weight
      ],
    ])
    var font = UIFont(descriptor: descriptor, size: size)
    if font.familyName != family {
      font = .systemFont(ofSize: size, weight: systemWeight(weight))
    }
    cache[key] = font
    return font
  }

  private static func registerFonts() {
    guard !registered else { return }
    registered = true
    let families = Set(UIFont.familyNames)
    if !families.contains("Inter"),
      let url = Bundle.module.url(forResource: "Inter-Variable", withExtension: "ttf")
    {
      CTFontManagerRegisterFontURLs([url] as CFArray, .process, true, nil)
    }
    if !families.contains("Space Grotesk") {
      guard let asset = NSDataAsset(name: "ugc-signup-space-grotesk", bundle: .module),
        let provider = CGDataProvider(data: asset.data as CFData),
        let font = CGFont(provider)
      else {
        Logger.module.error("UGC sign-up: Space Grotesk not found; using the system font")
        return
      }
      var error: Unmanaged<CFError>?
      if !CTFontManagerRegisterGraphicsFont(font, &error) {
        Logger.module.error("UGC sign-up: Space Grotesk not registered")
      }
    }
  }

  private static func systemWeight(_ weight: CGFloat) -> UIFont.Weight {
    switch weight {
    case ..<450: return .regular
    case ..<550: return .medium
    case ..<650: return .semibold
    default: return .bold
    }
  }
}

// MARK: - Motion

/// A cubic-bezier easing, as Android's `PathInterpolator(x1, y1, x2, y2)` and CSS
/// `cubic-bezier()` (WebKit's UnitBezier solver).
struct UgcCubicBezier {
  private let cx: Double, bx: Double, ax: Double
  private let cy: Double, by: Double, ay: Double

  init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
    cx = 3 * x1
    bx = 3 * (x2 - x1) - cx
    ax = 1 - cx - bx
    cy = 3 * y1
    by = 3 * (y2 - y1) - cy
    ay = 1 - cy - by
  }

  /// The eased value at `x` (0 to 1).
  func callAsFunction(_ x: Double) -> Double {
    if x <= 0 { return 0 }
    if x >= 1 { return 1 }
    return sampleY(solveT(x))
  }

  private func sampleX(_ t: Double) -> Double { ((ax * t + bx) * t + cx) * t }
  private func sampleY(_ t: Double) -> Double { ((ay * t + by) * t + cy) * t }
  private func slopeX(_ t: Double) -> Double { (3 * ax * t + 2 * bx) * t + cx }

  private func solveT(_ x: Double) -> Double {
    var t = x
    for _ in 0..<8 {
      let error = sampleX(t) - x
      if abs(error) < 1e-6 { return t }
      let slope = slopeX(t)
      if abs(slope) < 1e-6 { break }
      t -= error / slope
    }
    var low = 0.0
    var high = 1.0
    t = x
    while low < high {
      let value = sampleX(t)
      if abs(value - x) < 1e-6 { return t }
      if x > value { low = t } else { high = t }
      t = (high - low) / 2 + low
      if high - low < 1e-7 { break }
    }
    return t
  }
}

/// A display link that holds its owner weakly, so a view can keep one without a cycle.
@MainActor
final class UgcDisplayLink {
  private var link: CADisplayLink?
  private let onFrame: @MainActor (CADisplayLink) -> Void

  init(onFrame: @escaping @MainActor (CADisplayLink) -> Void) {
    self.onFrame = onFrame
  }

  var isRunning: Bool { link != nil }

  func start() {
    guard link == nil else { return }
    let link = CADisplayLink(target: UgcDisplayLinkProxy(owner: self), selector: #selector(UgcDisplayLinkProxy.tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
  }

  fileprivate func tick(_ link: CADisplayLink) {
    onFrame(link)
  }
}

/// The display link's target, so the link (which retains its target) doesn't keep its owner.
private final class UgcDisplayLinkProxy: NSObject {
  weak var owner: UgcDisplayLink?

  init(owner: UgcDisplayLink) {
    self.owner = owner
  }

  @MainActor @objc func tick(_ link: CADisplayLink) {
    guard let owner else {
      link.invalidate()
      return
    }
    owner.tick(link)
  }
}

/// Animates a value frame by frame, as Android's `ValueAnimator` does, so layout that can't be
/// animated by Core Animation (a font size, a height read by the hero every frame) follows it.
@MainActor
final class UgcValueAnimator {
  private var displayLink: UgcDisplayLink?
  private var from: CGFloat = 0
  private var to: CGFloat = 0
  private var duration: CFTimeInterval = 0
  private var startTime: CFTimeInterval = 0
  private var curve = UgcCubicBezier(0, 0, 1, 1)
  private var update: ((CGFloat) -> Void)?

  func animate(
    from: CGFloat,
    to: CGFloat,
    duration: CFTimeInterval,
    curve: UgcCubicBezier,
    update: @escaping (CGFloat) -> Void
  ) {
    cancel()
    self.from = from
    self.to = to
    self.duration = duration
    self.curve = curve
    self.update = update
    startTime = CACurrentMediaTime()
    let link = UgcDisplayLink { [weak self] _ in self?.step() }
    displayLink = link
    link.start()
    update(from)
  }

  func cancel() {
    displayLink?.stop()
    displayLink = nil
    update = nil
  }

  private func step() {
    let elapsed = CACurrentMediaTime() - startTime
    let fraction = duration > 0 ? min(1, elapsed / duration) : 1
    let value = from + (to - from) * CGFloat(curve(fraction))
    update?(value)
    if fraction >= 1 { cancel() }
  }
}

// MARK: - Text

/// A label with Android's `lineHeight` (baseline to baseline) and `letterSpacing` (in ems), laid
/// out as `includeFontPadding="false"` does: the first line's ascent sits at the top, and lines
/// tighter than the font's own height overlap instead of clipping.
final class UgcLabel: UILabel {
  /// Baseline to baseline; nil keeps the font's own line height.
  var lineHeight: CGFloat? { didSet { restyle() } }
  /// Android's `letterSpacing`, in ems.
  var letterSpacing: CGFloat = 0 { didSet { restyle() } }

  private var source: NSAttributedString?
  private var topInset: CGFloat = 0
  private var isRestyling = false

  /// Plain text in the label's font and colour.
  func setText(_ text: String) {
    source = NSAttributedString(string: text)
    restyle()
  }

  /// Text with its own runs (colours, fonts); the label's font and colour fill the rest.
  func setAttributedText(_ text: NSAttributedString) {
    source = text
    restyle()
  }

  override var font: UIFont! {
    didSet { if source != nil { restyle() } }
  }

  override var textColor: UIColor! {
    didSet { if source != nil { restyle() } }
  }

  private func restyle() {
    guard !isRestyling, let source, let font else { return }
    isRestyling = true
    defer { isRestyling = false }
    let natural = font.ascender - font.descender
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.alignment = textAlignment
    topInset = 0
    if let lineHeight {
      if lineHeight >= natural {
        // Android adds the extra below each line.
        paragraph.lineSpacing = lineHeight - natural
      } else {
        // Tighter than the font: lines this tall, drawn lower by the ascent they lose.
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        topInset = natural - lineHeight
      }
    }
    let styled = NSMutableAttributedString(
      string: source.string,
      attributes: [
        .font: font,
        .foregroundColor: textColor ?? .label,
        .paragraphStyle: paragraph,
        .kern: letterSpacing * font.pointSize,
      ]
    )
    source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attributes, range, _ in
      styled.addAttributes(attributes, range: range)
      if let runFont = attributes[.font] as? UIFont {
        styled.addAttribute(.kern, value: letterSpacing * runFont.pointSize, range: range)
      }
    }
    super.attributedText = styled
    invalidateIntrinsicContentSize()
    setNeedsDisplay()
  }

  override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
    let insets = UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
    let rect = super.textRect(forBounds: bounds.inset(by: insets), limitedToNumberOfLines: numberOfLines)
    return rect.inset(by: UIEdgeInsets(top: -topInset, left: 0, bottom: 0, right: 0))
  }

  override func drawText(in rect: CGRect) {
    super.drawText(in: rect.inset(by: UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)))
  }
}

extension CGFloat {
  /// `from` at 0, `to` at 1.
  static func ugcLerp(_ from: CGFloat, _ to: CGFloat, _ fraction: CGFloat) -> CGFloat {
    from + (to - from) * fraction
  }
}
