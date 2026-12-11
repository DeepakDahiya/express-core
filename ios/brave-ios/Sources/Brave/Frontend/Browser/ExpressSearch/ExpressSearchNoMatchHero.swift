// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Combine
import ExpressCore
import SwiftUI
import UIKit

/// Cases 3 and 4 (Android's `NoMatchHero`; spec/05 "partial", spec/06 "nothing"): one ink card
/// (radius 20) with a radial glow from its top-right, the grey eyebrow ("NOTHING EXACT YET", or
/// "0 UGC RESULTS" with the 0 bumping), the quoted search in white, and the reader's face, "Be
/// the first" and "Start conversation" along its bottom. Case 3 glows in the top post's tint,
/// underlines the matched words in wasabi and lets curious emojis rise on a 7 s cycle; case 4
/// glows grey, holds an empty speech bubble with a forever-blinking cursor, a ghost peeking over
/// it, and bumps the pill once. The whole card is the one button: Start conversation.
///
/// Every timed part runs off one clock from arrival, as the reference does; with reduced motion
/// the card crossfades in at its final state and nothing loops.
@MainActor
final class ExpressSearchNoMatchModel: ObservableObject, ExpressSearchResultsCase {
  /// After this the one-shot arrival is over; only the loops still move.
  static let arrivalMs: Double = 1700
  static let cardTall: CGFloat = 160
  static let cardShort: CGFloat = 136
  static let titleRightInset: CGFloat = 96

  private(set) weak var page: ExpressSearchResultsModel?
  let answer: ExpressSearchUGC
  let query: String
  /// Case 3; otherwise case 4.
  let isPartial: Bool
  let motion = ExpressSearchPageMotion.isOn
  /// Case 3's underlines in the quoted title (UTF-16).
  let underlines: [NSRange]

  @Published private(set) var arrivedAt: Date?
  /// The page is on screen and uncovered: the loops run.
  @Published private(set) var isActive = true
  /// Reduced motion: the card crossfades in.
  @Published private(set) var reducedShown = false

  private var released = false
  private var watching: AnyCancellable?

  init(page: ExpressSearchResultsModel, answer: ExpressSearchUGC) {
    self.page = page
    self.answer = answer
    query = page.query
    isPartial = answer.searchCase == .partial
    let quoted = ExpressSearchStyle.quoted(page.query) as NSString
    if answer.searchCase == .partial {
      // The spans are in the bare search; the title opens with a quote.
      underlines = page.queryMatches.compactMap { span in
        let start = span.location + 1
        let end = min(span.location + span.length + 1, quoted.length - 1)
        guard start >= 1, start < end else { return nil }
        return NSRange(location: start, length: end - start)
      }
    } else {
      underlines = []
    }
    watching = page.$isCovered.combineLatest(page.$isVisible)
      .sink { [weak self] covered, visible in
        MainActor.assumeIsolated { self?.isActive = visible && !covered }
      }
  }

  /// Milliseconds since arrival: 0 before it; reduced motion sits at the end of the arrival.
  func elapsed(at date: Date) -> Double {
    guard motion else { return Self.arrivalMs }
    guard let arrivedAt else { return 0 }
    return max(0, date.timeIntervalSince(arrivedAt) * 1000)
  }

  var quoted: String { ExpressSearchStyle.quoted(query) }

  var eyebrowText: String { isPartial ? "Nothing exact yet" : "0 UGC results" }

  func arrive() {
    guard !released, arrivedAt == nil else { return }
    arrivedAt = Date()
    guard motion else {
      withAnimation(.easeInOut(duration: ExpressSearchPageMotion.reduced)) { reducedShown = true }
      page?.sheetArrive(after: 0)
      return
    }
    // Posts rise together, staggered 110, 520 ease-out over 36 (spec/05 "Arrival 4").
    page?.sheetArrive(after: 0.52)
  }

  func release() {
    released = true
    watching = nil
    isActive = false
  }

  /// The card (and its pill): the composer for this search.
  func startConversation() {
    guard let page, !page.isClosing else { return }
    page.startConversation()
  }
}

// MARK: - View

struct ExpressSearchNoMatchHero: View {
  @ObservedObject var model: ExpressSearchNoMatchModel
  let width: CGFloat

  @ObservedObject private var profile = ExpressProfileModel.shared

  /// Case 3's curious emojis: emoji, size, right offset, sideways drift, delay (ms).
  private static let bursts: [(emoji: String, size: CGFloat, right: CGFloat, dx: CGFloat, delay: Double)] = [
    ("🤔", 24, 0, -12, 1200),
    ("👀", 22, 96, 14, 1800),
    ("🧐", 22, 48, -6, 2400),
    ("🤷", 22, 70, 10, 3000),
  ]
  private static let burstCycle: Double = 7000
  private static let burstEase = ExpressSearchPageCurve(0.25, 0.7, 0.35, 1)

  private var cardWidth: CGFloat { max(1, width - 24) }

  private var titleWidth: CGFloat {
    max(1, cardWidth - 16 - ExpressSearchNoMatchModel.titleRightInset)
  }

  /// 160 for case 3; case 4 is 136 for a one-line title and 160 when it wraps.
  private var cardHeight: CGFloat {
    if model.isPartial { return ExpressSearchNoMatchModel.cardTall }
    let lines = ExpressSearchPageTitleLayout.lineCount(model.quoted, width: titleWidth)
    return lines > 1 ? ExpressSearchNoMatchModel.cardTall : ExpressSearchNoMatchModel.cardShort
  }

  var body: some View {
    let paused = !model.motion || model.arrivedAt == nil || !model.isActive
    TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
      let e = model.elapsed(at: paused ? Date() : context.date)
      card(e)
        .padding(EdgeInsets(top: 14, leading: 12, bottom: 44, trailing: 12))
        .frame(width: width, alignment: .leading)
        .background(ExpressSearchStyle.ink)
    }
  }

  // MARK: Card

  private func card(_ e: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    // The one-shot parts hold their last frame once the arrival is over.
    let a = min(e, ExpressSearchNoMatchModel.arrivalMs + 100)
    let alpha = model.motion ? m.cl((a - 60) / 240) : (model.reducedShown ? 1 : 0)
    let rise = model.motion ? (1 - m.eo((a - 60) / 380)) * 14 : 0
    return Button {
      model.startConversation()
    } label: {
      ZStack(alignment: .topLeading) {
        ExpressSearchNoMatchCover(
          inner: model.isPartial
            ? ExpressSearchStyle.clampTint(model.answer.topTint)
            : Color(red: 92 / 255, green: 104 / 255, blue: 112 / 255).opacity(0.85),
          mid: model.isPartial
            ? ExpressSearchStyle.clampTint(model.answer.topTint).opacity(0.6)
            : Color(red: 62 / 255, green: 72 / 255, blue: 78 / 255).opacity(0.45)
        )
        if model.isPartial {
          if model.motion {
            ForEach(Array(Self.bursts.enumerated()), id: \.offset) { _, spec in
              burst(spec, e: e)
            }
          }
        } else {
          bubble(e)
        }
        eyebrow(a)
          .padding(.leading, 16)
          .padding(.top, 14)
        ExpressSearchPageTitle(
          text: model.quoted,
          onCard: true,
          underlines: model.underlines,
          underlineProgress: CGFloat(m.cl((a - 800) / 300)),
          isAccessible: false
        )
        .frame(width: titleWidth, alignment: .leading)
        .padding(.leading, 16)
        .padding(.top, 36)
        if model.isPartial, model.motion {
          scan(a)
        }
        bottomRow(a)
      }
      .frame(width: cardWidth, height: cardHeight)
      .clipShape(RoundedRectangle(cornerRadius: 20))
      .contentShape(RoundedRectangle(cornerRadius: 20))
    }
    .buttonStyle(ExpressSearchPagePressStyle())
    .opacity(alpha)
    .offset(y: rise)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      "\(model.eyebrowText). \(model.quoted). Start a conversation about \(model.quoted)"
    )
    .accessibilityAddTraits(.isButton)
  }

  /// The grey glyph (shaking ±22°, decaying, 260–820) and the label; case 4's 0 bumps.
  private func eyebrow(_ a: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    let shake = m.cl((a - 260) / 560)
    let rotation = -22 * sin(2 * .pi * shake) * (1 - shake)
    let bump = 1 + 0.35 * sin(.pi * m.cl((a - 420) / 320))
    return HStack(spacing: 0) {
      ExpressSearchPageGlyph(size: 12, color: ExpressSearchStyle.greyEyebrow, svgStroke: 3)
        .rotationEffect(.degrees(rotation))
      if model.isPartial {
        ExpressSearchPageEyebrowText(text: "Nothing exact yet", color: ExpressSearchStyle.greyEyebrow)
          .padding(.leading, 6)
      } else {
        Text("0")
          .font(ExpressSearchPageFonts.tabular(11.5, 600))
          .tracking(11.5 * 0.08)
          .foregroundColor(ExpressSearchStyle.greyEyebrow)
          .scaleEffect(bump)
          .padding(.leading, 6)
        ExpressSearchPageEyebrowText(text: " UGC results", color: ExpressSearchStyle.greyEyebrow)
      }
    }
    .opacity(m.cl(a / 220))
  }

  /// Case 3: a soft wasabi band (150 × 64 at top 30) scanning once across the title while the
  /// glyph shakes, screened so it brightens rather than tints.
  private func scan(_ a: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    let shake = m.cl((a - 260) / 560)
    return LinearGradient(
      stops: [
        .init(color: ExpressSearchStyle.wasabi.opacity(0), location: 0),
        .init(color: ExpressSearchStyle.wasabi.opacity(0.42), location: 0.5),
        .init(color: ExpressSearchStyle.wasabi.opacity(0), location: 1),
      ],
      startPoint: .leading,
      endPoint: .trailing
    )
    .frame(width: 150, height: 64)
    .opacity(sin(.pi * shake))
    .offset(x: -120 + 360 * shake, y: 30)
    .blendMode(.screen)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// One curious emoji: on a 7 s cycle after its delay it appears at .7, rises 58 with a
  /// sideways drift and fades out by 30% of the cycle, then rests.
  @ViewBuilder
  private func burst(
    _ spec: (emoji: String, size: CGFloat, right: CGFloat, dx: CGFloat, delay: Double),
    e: Double
  ) -> some View {
    let local = e - spec.delay
    let f = local < 0 ? 1 : local.truncatingRemainder(dividingBy: Self.burstCycle) / Self.burstCycle
    if f < 0.30 {
      let ease = Self.burstEase
      let move = ease(f / 0.30)
      let alpha: Double =
        f < 0.04
        ? ease(f / 0.04)
        : f < 0.24 ? 1 - 0.15 * ease((f - 0.04) / 0.20) : 0.85 * (1 - ease((f - 0.24) / 0.06))
      Text(spec.emoji)
        .font(.system(size: spec.size))
        .shadow(color: .black.opacity(0.3), radius: 2, x: 0, y: 2)
        .fixedSize()
        .scaleEffect(0.7 + 0.3 * move)
        .offset(x: spec.dx * move, y: -58 * move)
        .opacity(alpha)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 22 + spec.right)
        .padding(.bottom, 58)
        .accessibilityHidden(true)
    }
  }

  /// Case 4's empty speech bubble (entering at 0.9 s), the cursor inside blinking forever, and
  /// the ghost peeking over its top-right edge from 1.6 s, bobbing on a 4.5 s loop.
  private func bubble(_ e: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    let a = min(e, ExpressSearchNoMatchModel.arrivalMs + 100)
    let enter = ExpressSearchPageMotion.easeOut(m.cl((a - 900) / 500))
    let cursorShown = !model.motion || e < 1400 || (e - 1400).truncatingRemainder(dividingBy: 1600) < 1120
    var ghostAlpha = 0.0
    var ghostY = 0.0
    var ghostTurn = 0.0
    if !model.motion {
      ghostAlpha = 0.88
    } else if e >= 1600 {
      ghostAlpha = 0.88 * ExpressSearchPageMotion.cssEase(m.cl((e - 1600) / 1000))
      let f = (e - 1600).truncatingRemainder(dividingBy: 4500) / 4500
      // 0 at rest (down 4, +6°), 1 up (−3, −4°).
      let toward: Double
      if f < 0.45 {
        toward = ExpressSearchPageMotion.cssEaseInOut(f / 0.45)
      } else if f < 0.60 {
        toward = 1
      } else {
        toward = 1 - ExpressSearchPageMotion.cssEaseInOut((f - 0.60) / 0.40)
      }
      ghostY = 4 - 7 * toward
      ghostTurn = 6 - 10 * toward
    }
    return ZStack(alignment: .topTrailing) {
      // The ghost goes first: the bubble covers all but its head.
      Text("👻")
        .font(.system(size: 22))
        .fixedSize()
        .rotationEffect(.degrees(ghostTurn))
        .offset(y: ghostY)
        .opacity(ghostAlpha)
        .padding(.trailing, 24)
        .padding(.top, 6)
      ExpressSearchNoMatchBubble()
        .frame(width: 80, height: 54 + 12, alignment: .top)
        .overlay(alignment: .topLeading) {
          RoundedRectangle(cornerRadius: 1.5)
            .fill(ExpressSearchStyle.wasabi)
            .frame(width: 3, height: 24)
            .opacity(cursorShown ? 1 : 0)
            .padding(.leading, 20)
            .padding(.top, 15)
        }
        .scaleEffect(0.92 + 0.08 * enter, anchor: UnitPoint(x: 0.5, y: 54.0 / 66 / 2))
        .offset(y: (1 - enter) * 6)
        .opacity(enter)
        .padding(.trailing, 16)
        .padding(.top, 18)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  /// The reader's face, "Be the first" and the pill (case 4: one bump with a ring and glow).
  private func bottomRow(_ a: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    let p = m.cl((a - 900) / 700)
    let b = sin(.pi * m.cl((a - 900) / 260))
    let on = !model.isPartial && model.motion && a >= 900
    let ring = 10 * m.eo(p)
    let ringAlpha = on ? 0.4 * (1 - p) : 0
    let glow = 18 * (1 - p)
    let glowAlpha = on ? 0.35 * (1 - p) : 0
    let scale = !model.isPartial && model.motion ? 1 + 0.06 * b : 1
    return VStack(spacing: 0) {
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        ExpressSearchPageFace(url: profile.avatarURL, size: 28, ring: true)
        Text("Be the first")
          .font(ExpressSearchStyle.inter(13, 600))
          .foregroundColor(ExpressSearchStyle.warmWhite)
          .lineLimit(1)
          .truncationMode(.tail)
          .padding(.horizontal, 10)
          .frame(maxWidth: .infinity, alignment: .leading)
        ExpressSearchPagePillLabel(label: "Start conversation")
          .background {
            ZStack {
              if glowAlpha > 0, glow > 0 {
                Capsule()
                  .fill(ExpressSearchStyle.wasabi.opacity(glowAlpha))
                  .padding(-glow / 2)
                  .blur(radius: glow / 2)
              }
              if ringAlpha > 0, ring > 0 {
                Capsule()
                  .fill(ExpressSearchStyle.wasabi.opacity(ringAlpha))
                  .padding(-ring)
              }
            }
          }
          .scaleEffect(scale)
      }
      .padding(EdgeInsets(top: 0, leading: 16, bottom: 14, trailing: 16))
    }
  }
}

// MARK: - Pieces

/// The hero card's cover: ink, a radial glow centred at (92%, 10%) (rx .8w, ry 1.25h; stops
/// inner 0 / mid .40 / clear .76), a bottom shade (clear at .45 to ink .92) and a .5 hairline.
private struct ExpressSearchNoMatchCover: View {
  let inner: Color
  let mid: Color

  var body: some View {
    Canvas { context, size in
      let rect = CGRect(origin: .zero, size: size)
      let shape = Path(roundedRect: rect, cornerRadius: 20)
      let clear = ExpressSearchStyle.ink.opacity(0)
      context.fill(shape, with: .color(ExpressSearchStyle.ink))
      var glow = context
      glow.clip(to: shape)
      let cx = 0.92 * size.width
      let cy = 0.10 * size.height
      let rx = max(1, 0.80 * size.width)
      let ry = 1.25 * size.height
      glow.translateBy(x: cx, y: cy)
      glow.scaleBy(x: 1, y: ry / rx)
      glow.fill(
        Path(CGRect(x: -4 * rx, y: -4 * rx, width: 8 * rx, height: 8 * rx)),
        with: .radialGradient(
          Gradient(stops: [
            .init(color: inner, location: 0),
            .init(color: mid, location: 0.40),
            .init(color: clear, location: 0.76),
            .init(color: clear, location: 1),
          ]),
          center: .zero,
          startRadius: 0,
          endRadius: rx
        )
      )
      context.fill(
        shape,
        with: .linearGradient(
          Gradient(stops: [
            .init(color: clear, location: 0),
            .init(color: clear, location: 0.45),
            .init(color: ExpressSearchStyle.ink.opacity(0.92), location: 1),
          ]),
          startPoint: .zero,
          endPoint: CGPoint(x: 0, y: size.height)
        )
      )
      context.stroke(
        Path(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), cornerRadius: 19.75),
        with: .color(ExpressSearchStyle.hairlineOnInk),
        lineWidth: 0.5
      )
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// Case 4's empty speech bubble: 80 × 54, radius 18, a 1.5 warm-white (55%) border on #1A201E,
/// its tail at the bottom-left (an 11 square at left 12, bottom −6, turned −20° then skewed
/// −20°, its left and bottom borders only) pointing toward "Be the first". Drawn in an 80 × 66
/// box so the tail has room.
private struct ExpressSearchNoMatchBubble: View {
  var body: some View {
    Canvas { context, _ in
      let border: CGFloat = 1.5
      let borderColor = ExpressSearchStyle.warmWhite.opacity(0.55)
      let bubble = CGRect(x: 0, y: 0, width: 80, height: 54)
      context.fill(Path(roundedRect: bubble, cornerRadius: 18), with: .color(borderColor))
      context.fill(
        Path(roundedRect: bubble.insetBy(dx: border, dy: border), cornerRadius: 18 - border),
        with: .color(ExpressSearchStyle.inkComposer)
      )
      let half: CGFloat = 5.5
      var tail = context
      tail.translateBy(x: 12 + half, y: bubble.maxY + 6 - half)
      let skew = CGAffineTransform(a: 1, b: tan(-20 * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
      tail.concatenate(CGAffineTransform(rotationAngle: -20 * .pi / 180).concatenating(skew))
      tail.fill(Path(CGRect(x: -half, y: -half, width: 2 * half, height: 2 * half)), with: .color(ExpressSearchStyle.inkComposer))
      tail.fill(Path(CGRect(x: -half, y: -half, width: border, height: 2 * half)), with: .color(borderColor))
      tail.fill(Path(CGRect(x: -half, y: half - border, width: 2 * half, height: border)), with: .color(borderColor))
    }
    .accessibilityHidden(true)
  }
}
