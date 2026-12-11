// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

/// 3a · the first-search fan (Android's `SearchFanOverlay`, handoff spec/02 "3a", reference
/// "Social Search Phone"), on one of the reader's first two searches with takes to show.
///
/// Times from R, when the results have been on screen 800 ms: the button squashes and pops
/// (R+720) with a burst ring (R+900); the lower screen dims (R+700–1100); five take cards fan out
/// of the button into their slots (from R+950, outer cards first, back-out), floating gently; a
/// wasabi beam joins them to the button, which glows (R+1050–1400) while Home fades back; the
/// chip "N people are talking about this" (R+1150, counting from R+1600) and "Watch the
/// reactions" (R+1300) rise in. At OG (R+4100, or a tap on the scrim) the cards spiral back into
/// the button, which gulps them (OG+380) with a second burst, and hands over to 6a counting from
/// 0 (OG+560). Opening the results (the button, a card or the pill) flies the cards up into the
/// opening page instead (`cutForOpen`).
@MainActor
final class ExpressSearchFan {
  struct Listener {
    /// A card or "Watch the reactions": open the results as the button would.
    var onOpenTapped: () -> Void
    /// The cards are gulped: settle into 6a.
    var onLive: () -> Void
    /// Played out and removed.
    var onDone: () -> Void
  }

  /// R: the results shown + 800 ms.
  private static let leadMs: Double = 800
  /// OG, the spiral back, unless the scrim is tapped first.
  private static let holdUntilMs: Double = 4100
  /// x, rise above the button and tilt of each slot, left to right.
  private static let slots: [(x: CGFloat, y: CGFloat, rotation: CGFloat)] = [
    (-112, 209, -10), (-56, 230, -5), (0, 241, 0), (56, 230, 5), (112, 209, 10),
  ]
  /// The best take in the middle, then either side.
  private static let slotOfRank = [2, 1, 3, 0, 4]
  /// Outer cards under inner ones.
  private static let drawOrder = [0, 4, 1, 3, 2]
  private static let cardSize = CGSize(width: 92, height: 128)

  private final class Card {
    let slot: Int
    let view: ExpressSearchHostedView
    let motion: ExpressSearchFanCardMotion
    let isVideo: Bool

    init(slot: Int, view: ExpressSearchHostedView, motion: ExpressSearchFanCardMotion, isVideo: Bool) {
      self.slot = slot
      self.view = view
      self.motion = motion
      self.isVideo = isVideo
    }
  }

  var listener = Listener(onOpenTapped: {}, onLive: {}, onDone: {})

  private weak var button: ExpressSearchButtonController?
  private let pill: ExpressSearchPillState
  private let answer: ExpressSearchUGC

  private var under: ExpressSearchOverlayLayer?
  private var top: ExpressSearchOverlayLayer?
  private var scrim: UIView?
  private var beam: UIView?
  private var cards: [Card] = []
  private var chip: UIView?
  private let counter = ExpressSearchFanCounter()
  private var cta: UIView?
  private var halo: UIView?
  private var glow: UIView?
  private var burst: UIView?
  private var ticker: ExpressSearchTicker?
  /// The layer the cards fly up in once the results open.
  private var cutLayer: UIView?

  private var r0: Double = 0
  private var cutAt: Double = -1
  private var now: Double = 0
  private var liveSent = false
  private var ended = false
  private var bobbing = false
  private var bx: CGFloat = 0
  private var by: CGFloat = 0
  private var fanX: CGFloat = 0

  init(button: ExpressSearchButtonController, answer: ExpressSearchUGC) {
    self.button = button
    pill = button.pill
    self.answer = answer
  }

  /// Plays from now; `sinceShownMs`: how long the results have been on screen. False when there
  /// is nowhere to play (no window).
  func start(sinceShownMs: Double) -> Bool {
    r0 = max(0, Self.leadMs - sinceShownMs)
    guard let pillView = button?.pillView,
      let under = ExpressSearchOverlays.underLayer(below: pillView),
      let top = ExpressSearchOverlays.topLayer(over: pillView)
    else { return false }
    self.under = under
    self.top = top
    guard build() else {
      cancel()
      return false
    }
    let ticker = ExpressSearchTicker { [weak self] t in
      self?.frame(t)
    }
    self.ticker = ticker
    ticker.start()
    return true
  }

  /// The scrim was tapped: everything goes back into the button now.
  private func dismiss() {
    if cutAt < 0 { cutAt = now }
  }

  /// The results are opening (the button, a card or "Watch the reactions" was tapped): the cards
  /// fly up into the page as it opens from the button, the rest fades at once.
  func cutForOpen() {
    guard !ended else { return }
    stopClock()
    pill.homeAlpha = 1
    pill.bob = 1
    if let top, let under {
      let width = top.bounds.width
      let height = top.bounds.height
      var index = 0
      for card in cards {
        let view = card.view
        guard view.alpha > 0.01 else { continue }
        let center = under.convert(view.center, to: top)
        view.removeFromSuperview()
        top.addSubview(view)
        view.center = center
        view.isUserInteractionEnabled = false
        let slot = Self.slots[card.slot]
        let target = CGPoint(x: width / 2 + slot.x * 1.5, y: height * 0.28)
        let animator = UIViewPropertyAnimator(
          duration: ExpressSearchMotion.revealMs / 1000,
          controlPoint1: CGPoint(x: 0.2, y: 0.9),
          controlPoint2: CGPoint(x: 0.3, y: 1)
        ) {
          view.center = target
          view.transform = CGAffineTransform(scaleX: 1.4, y: 1.4)
          view.alpha = 0
        }
        animator.startAnimation(afterDelay: Double(index) * 0.03)
        index += 1
      }
    }
    if let under {
      UIView.animate(withDuration: 0.15) {
        under.alpha = 0
      } completion: { _ in
        under.removeFromSuperview()
      }
    }
    under = nil
    halo?.alpha = 0
    glow?.alpha = 0
    burst?.alpha = 0
    let topLayer = top
    top = nil
    cutLayer = topLayer
    DispatchQueue.main.asyncAfter(deadline: .now() + (ExpressSearchMotion.revealMs + 300) / 1000) {
      [weak self] in
      topLayer?.removeFromSuperview()
      self?.cutLayer = nil
    }
    end(report: false)
  }

  /// The results page has started opening over the window: the flying cards go over it.
  func raiseAboveResults() {
    guard let cutLayer, let window = cutLayer.superview else { return }
    window.bringSubviewToFront(cutLayer)
  }

  /// Gone at once, nothing more reported (leaving the search, a new state).
  func cancel() {
    guard !ended else { return }
    stopClock()
    pill.homeAlpha = 1
    pill.bob = 1
    ExpressSearchOverlays.remove(under)
    ExpressSearchOverlays.remove(top)
    under = nil
    top = nil
    ended = true
  }

  private func end(report: Bool) {
    guard !ended else { return }
    ended = true
    if report { listener.onDone() }
  }

  private func stopClock() {
    ticker?.stop()
    ticker = nil
  }

  // MARK: Building

  private func build() -> Bool {
    guard let under, let top, let button,
      let center = button.tileCenter(in: under),
      let icon = button.tileCenter(in: top)
    else { return false }
    bx = center.x
    by = center.y
    // The fan, chip and pill centre between the screen's centre and the button's.
    fanX = (under.bounds.width / 2 + bx) / 2

    // Scrim: the lower screen, tappable while the fan is up.
    let dark = button.pillView?.traitCollection.userInterfaceStyle == .dark
    let scrim = ExpressSearchFanScrim(frame: under.bounds, dark: dark)
    scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    scrim.alpha = 0
    scrim.isUserInteractionEnabled = false
    scrim.addAction(UIAction { [weak self] _ in self?.dismiss() }, for: .touchUpInside)
    under.addSubview(scrim)
    self.scrim = scrim

    let beam = ExpressSearchHostedView(ExpressSearchFanBeam(bx: bx, by: by, fanX: fanX))
    beam.frame = under.bounds
    beam.alpha = 0
    beam.accessibilityElementsHidden = true
    under.addSubview(beam)
    self.beam = beam

    // The cards: up to five, ranked into the slots.
    var bySlot: [Card] = []
    for rank in 0..<min(5, answer.fanTakes.count) {
      let take = answer.fanTakes[rank]
      let motion = ExpressSearchFanCardMotion()
      let view = ExpressSearchHostedView(
        ExpressSearchFanCard(take: take, motion: motion) { [weak self] in
          self?.listener.onOpenTapped()
        },
        interactive: true
      )
      view.place(size: Self.cardSize, center: CGPoint(x: bx, y: by))
      view.setShadow(cornerRadius: 12.5, radius: 8, opacity: 0.25, y: 4)
      view.alpha = 0
      view.isUserInteractionEnabled = false
      bySlot.append(
        Card(slot: Self.slotOfRank[rank], view: view, motion: motion, isVideo: take.videoURL != nil)
      )
    }
    for slot in Self.drawOrder {
      for card in bySlot where card.slot == slot {
        under.addSubview(card.view)
        cards.append(card)
      }
    }

    // The chip, centred on the fan in a full-width view (its width changes as it counts).
    let chip = ExpressSearchHostedView(
      ExpressSearchFanChip(faces: Array(ExpressSearchOverlays.faces(of: answer).prefix(3)), counter: counter)
    )
    chip.place(
      size: CGSize(width: under.bounds.width, height: 38 + 24),
      center: CGPoint(x: fanX, y: by - 365 + 19)
    )
    chip.alpha = 0
    chip.accessibilityElementsHidden = true
    under.addSubview(chip)
    self.chip = chip

    let cta = ExpressSearchHostedView(
      ExpressSearchFanCTA { [weak self] in self?.listener.onOpenTapped() },
      interactive: true
    )
    let ctaSize = cta.fittingSize()
    cta.place(size: CGSize(width: ctaSize.width, height: 44), center: CGPoint(x: fanX, y: by - 119 + 22))
    cta.setShadow(cornerRadius: 22, radius: 8, opacity: 0.25, y: 4)
    cta.alpha = 0
    cta.isUserInteractionEnabled = false
    under.addSubview(cta)
    self.cta = cta

    // Round the icon, over the bar: the hold glow and the burst ring.
    let halo = ExpressSearchFanHalo(frame: CGRect(x: 0, y: 0, width: 90, height: 90))
    halo.center = icon
    let glow = UIView(frame: CGRect(x: 0, y: 0, width: 46, height: 46))
    glow.center = icon
    glow.backgroundColor = ExpressSearchStyle.uiWasabi.withAlphaComponent(0x24 / 255)
    glow.layer.cornerRadius = 14
    glow.layer.borderWidth = 2
    glow.layer.borderColor = ExpressSearchStyle.uiWasabi.cgColor
    let burst = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
    burst.center = icon
    burst.layer.cornerRadius = 14
    burst.layer.borderWidth = 1.5
    burst.layer.borderColor = UIColor.white.withAlphaComponent(0xD9 / 255).cgColor
    for view in [halo, glow, burst] as [UIView] {
      view.alpha = 0
      view.isUserInteractionEnabled = false
      view.accessibilityElementsHidden = true
      top.addSubview(view)
    }
    self.halo = halo
    self.glow = glow
    self.burst = burst
    return true
  }

  // MARK: Frames

  private func frame(_ now: Double) {
    typealias M = ExpressSearchMotion
    guard !ended else { return }
    self.now = now
    let r = r0
    let og = cutAt >= 0 ? min(cutAt, r + Self.holdUntilMs) : r + Self.holdUntilMs
    let bx = Double(self.bx)
    let by = Double(self.by)

    // The fan out, the float, the spiral back.
    for card in cards {
      let i = card.slot
      let slot = Self.slots[i]
      let st = r + 950 + Double(4 - i) * 45
      let pr = M.r(now, st, st + 600)
      let view = card.view
      if pr <= 0 {
        view.alpha = 0
        view.isUserInteractionEnabled = false
        continue
      }
      let b0 = og + Double(i) * 45
      let po = M.io(M.r(now, b0, b0 + 450))
      let k = M.ob(pr) * (1 - po)
      let float = 5 * sin(now / 520 + Double(i) * 1.3) * (1 - po)
      let tx = Double(fanX + slot.x)
      let ty = by - Double(slot.y)
      let cx = bx + (tx - bx) * k
      let cy = by + (ty - by) * k + float
      let base = i == 2 ? 1.1 : 1.0
      let scale = 0.12 + (base - 0.12) * k
      let rotation = Double(slot.rotation) * k + Double(i - 2) * 30 * (po + (1 - M.eo(pr)))
      view.center = CGPoint(x: cx, y: cy)
      view.transform = CGAffineTransform(rotationAngle: CGFloat(rotation * .pi / 180))
        .scaledBy(x: CGFloat(scale), y: CGFloat(scale))
      view.alpha = CGFloat(M.cl(pr * 4) * (1 - M.r(now, b0 + 300, b0 + 450)))
      view.isUserInteractionEnabled = now < og
      if card.isVideo {
        // A video's still: Ken Burns (2.6 s each way); its progress bar fills in 3.6 s.
        card.motion.ken = CGFloat((1 - cos(Double.pi * (now - st) / 2600)) / 2)
        card.motion.progress = CGFloat(M.cl((now - st) / 3600))
      }
    }

    let hold = M.eo(M.r(now, r + 1050, r + 1400)) * (1 - M.io(M.r(now, og, og + 350)))
    beam?.alpha = CGFloat(hold)
    halo?.alpha = CGFloat(hold)
    glow?.alpha = CGFloat(hold)
    pill.homeAlpha = 1 - 0.55 * hold

    if let scrim {
      scrim.alpha = CGFloat(M.eo(M.r(now, r + 700, r + 1100)) * (1 - M.io(M.r(now, og, og + 400))))
      scrim.isUserInteractionEnabled = now > r + 900 && now < og
    }

    if let chip {
      let ci = M.eo(M.r(now, r + 1150, r + 1500))
      chip.alpha = CGFloat(ci * (1 - M.io(M.r(now, og, og + 250))))
      chip.transform = CGAffineTransform(translationX: 0, y: CGFloat(8 * (1 - ci)))
      let count = Int((Double(answer.total) * M.eo(M.r(now, r + 1600, r + 2500))).rounded())
      if count != counter.count { counter.count = count }
    }

    if let cta {
      let ct = M.eo(M.r(now, r + 1300, r + 1650))
      cta.alpha = CGFloat(ct * (1 - M.io(M.r(now, og + 200, og + 450))))
      cta.transform = CGAffineTransform(translationX: 0, y: CGFloat(10 * (1 - ct)))
      cta.isUserInteractionEnabled = now > r + 1300 && now < og + 200
    }

    // The button: squash-and-pop at R+720, the gulp at OG+380, a burst ring with each.
    let g1 = r + 720
    let g2 = og + 380
    if now > g2 && now < g2 + 520 {
      pill.bob = CGFloat(Self.gulp(now, g2))
      bobbing = true
    } else if now > g1 && now < g1 + 520 {
      pill.bob = CGFloat(Self.gulp(now, g1))
      bobbing = true
    } else if bobbing {
      pill.bob = 1
      bobbing = false
    }
    let bu1 = M.r(now, r + 900, r + 1440)
    let bu2 = M.r(now, og + 560, og + 1100)
    let bb = bu1 > 0 && bu1 < 1 ? bu1 : bu2
    if let burst {
      burst.alpha = bb > 0 && bb < 1 ? CGFloat(1 - bb) : 0
      let grow = CGFloat(1 + 0.35 * M.eo(bb))
      burst.transform = CGAffineTransform(scaleX: grow, y: grow)
    }

    if !liveSent && now >= og + 560 {
      liveSent = true
      listener.onLive()
    }
    if now >= og + 1100 {
      stopClock()
      pill.homeAlpha = 1
      ExpressSearchOverlays.remove(under)
      ExpressSearchOverlays.remove(top)
      under = nil
      top = nil
      end(report: true)
    }
  }

  private static func gulp(_ now: Double, _ g0: Double) -> Double {
    now < g0 + 180
      ? 1 - 0.15 * ExpressSearchMotion.r(now, g0, g0 + 180)
      : 0.85 + 0.15 * ExpressSearchMotion.ob(ExpressSearchMotion.r(now, g0 + 180, g0 + 520))
  }
}

// MARK: - Pieces

@MainActor
private final class ExpressSearchFanCounter: ObservableObject {
  @Published var count = 0
}

/// A video card's Ken Burns and progress, moved by the frames.
@MainActor
private final class ExpressSearchFanCardMotion: ObservableObject {
  @Published var ken: CGFloat = 0
  @Published var progress: CGFloat = 0
}

/// The lower-screen scrim: clear to 22%, then darker towards the bottom. Taps send the fan back.
private final class ExpressSearchFanScrim: UIControl {
  private let gradient = CAGradientLayer()

  init(frame: CGRect, dark: Bool) {
    super.init(frame: frame)
    let ink = dark ? UIColor.black : UIColor(expressRGB: 0x080A0E)
    let mid = ink.withAlphaComponent((dark ? 0x99 : 0x80) / 255)
    let end = ink.withAlphaComponent((dark ? 0xC7 : 0xAD) / 255)
    let clear = ink.withAlphaComponent(0)
    gradient.colors = [clear, clear, mid, end].map(\.cgColor)
    gradient.locations = [0, 0.22, 0.62, 1].map { NSNumber(value: $0) }
    gradient.frame = bounds
    layer.addSublayer(gradient)
    isAccessibilityElement = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradient.frame = bounds
    CATransaction.commit()
  }
}

/// The glow round the held icon: clear inside the 46 pt square's reach, wasabi at its edge
/// fading out over 22 pt (the reference's box-shadow, which never covers the icon).
private final class ExpressSearchFanHalo: UIView {
  private let gradient = CAGradientLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let wasabi = ExpressSearchStyle.uiWasabi
    let edge = 23 / Double(max(1, min(frame.width, frame.height) / 2))
    gradient.type = .radial
    gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
    gradient.endPoint = CGPoint(x: 1, y: 1)
    gradient.colors = [
      wasabi.withAlphaComponent(0), wasabi.withAlphaComponent(0),
      wasabi.withAlphaComponent(0xA6 / 255), wasabi.withAlphaComponent(0),
    ].map(\.cgColor)
    gradient.locations = [0, max(0, edge - 0.02), min(1, edge), 1].map { NSNumber(value: $0) }
    gradient.frame = bounds
    layer.addSublayer(gradient)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }
}

/// The soft wasabi beam from the button up to the fan, and the glow at its foot.
private struct ExpressSearchFanBeam: View {
  let bx: CGFloat
  let by: CGFloat
  let fanX: CGFloat

  var body: some View {
    Canvas { context, _ in
      let top = by - 197
      let foot = by - 17
      var path = Path()
      path.move(to: CGPoint(x: fanX - 160, y: top))
      path.addLine(to: CGPoint(x: fanX + 160, y: top))
      path.addLine(to: CGPoint(x: bx + 14, y: foot))
      path.addLine(to: CGPoint(x: bx - 14, y: foot))
      path.closeSubpath()
      let wasabi = ExpressSearchStyle.wasabi
      context.fill(
        path,
        with: .linearGradient(
          Gradient(stops: [
            .init(color: wasabi.opacity(0), location: 0),
            .init(color: wasabi.opacity(0x29 / 255), location: 0.55),
            .init(color: wasabi.opacity(0x8C / 255), location: 1),
          ]),
          startPoint: CGPoint(x: 0, y: top),
          endPoint: CGPoint(x: 0, y: foot)
        )
      )
      var glow = context
      glow.translateBy(x: bx, y: foot)
      glow.scaleBy(x: 1, y: 22 / 46)
      glow.fill(
        Path(ellipseIn: CGRect(x: -46, y: -46, width: 92, height: 92)),
        with: .radialGradient(
          Gradient(colors: [wasabi.opacity(0xB3 / 255), wasabi.opacity(0)]),
          center: .zero,
          startRadius: 0,
          endRadius: 46
        )
      )
    }
    .blur(radius: 5)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// A 92 × 128 take card: media with author and caption over a fade, or a white text card.
private struct ExpressSearchFanCard: View {
  let take: ExpressComment
  @ObservedObject var motion: ExpressSearchFanCardMotion
  let onTap: () -> Void

  private var caption: String { take.content.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var isVideo: Bool { take.videoURL != nil }

  var body: some View {
    inner
      .clipShape(RoundedRectangle(cornerRadius: 11))
      .padding(1.5)
      .background(RoundedRectangle(cornerRadius: 12.5).fill(Color.white.opacity(0xD9 / 255)))
      .frame(width: 92, height: 128)
      .contentShape(Rectangle())
      .onTapGesture(perform: onTap)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
      .accessibilityAddTraits(.isButton)
  }

  private var label: String {
    guard isVideo else { return "\(take.authorName): \(caption)" }
    guard take.audioDurationMs > 0 else { return take.authorName }
    let seconds = Int((Double(take.audioDurationMs) / 1000).rounded())
    return "\(take.authorName), \(String(format: "%d:%02d", seconds / 60, seconds % 60))"
  }

  @ViewBuilder private var inner: some View {
    if ExpressSearchOverlays.hasVisualMedia(take) {
      ZStack(alignment: .bottomLeading) {
        GeometryReader { proxy in
          ExpressSearchTakeStill(take: take)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .scaleEffect(1 + 0.16 * motion.ken)
            .offset(x: -0.04 * proxy.size.width * motion.ken, y: -0.03 * proxy.size.height * motion.ken)
        }
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0),
            .init(color: .clear, location: 0.5),
            .init(color: Color.black.opacity(0xB3 / 255), location: 1),
          ],
          startPoint: .top,
          endPoint: .bottom
        )
        VStack(alignment: .leading, spacing: 4) {
          authorRow(color: Color.white.opacity(0xE6 / 255))
          if !caption.isEmpty {
            Text(caption)
              .font(ExpressSearchStyle.inter(10.5, 500))
              .lineSpacing(ExpressSearchMotion.lineSpacing(10.5, 13))
              .foregroundColor(.white)
              .lineLimit(2)
          }
        }
        .padding(.horizontal, 7)
        .padding(.bottom, 9)
      }
      .background(ExpressSearchStyle.ink)
      .overlay(alignment: .topTrailing) {
        if isVideo {
          Circle()
            .fill(Color.black.opacity(0x66 / 255))
            .frame(width: 20, height: 20)
            .overlay(ExpressSearchPlayTriangle().fill(Color.white).frame(width: 9, height: 9))
            .padding([.top, .trailing], 6)
        }
      }
      .overlay(alignment: .bottom) {
        if isVideo {
          Capsule()
            .fill(Color.white.opacity(0x4D / 255))
            .frame(height: 2)
            .overlay(alignment: .leading) {
              GeometryReader { proxy in
                Rectangle()
                  .fill(Color.white)
                  .frame(width: proxy.size.width * motion.progress)
              }
            }
            .clipShape(Capsule())
            .padding(.horizontal, 7)
            .padding(.bottom, 4)
        }
      }
    } else {
      VStack(alignment: .leading, spacing: 6) {
        authorRow(color: Color(expressHex: 0x676767))
        Text(caption)
          .font(ExpressSearchStyle.inter(11, 600))
          .lineSpacing(ExpressSearchMotion.lineSpacing(11, 14.5))
          .foregroundColor(Color(expressHex: 0x1A1B20))
          .lineLimit(6)
        Spacer(minLength: 0)
      }
      .padding(9)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.white)
    }
  }

  private func authorRow(color: Color) -> some View {
    HStack(spacing: 4) {
      ExpressSearchFace(url: take.avatarURL, size: 12)
      Text(take.authorName)
        .font(ExpressSearchStyle.inter(9.5, 500))
        .foregroundColor(color)
        .lineLimit(1)
        .truncationMode(.tail)
    }
  }
}

/// 38 tall ink chip: three faces, the rolling count in wasabi, "people are talking about this".
private struct ExpressSearchFanChip: View {
  let faces: [URL]
  @ObservedObject var counter: ExpressSearchFanCounter

  var body: some View {
    HStack(spacing: 0) {
      ForEach(Array(faces.enumerated()), id: \.offset) { index, url in
        ExpressSearchFace(url: url, size: 22)
          .frame(width: 26, height: 26)
          .background(Circle().fill(ExpressSearchStyle.ink))
          .padding(.leading, index > 0 ? -10 : 0)
      }
      Text(ExpressSearchMotion.count(counter.count))
        .font(ExpressSearchStyle.inter(14, 700).monospacedDigit())
        .foregroundColor(ExpressSearchStyle.wasabi)
        .lineLimit(1)
        .fixedSize()
        .frame(minWidth: 40, alignment: .leading)
        .padding(.leading, faces.isEmpty ? 10 : 8)
      Text("people are talking about this")
        .font(ExpressSearchStyle.inter(13.5, 500))
        .foregroundColor(ExpressSearchStyle.warmWhite)
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, 6)
    }
    .padding(.leading, 6)
    .padding(.trailing, 16)
    .frame(height: 38)
    .background(
      Capsule()
        .fill(ExpressSearchStyle.ink)
        .overlay(Capsule().strokeBorder(ExpressSearchStyle.wasabi.opacity(0x4D / 255), lineWidth: 1))
    )
    .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 4)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityHidden(true)
  }
}

/// "Watch the reactions": 44 tall wasabi pill with the play triangle.
private struct ExpressSearchFanCTA: View {
  let onTap: () -> Void

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: 8) {
        ExpressSearchPlayTriangle()
          .fill(ExpressSearchStyle.ink)
          .frame(width: 15, height: 15)
        Text("Watch the reactions")
          .font(ExpressSearchStyle.inter(15, 600))
          .foregroundColor(ExpressSearchStyle.ink)
          .lineLimit(1)
          .fixedSize()
      }
      .padding(.leading, 16)
      .padding(.trailing, 20)
      .frame(height: 44)
      .background(Capsule().fill(ExpressSearchStyle.wasabi))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }
}
