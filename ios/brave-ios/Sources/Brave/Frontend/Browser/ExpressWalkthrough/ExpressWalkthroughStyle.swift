// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UIKit

/// The walkthrough's colours (Android's `browser_express_walkthrough_*` colours). The cards are
/// dark in both themes; only the dimming and the cards' edge follow the app's theme.
enum ExpressWalkthroughColors {
  static let ink = Color(expressARGB: 0xFF15_1A18)
  static let warmWhite = Color(expressARGB: 0xFFFA_F9F2)
  static let wasabi = Color(expressARGB: 0xFFC4_F032)
  static let heroInner = Color(expressARGB: 0xFF1B_211E)
  static let text78 = Color(expressARGB: 0xC7FA_F9F2)
  static let text72 = Color(expressARGB: 0xB8FA_F9F2)
  static let text70 = Color(expressARGB: 0xB3FA_F9F2)
  static let text68 = Color(expressARGB: 0xADFA_F9F2)
  static let text66 = Color(expressARGB: 0xA8FA_F9F2)
  static let text56 = Color(expressARGB: 0x8FFA_F9F2)
  /// Wasabi at 12%, behind the bonus tip's icons.
  static let tile = Color(expressARGB: 0x1FC4_F032)
  static let toastEdge = Color(expressARGB: 0x47C4_F032)
  static let toastBackground = Color(expressARGB: 0xF015_1A18)
  static let cardEdge = Color(
    UIColor { $0.userInterfaceStyle == .dark ? argb(0x61C4_F032) : argb(0x38C4_F032) }
  )
  /// Over the Home around the spotlit target.
  static let dim = Color(
    UIColor { $0.userInterfaceStyle == .dark ? argb(0xB800_0000) : argb(0x9E0C_0D14) }
  )

  private static func argb(_ value: UInt32) -> UIColor {
    UIColor(
      red: CGFloat((value >> 16) & 0xFF) / 255,
      green: CGFloat((value >> 8) & 0xFF) / 255,
      blue: CGFloat(value & 0xFF) / 255,
      alpha: CGFloat((value >> 24) & 0xFF) / 255
    )
  }
}

// MARK: - Appearing

/// Fades in after `delay`, rising `rise` points as it comes (Android's `WalkthroughMotion.fadeIn`).
/// Reduce Motion shows it at once.
struct ExpressWalkthroughFadeIn: ViewModifier {
  var delay: Double
  var duration: Double = ExpressWalkthroughMotion.fade
  var rise: CGFloat = 0
  @State private var shown = ExpressWalkthroughMotion.reduced

  func body(content: Content) -> some View {
    content
      .opacity(shown ? 1 : 0)
      .offset(y: shown ? 0 : rise)
      .onAppear {
        guard !shown else { return }
        withAnimation(ExpressWalkthroughMotion.easeOut.animation(duration).delay(delay)) {
          shown = true
        }
      }
  }
}

/// A card arriving: it fades in and grows from 96% over 350 ms, from its top edge when it hangs
/// below its target, from its bottom edge when it rises above it.
struct ExpressWalkthroughCardIn: ViewModifier {
  var delay: Double
  var fromBottom: Bool
  @State private var shown = ExpressWalkthroughMotion.reduced

  func body(content: Content) -> some View {
    content
      .opacity(shown ? 1 : 0)
      .scaleEffect(
        shown ? 1 : ExpressWalkthroughMotion.cardStartScale,
        anchor: fromBottom ? .bottom : .top
      )
      .onAppear {
        guard !shown else { return }
        withAnimation(
          ExpressWalkthroughMotion.easeOut.animation(ExpressWalkthroughMotion.s1CardIn).delay(delay)
        ) {
          shown = true
        }
      }
  }
}

extension View {
  func expressWalkthroughFadeIn(
    delay: Double,
    duration: Double = ExpressWalkthroughMotion.fade,
    rise: CGFloat = 0
  ) -> some View {
    modifier(ExpressWalkthroughFadeIn(delay: delay, duration: duration, rise: rise))
  }

  /// Places the view's top-left corner at `point` of a top-leading container.
  func expressWalkthroughPlaced(at point: CGPoint) -> some View {
    frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .offset(x: point.x, y: point.y)
  }
}

// MARK: - The dimming

/// The whole screen in the theme's dim colour except a rounded cut-out around the target.
struct ExpressWalkthroughSpotlight: View {
  var hole: CGRect?
  var radius: CGFloat

  var body: some View {
    ExpressWalkthroughSpotlightShape(hole: hole, radius: radius)
      .fill(ExpressWalkthroughColors.dim, style: FillStyle(eoFill: true))
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

private struct ExpressWalkthroughSpotlightShape: Shape {
  var hole: CGRect?
  var radius: CGFloat

  func path(in rect: CGRect) -> Path {
    var path = Path(rect)
    if let hole {
      path.addRoundedRect(in: hole, cornerSize: CGSize(width: radius, height: radius))
    }
    return path
  }
}

// MARK: - The pulse ring

/// A 2 pt wasabi ring on the target's edge and a ripple growing out of it, 0 to 10 pt while
/// fading from .45 to 0, every 1.6 s (CSS ease-out). `acknowledgedAt` swaps the ripple for one
/// wider pulse, out to 16 pt over 500 ms: the tap was taken. Reduce Motion keeps the ring still.
struct ExpressWalkthroughPulseRing: View {
  /// The target, in the container's coordinates.
  var target: CGRect
  var radius: CGFloat
  /// The ripple's first cycle waits this long, e.g. to follow a fade-in.
  var startDelay: Double = 0
  var acknowledgedAt: Date? = nil

  static let margin: CGFloat = 16
  private static let ringWidth: CGFloat = 2
  private static let ripple: CGFloat = 10
  private static let rippleAlpha = 0.45
  private static let rippleCycle = 1.6
  private static let acknowledgeDuration = 0.5

  @State private var startedAt = Date()

  var body: some View {
    let margin = Self.margin
    TimelineView(.animation(paused: ExpressWalkthroughMotion.reduced)) { timeline in
      Canvas { context, size in
        draw(in: &context, size: size, at: timeline.date)
      }
    }
    .frame(width: target.width + 2 * margin, height: target.height + 2 * margin)
    .offset(x: target.minX - margin, y: target.minY - margin)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func draw(in context: inout GraphicsContext, size: CGSize, at date: Date) {
    let margin = Self.margin
    let inner = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
    var spread: CGFloat = 0
    var alpha = 0.0
    if !ExpressWalkthroughMotion.reduced {
      if let acknowledgedAt {
        let k = date.timeIntervalSince(acknowledgedAt) / Self.acknowledgeDuration
        if k < 1 {
          let p = ExpressWalkthroughMotion.easeOut(k)
          spread = margin * p
          alpha = Self.rippleAlpha * (1 - p)
        }
      } else {
        let elapsed = date.timeIntervalSince(startedAt) - startDelay
        if elapsed >= 0 {
          let p = ExpressWalkthroughMotion.cssEaseOut(
            elapsed.truncatingRemainder(dividingBy: Self.rippleCycle) / Self.rippleCycle
          )
          spread = Self.ripple * p
          alpha = Self.rippleAlpha * (1 - p)
        }
      }
    }
    if spread > 0, alpha > 0 {
      // CSS box-shadow 0 0 0 <spread>: a band hugging the target, its corners rounded by the
      // target's radius plus the spread.
      var band = Path()
      band.addRoundedRect(
        in: inner.insetBy(dx: -spread, dy: -spread),
        cornerSize: CGSize(width: radius + spread, height: radius + spread)
      )
      band.addRoundedRect(in: inner, cornerSize: CGSize(width: radius, height: radius))
      context.fill(
        band,
        with: .color(ExpressWalkthroughColors.wasabi.opacity(alpha)),
        style: FillStyle(eoFill: true)
      )
    }
    // CSS border-box: the 2 pt border sits inside the target's edge.
    let half = Self.ringWidth / 2
    let ringRadius = max(0, radius - half)
    let ring = Path(
      roundedRect: inner.insetBy(dx: half, dy: half),
      cornerSize: CGSize(width: ringRadius, height: ringRadius)
    )
    context.stroke(ring, with: .color(ExpressWalkthroughColors.wasabi), lineWidth: Self.ringWidth)
  }
}

// MARK: - The sweep

/// The wasabi light crossing a target once: a 120 pt band leaning 18° that slides from just off
/// its left edge to past its right between `start` and `end`, clipped to the target's rounded
/// shape. It comes in over the first 100 ms and goes over the last 150 ms. None with Reduce Motion.
struct ExpressWalkthroughSweep: View {
  var target: CGRect
  var radius: CGFloat
  /// The band's strongest alpha.
  var bandAlpha: Double
  var start: Double
  var end: Double

  private static let band: CGFloat = 120
  private static let skew = CGFloat(tan(-18 * Double.pi / 180))

  @State private var startedAt = Date()
  @State private var finished = ExpressWalkthroughMotion.reduced

  var body: some View {
    Group {
      if !finished {
        TimelineView(.animation) { timeline in
          Canvas { context, size in
            draw(in: &context, size: size, at: timeline.date)
          }
        }
        .task {
          try? await Task.sleep(nanoseconds: UInt64((end + 0.05) * 1_000_000_000))
          finished = true
        }
      }
    }
    .frame(width: target.width, height: target.height)
    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    .offset(x: target.minX, y: target.minY)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func draw(in context: inout GraphicsContext, size: CGSize, at date: Date) {
    let duration = end - start
    let elapsed = date.timeIntervalSince(startedAt) - start
    guard elapsed >= 0, elapsed <= duration else { return }
    let band = Self.band
    let x = -band + (size.width + band * 1.2) * ExpressWalkthroughMotion.easeInOut(elapsed / duration)
    let alpha: Double
    if elapsed < 0.1 {
      alpha = elapsed / 0.1
    } else if elapsed > duration - 0.15 {
      alpha = max(0, (duration - elapsed) / 0.15)
    } else {
      alpha = 1
    }
    let peak = ExpressWalkthroughColors.wasabi.opacity(bandAlpha)
    let clear = ExpressWalkthroughColors.wasabi.opacity(0)
    var layer = context
    layer.opacity = alpha
    let center = CGPoint(x: x + band / 2, y: size.height / 2)
    layer.translateBy(x: center.x, y: center.y)
    layer.concatenate(CGAffineTransform(a: 1, b: 0, c: Self.skew, d: 1, tx: 0, ty: 0))
    layer.translateBy(x: -center.x, y: -center.y)
    // Tall enough that the leaning band still covers the target top to bottom.
    let rect = CGRect(x: x, y: -size.height, width: band, height: size.height * 3)
    layer.fill(
      Path(rect),
      with: .linearGradient(
        Gradient(colors: [clear, peak, clear]),
        startPoint: CGPoint(x: rect.minX, y: 0),
        endPoint: CGPoint(x: rect.maxX, y: 0)
      )
    )
  }
}

// MARK: - The hero outline

/// A hero card's edge: a 1 pt wasabi outline whose bright arc travels around it, a conic
/// gradient turning once every 3.6 s, over a 15% wasabi base. The content sits 1 pt inside and
/// brings its own background. `glow` adds the hero tile's wasabi glow. Still with Reduce Motion.
struct ExpressWalkthroughHeroOutline<Content: View>: View {
  var radius: CGFloat
  var glow: CGFloat = 0
  @ViewBuilder var content: Content

  private static var turn: Double { 3.6 }

  @State private var startedAt = Date()

  var body: some View {
    content
      .padding(1)
      .background {
        ZStack {
          ExpressWalkthroughColors.wasabi.opacity(0.15)
          GeometryReader { proxy in
            let side = hypot(proxy.size.width, proxy.size.height)
            TimelineView(.animation(paused: ExpressWalkthroughMotion.reduced)) { timeline in
              let turns = timeline.date.timeIntervalSince(startedAt) / Self.turn
              AngularGradient(
                stops: [
                  .init(color: ExpressWalkthroughColors.wasabi.opacity(0), location: 0),
                  .init(color: ExpressWalkthroughColors.wasabi, location: 50 / 360),
                  .init(color: ExpressWalkthroughColors.wasabi.opacity(0), location: 110 / 360),
                  .init(color: ExpressWalkthroughColors.wasabi.opacity(0), location: 1),
                ],
                center: .center
              )
              .frame(width: side, height: side)
              .rotationEffect(
                .degrees(ExpressWalkthroughMotion.reduced ? 0 : turns.truncatingRemainder(dividingBy: 1) * 360)
              )
              .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .background {
          if glow > 0 {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
              .fill(ExpressWalkthroughColors.ink)
              .shadow(color: ExpressWalkthroughColors.wasabi.opacity(0.2), radius: glow / 2)
          }
        }
      }
  }
}

// MARK: - Cards

/// The cards' frame: ink with the theme's wasabi edge, its shadow, a hero card's wasabi glow,
/// and the caret poking out of its top edge toward what it is about.
struct ExpressWalkthroughCardChrome: ViewModifier {
  enum Shadow {
    /// Prompt cards: 0 14 36 rgba(0,0,0,.35).
    case prompt
    /// The small cards (step 4's label, the toast): 0 8 24 rgba(0,0,0,.25).
    case light
  }

  var radius: CGFloat = 16
  var shadow: Shadow = .prompt
  /// Hero cards add 0 0 26 rgba(196,240,50,.2).
  var heroGlow = false
  /// Plain cards draw their own ink and edge; a hero card's outline brings its own.
  var drawsBackground = true
  var background: Color = ExpressWalkthroughColors.ink
  var edge: Color = ExpressWalkthroughColors.cardEdge
  /// The caret's tip, from the card's left edge; nil for none.
  var caretX: CGFloat?

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return
      content
      .background {
        if drawsBackground {
          shape.fill(background).overlay(shape.strokeBorder(edge, lineWidth: 1))
        }
      }
      .overlay(alignment: .topLeading) {
        if let caretX {
          // A 10 pt square turned 45°, poking 7 pt out of the card's top.
          Rectangle()
            .fill(background)
            .frame(width: 10, height: 10)
            .rotationEffect(.degrees(45))
            .offset(x: caretX - 5, y: -5)
            .accessibilityHidden(true)
        }
      }
      .background {
        ZStack {
          if heroGlow {
            shape.fill(ExpressWalkthroughColors.ink)
              .shadow(color: ExpressWalkthroughColors.wasabi.opacity(0.2), radius: 13)
          }
          switch shadow {
          case .prompt:
            shape.fill(ExpressWalkthroughColors.ink)
              .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 14)
          case .light:
            shape.fill(ExpressWalkthroughColors.ink)
              .shadow(color: .black.opacity(0.25), radius: 12, x: 0, y: 8)
          }
        }
      }
  }
}

extension View {
  func expressWalkthroughCard(
    radius: CGFloat = 16,
    shadow: ExpressWalkthroughCardChrome.Shadow = .prompt,
    heroGlow: Bool = false,
    drawsBackground: Bool = true,
    caretX: CGFloat? = nil
  ) -> some View {
    modifier(
      ExpressWalkthroughCardChrome(
        radius: radius,
        shadow: shadow,
        heroGlow: heroGlow,
        drawsBackground: drawsBackground,
        caretX: caretX
      )
    )
  }
}

/// The wasabi pill a card leads with ("Reveal it", "Dive in"): 32 pt tall in a 44 pt target,
/// with the chevron.
struct ExpressWalkthroughPrimaryButton: View {
  var title: String
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Text(title)
          .font(.system(size: 13, weight: .medium))
          .foregroundColor(ExpressWalkthroughColors.ink)
        ExpressWalkthroughIcon.Chevron()
          .stroke(
            ExpressWalkthroughColors.ink,
            style: StrokeStyle(lineWidth: 2.4 * 14 / 24, lineCap: .round, lineJoin: .round)
          )
          .frame(width: 14, height: 14)
      }
      .padding(.leading, 16)
      .padding(.trailing, 12)
      .frame(height: 32)
      .background(Capsule().fill(ExpressWalkthroughColors.wasabi))
      .frame(height: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// A card's quiet text button ("Skip", "Pick another post", "Got it").
struct ExpressWalkthroughTextButton: View {
  var title: String
  var color: Color
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(color)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// The 10.5 pt wasabi capitals over a card's lines ("A NEW CONTENT FORMAT").
struct ExpressWalkthroughEyebrow: View {
  var text: String

  var body: some View {
    Text(text)
      .font(.system(size: 10.5, weight: .medium))
      .tracking(10.5 * 0.12)
      .foregroundColor(ExpressWalkthroughColors.wasabi)
      .lineLimit(1)
  }
}

// MARK: - Touch points

/// A soft white touch point: the 44 pt dot of steps 2 and 3 (55% white) or the 36 pt ghost
/// finger of step 4 and the viewer's hint (70% white), with a 1.5 pt white ring and a shadow.
struct ExpressWalkthroughTouchDot: View {
  var size: CGFloat
  var fill: Double

  var body: some View {
    Circle()
      .fill(Color.white.opacity(fill))
      .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5))
      .frame(width: size, height: size)
      .shadow(color: .black.opacity(0.25), radius: 4, x: 0, y: 3)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// The ghost finger's trail: 4 pt wide, fading from 55% white at the top to nothing.
struct ExpressWalkthroughFingerTrail: View {
  var height: CGFloat = 120

  var body: some View {
    RoundedRectangle(cornerRadius: 2)
      .fill(
        LinearGradient(
          colors: [Color.white.opacity(140.0 / 255), Color.white.opacity(0)],
          startPoint: .top,
          endPoint: .bottom
        )
      )
      .frame(width: 4, height: height)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// The ghost finger swiping up from `fingerBottom` (centred across `width`), its trail growing
/// behind it, as the nudge places them.
struct ExpressWalkthroughSwipeFinger: View {
  @ObservedObject var nudge: ExpressWalkthroughNudge
  var width: CGFloat
  var fingerBottom: CGFloat

  var body: some View {
    let finger = nudge.finger
    let size: CGFloat = 36
    let x = (width - size) / 2
    ZStack(alignment: .topLeading) {
      ExpressWalkthroughFingerTrail()
        .scaleEffect(x: 1, y: finger.trailScale, anchor: .bottom)
        .opacity(finger.trailAlpha)
        .offset(x: x + (size - 4) / 2, y: fingerBottom - 18 - 120)
      ExpressWalkthroughTouchDot(size: size, fill: 0.7)
        .scaleEffect(finger.scale)
        .opacity(finger.alpha)
        .offset(x: x, y: fingerBottom - size + finger.dy)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

// MARK: - Word reveal

/// A title whose words appear one after another, each fading in and rising 8 pt, 90 ms apart
/// (Android's `WordRevealLayout`). Screen readers hear it whole.
struct ExpressWalkthroughWordReveal: View {
  var text: String
  var size: CGFloat
  var tracking: CGFloat
  var lineHeight: CGFloat
  var start: Double

  @State private var shown = ExpressWalkthroughMotion.reduced

  private var words: [String] {
    text.split(separator: " ").map(String.init)
  }

  var body: some View {
    let words = self.words
    ExpressWalkthroughFlowLayout(
      spacing: size * 0.27,
      lineSpacing: max(0, lineHeight - size * 1.19)
    ) {
      ForEach(Array(words.enumerated()), id: \.offset) { index, word in
        Text(word)
          .font(.system(size: size, weight: .medium))
          .tracking(size * tracking)
          .foregroundColor(ExpressWalkthroughColors.warmWhite)
          .fixedSize()
          .opacity(shown ? 1 : 0)
          .offset(y: shown ? 0 : ExpressWalkthroughMotion.rise)
          .animation(
            ExpressWalkthroughMotion.easeOut.animation(ExpressWalkthroughMotion.word)
              .delay(start + Double(index) * ExpressWalkthroughMotion.wordStagger),
            value: shown
          )
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onAppear { shown = true }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(text)
    .accessibilityAddTraits(.isHeader)
  }
}

/// Words left to right, wrapping onto new lines.
struct ExpressWalkthroughFlowLayout: Layout {
  var spacing: CGFloat
  var lineSpacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let width = rows.map(\.width).max() ?? 0
    let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, rows.count - 1))
    return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    let rows = arrange(width: bounds.width, subviews: subviews)
    var y = bounds.minY
    for row in rows {
      var x = bounds.minX
      for index in row.indices {
        let size = subviews[index].sizeThatFits(.unspecified)
        subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
        x += size.width + spacing
      }
      y += row.height + lineSpacing
    }
  }

  private struct Row {
    var indices: [Int] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
    var rows: [Row] = []
    var row = Row()
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(.unspecified)
      let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
      if !row.indices.isEmpty, needed > width {
        rows.append(row)
        row = Row()
      }
      row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
      row.height = max(row.height, size.height)
      row.indices.append(index)
    }
    if !row.indices.isEmpty { rows.append(row) }
    return rows
  }
}

// MARK: - Icons

/// The walkthrough's icons, drawn from Android's vector drawables (24-unit viewports).
enum ExpressWalkthroughIcon {
  /// `M9,6l6,6l-6,6`, stroked.
  struct Chevron: Shape {
    func path(in rect: CGRect) -> Path {
      var path = Path()
      path.move(to: CGPoint(x: 9, y: 6))
      path.addLine(to: CGPoint(x: 15, y: 12))
      path.addLine(to: CGPoint(x: 9, y: 18))
      return path.applying(ExpressWalkthroughIcon.scale(to: rect))
    }
  }

  /// `M5,12.5l4.5,4.5L19,7.5`, stroked.
  struct Tick: Shape {
    func path(in rect: CGRect) -> Path {
      var path = Path()
      path.move(to: CGPoint(x: 5, y: 12.5))
      path.addLine(to: CGPoint(x: 9.5, y: 17))
      path.addLine(to: CGPoint(x: 19, y: 7.5))
      return path.applying(ExpressWalkthroughIcon.scale(to: rect))
    }
  }

  /// A speech bubble with its tail at the bottom left, stroked.
  struct Comment: Shape {
    func path(in rect: CGRect) -> Path {
      // The circle of radius 8 about (13, 12) from (21, 12) round to the tail and back.
      var path = Path()
      let center = CGPoint(x: 13, y: 12)
      path.addArc(
        center: center,
        radius: 8,
        startAngle: .degrees(0),
        endAngle: .degrees(117),
        clockwise: false
      )
      path.addLine(to: CGPoint(x: 4, y: 20))
      path.addLine(to: CGPoint(x: 5, y: 15.4))
      path.addArc(
        center: center,
        radius: 8,
        startAngle: .degrees(155),
        endAngle: .degrees(360),
        clockwise: false
      )
      path.closeSubpath()
      return path.applying(ExpressWalkthroughIcon.scale(to: rect))
    }
  }

  /// A phone with a play button and motion lines (`ic_browser_express_walkthrough_reels`).
  struct Reels: View {
    var body: some View {
      Canvas { context, size in
        let transform = ExpressWalkthroughIcon.scale(to: CGRect(origin: .zero, size: size))
        let phone = Path(
          roundedRect: CGRect(x: 6.5, y: 1.5, width: 11, height: 21),
          cornerSize: CGSize(width: 2.6, height: 2.6)
        )
        context.fill(phone.applying(transform), with: .color(ExpressWalkthroughColors.ink))
        var play = Path()
        play.move(to: CGPoint(x: 10.6, y: 9))
        play.addLine(to: CGPoint(x: 10.6, y: 15))
        play.addLine(to: CGPoint(x: 15.4, y: 12))
        play.closeSubpath()
        context.fill(play.applying(transform), with: .color(ExpressWalkthroughColors.wasabi))
        var lines = Path()
        lines.move(to: CGPoint(x: 4, y: 5))
        lines.addLine(to: CGPoint(x: 4, y: 19))
        lines.move(to: CGPoint(x: 20, y: 5))
        lines.addLine(to: CGPoint(x: 20, y: 19))
        context.stroke(
          lines.applying(transform),
          with: .color(ExpressWalkthroughColors.ink),
          style: StrokeStyle(lineWidth: 1.8 * transform.a, lineCap: .round)
        )
        var outer = Path()
        outer.move(to: CGPoint(x: 1.4, y: 8))
        outer.addLine(to: CGPoint(x: 1.4, y: 16))
        outer.move(to: CGPoint(x: 22.6, y: 8))
        outer.addLine(to: CGPoint(x: 22.6, y: 16))
        context.stroke(
          outer.applying(transform),
          with: .color(ExpressWalkthroughColors.ink.opacity(0.5)),
          style: StrokeStyle(lineWidth: 1.6 * transform.a, lineCap: .round)
        )
      }
      .accessibilityHidden(true)
    }
  }

  /// A person with sound waves either side (`ic_browser_express_walkthrough_reactions`).
  struct Reactions: View {
    var body: some View {
      Canvas { context, size in
        let transform = ExpressWalkthroughIcon.scale(to: CGRect(origin: .zero, size: size))
        var figure = Path(ellipseIn: CGRect(x: 8.4, y: 6.4, width: 7.2, height: 7.2))
        figure.move(to: CGPoint(x: 5.5, y: 22))
        figure.addCurve(
          to: CGPoint(x: 12, y: 16),
          control1: CGPoint(x: 5.5, y: 18.4),
          control2: CGPoint(x: 8.4, y: 16)
        )
        figure.addCurve(
          to: CGPoint(x: 18.5, y: 22),
          control1: CGPoint(x: 15.6, y: 16),
          control2: CGPoint(x: 18.5, y: 18.4)
        )
        figure.closeSubpath()
        context.fill(figure.applying(transform), with: .color(ExpressWalkthroughColors.ink))
        // The arcs, as quadratics through the same ends and bulge.
        var waves = Path()
        for (x, control, top, bottom) in [
          (6.6, 4.5, 6.8, 13.2), (4.1, 0.6, 4.8, 15.2), (17.4, 19.5, 6.8, 13.2),
          (19.9, 23.4, 4.8, 15.2),
        ] {
          waves.move(to: CGPoint(x: x, y: top))
          waves.addQuadCurve(to: CGPoint(x: x, y: bottom), control: CGPoint(x: control, y: 10))
        }
        context.stroke(
          waves.applying(transform),
          with: .color(ExpressWalkthroughColors.ink),
          style: StrokeStyle(lineWidth: 1.6 * transform.a, lineCap: .round)
        )
      }
      .accessibilityHidden(true)
    }
  }

  /// Maps the 24-unit viewport onto `rect`.
  fileprivate static func scale(to rect: CGRect) -> CGAffineTransform {
    CGAffineTransform(translationX: rect.minX, y: rect.minY)
      .scaledBy(x: rect.width / 24, y: rect.height / 24)
  }
}
