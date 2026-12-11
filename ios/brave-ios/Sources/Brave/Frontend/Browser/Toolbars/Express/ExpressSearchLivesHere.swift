// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

/// 07 §2 · "your reaction lives here", on the website after Send (Android's `LivesHereOverlay`,
/// reference "Lives Here Phone").
///
/// The page is already closing into the button. Times from Send: the take lifts as a small white
/// card (0–380 ms); once the page has closed it arcs down into the button (500–1100 ms, ease-in,
/// a 120 pt arc, shrinking and tilting); at 1100 the button bumps 28% with a wasabi ping and
/// turns live; the bar widens 190 → 222 over 420 ms while "1" rolls up (+100 ms) and the unseen
/// dot pops (+300 ms); the tooltip rises at +450 ms and stays 4 s or until tapped; the glint
/// passes at +550 ms and then every 5 s. Reduced motion: no card, 200 ms crossfades.
@MainActor
final class ExpressSearchLivesHere {
  private static let liftMs: Double = 380
  private static let flyAt: Double = 500
  private static let flyMs: Double = 600
  private static let gulpAt: Double = flyAt + flyMs
  private static let endAt: Double = gulpAt + 1100
  private static let tipSeconds: Double = 4
  private static let tipWidth: CGFloat = 276

  private weak var button: ExpressSearchButtonController?
  private let pill: ExpressSearchPillState
  private let take: ExpressSearchSentTake

  private var layer: ExpressSearchOverlayLayer?
  private var card: ExpressSearchHostedView?
  private var ring: UIView?
  private var tip: ExpressSearchHostedView?
  private var ticker: ExpressSearchTicker?
  private var tipTicker: ExpressSearchTicker?
  private var pending: Task<Void, Never>?
  private var landed = false
  private var cancelled = false
  private var glintStarted = false
  private var tipShown = false
  private var tipGone = false
  private var startPoint: CGPoint = .zero

  init(button: ExpressSearchButtonController, take: ExpressSearchSentTake) {
    self.button = button
    pill = button.pill
    self.take = take
  }

  func start() {
    guard let pillView = button?.pillView, let layer = ExpressSearchOverlays.topLayer(over: pillView)
    else {
      // Nowhere to play: the button takes its new state at once.
      land()
      button?.growBar(ms: ExpressSearchMotion.reducedMs)
      finish()
      return
    }
    self.layer = layer
    if !ExpressSearchMotion.isOn {
      // No fly-in: the button crossfades to its new state and the tooltip fades in.
      pending = Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(ExpressSearchMotion.reducedMs * 1_000_000))
        guard let self, !Task.isCancelled, !self.cancelled else { return }
        self.land()
        self.button?.growBar(ms: ExpressSearchMotion.reducedMs)
        self.showTip()
        self.finish()
      }
      return
    }
    let card = ExpressSearchHostedView(ExpressSearchLivesHereCard(take: take))
    let size = card.fittingSize(width: 300)
    card.place(size: CGSize(width: 300, height: size.height), center: .zero)
    card.setShadow(cornerRadius: 18, radius: 12, opacity: 0.25, y: 6)
    card.alpha = 0
    card.accessibilityElementsHidden = true
    layer.addSubview(card)
    self.card = card
    // Over the composer's field, where the take was written.
    startPoint = CGPoint(x: layer.bounds.width * 174 / 402, y: layer.bounds.height * 0.63)
    let ticker = ExpressSearchTicker { [weak self] t in
      self?.frame(t)
    }
    self.ticker = ticker
    ticker.start()
  }

  /// The layer the overlay plays in was made while the results page was still up; keep it over
  /// that page as it closes.
  private func raise() {
    guard let layer, let window = layer.superview else { return }
    window.bringSubviewToFront(layer)
  }

  /// Stops and removes everything; the button keeps whatever it shows now.
  func cancel() {
    cancelled = true
    pending?.cancel()
    pending = nil
    ticker?.stop()
    ticker = nil
    tipTicker?.stop()
    tipTicker = nil
    pill.barScale = 1
    pill.bob = 1
    pill.countOffset = .zero
    pill.dotScale = 1
    ExpressSearchOverlays.remove(layer)
    layer = nil
  }

  private func frame(_ t: Double) {
    typealias M = ExpressSearchMotion
    guard !cancelled, let layer else { return }
    if t < 100 { raise() }

    // The card: lifts, then arcs into the icon.
    if let card, let icon = button?.tileCenter(in: layer) {
      let lift = M.eo(t / Self.liftMs)
      let fly = M.ei((t - Self.flyAt) / Self.flyMs)
      let height = Double(layer.bounds.height)
      let sy0 = Double(startPoint.y) - 140 * lift * (height / 893)
      let cx = Double(startPoint.x) + (Double(icon.x) - Double(startPoint.x)) * fly
      let cy = sy0 + (Double(icon.y) - sy0) * fly - 120 * sin(Double.pi * fly)
      let scale = CGFloat((0.92 + 0.08 * lift) * (1 - 0.9 * fly))
      card.center = CGPoint(x: cx, y: cy)
      card.transform = CGAffineTransform(rotationAngle: CGFloat(-6 * sin(Double.pi * fly) * .pi / 180))
        .scaledBy(x: scale, y: scale)
      card.alpha = CGFloat(M.cl(t / 120) * (1 - M.cl((t - (Self.gulpAt - 90)) / 90)))
    }

    guard t >= Self.gulpAt else { return }
    if !landed {
      land()
      button?.growBar(ms: 420)
      card?.isHidden = true
    }
    let g = t - Self.gulpAt
    let bump = sin(Double.pi * M.cl(g / 320))
    pill.bob = CGFloat(1 + 0.28 * bump)
    pill.barScale = CGFloat(1 + 0.04 * bump)
    // The ping: a wasabi ring spreading 14 pt each side and fading over 600 ms.
    if let ring, let icon = button?.tileCenter(in: layer) {
      let p = M.eo(g / 600)
      let grow = CGFloat(1 + p * 28 / Double(max(1, ring.bounds.width)))
      ring.center = icon
      ring.transform = CGAffineTransform(scaleX: grow, y: grow)
      ring.alpha = CGFloat(1 - M.cl(g / 600))
    }
    // "1" rolls up, the dot pops.
    let number = M.eo((g - 100) / 300)
    pill.countReveal = CGFloat(M.cl((g - 100) / 300))
    pill.countAlpha = M.cl((g - 100) / 200)
    pill.countOffset = CGSize(width: 0, height: CGFloat(10 * (1 - number)))
    pill.dotScale = CGFloat(M.ob((g - 300) / 300))
    if g >= 450 && !tipShown { showTip() }
    if g >= 550 && !glintStarted {
      glintStarted = true
      button?.startGlint()
    }
    if t >= Self.endAt { finish() }
  }

  /// The button turns live with "1" and the dot (still hidden: the frames bring them in).
  private func land() {
    landed = true
    button?.livesHereLanded()
    pill.showsDot = true
    pill.dotAlpha = 1
    pill.countOffset = .zero
    pill.countGroupAlpha = 1
    if ExpressSearchMotion.isOn {
      pill.countText = ExpressSearchMotion.count(1)
      pill.showsCount = true
      pill.countReveal = 0
      pill.countAlpha = 0
      pill.dotScale = 0
      UINotificationFeedbackGenerator().notificationOccurred(.success)
      if let layer, let icon = button?.tileCenter(in: layer) {
        let ring = UIView(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        ring.center = icon
        ring.layer.cornerRadius = 10
        ring.layer.borderWidth = 6
        ring.layer.borderColor = ExpressSearchStyle.uiWasabi.withAlphaComponent(0x73 / 255).cgColor
        ring.isUserInteractionEnabled = false
        ring.accessibilityElementsHidden = true
        layer.addSubview(ring)
        self.ring = ring
      }
    } else {
      // The number crossfades in (200 ms).
      pill.countAlpha = 1
      pill.dotScale = 1
      pill.countReveal = 1
      withAnimation(.easeInOut(duration: ExpressSearchMotion.reducedMs / 1000)) {
        pill.countText = ExpressSearchMotion.count(1)
        pill.showsCount = true
      }
    }
  }

  private func finish() {
    ticker?.stop()
    ticker = nil
    pill.bob = 1
    pill.barScale = 1
    pill.countReveal = 1
    pill.countAlpha = 1
    pill.countOffset = .zero
    pill.dotScale = 1
    ExpressSearchOverlays.remove(card)
    card = nil
    ExpressSearchOverlays.remove(ring)
    ring = nil
    // The layer stays while the tooltip is up; the tooltip removes it.
    if !tipShown || tipGone {
      ExpressSearchOverlays.remove(layer)
      layer = nil
      button?.livesHereDone(self)
    }
  }

  // MARK: The tooltip

  /// The dark tooltip pointing at the button: 4 s, or until tapped.
  private func showTip() {
    tipShown = true
    guard let layer, let button, let icon = button.tileCenter(in: layer),
      let bar = button.barFrame(in: layer)
    else { return }
    let width = Self.tipWidth
    let left = min(layer.bounds.width - 12 - width, max(12, icon.x - width / 2))
    let arrowX = icon.x - left
    let tip = ExpressSearchHostedView(
      ExpressSearchLivesHereTip(faceURL: take.faceURL, arrowX: arrowX) { [weak self] in
        self?.dismissTip()
      },
      interactive: true
    )
    let boxHeight = tip.fittingSize(width: width).height
    // 14 pt above the bar's top edge.
    tip.place(
      size: CGSize(width: width, height: boxHeight),
      center: CGPoint(x: left + width / 2, y: bar.minY - 14 - boxHeight / 2)
    )
    tip.alpha = 0
    layer.addSubview(tip)
    self.tip = tip
    UIAccessibility.post(
      notification: .announcement,
      argument: "Your reaction lives here. Anyone searching this sees it"
    )
    if !ExpressSearchMotion.isOn {
      UIView.animate(withDuration: ExpressSearchMotion.reducedMs / 1000) { tip.alpha = 1 }
    } else {
      // Rises 14 pt, scaling up from the arrow with a little overshoot.
      let pivot = CGPoint(x: arrowX - width / 2, y: boxHeight / 2)
      let ticker = ExpressSearchTicker { [weak self, weak tip] p in
        guard let tip else { return }
        let scale = CGFloat(0.85 + 0.15 * ExpressSearchMotion.ob(p / 480))
        let rise = CGFloat(14 * (1 - ExpressSearchMotion.eo(p / 420)))
        tip.alpha = CGFloat(ExpressSearchMotion.cl(p / 200))
        tip.transform = CGAffineTransform(translationX: pivot.x, y: pivot.y + rise)
          .scaledBy(x: scale, y: scale)
          .translatedBy(x: -pivot.x, y: -pivot.y)
        if p >= 480 {
          tip.transform = .identity
          tip.alpha = 1
          self?.tipTicker?.stop()
          self?.tipTicker = nil
        }
      }
      tipTicker = ticker
      ticker.start()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.tipSeconds) { [weak self] in
      self?.dismissTip()
    }
  }

  private func dismissTip() {
    guard !tipGone, !cancelled, let tip else { return }
    tipGone = true
    tipTicker?.stop()
    tipTicker = nil
    tip.isUserInteractionEnabled = false
    UIView.animate(withDuration: ExpressSearchMotion.reducedMs / 1000) {
      tip.alpha = 0
    } completion: { [weak self] _ in
      guard let self, !self.cancelled else { return }
      // Still landing: `finish` removes the layer.
      if self.ticker != nil { return }
      ExpressSearchOverlays.remove(self.layer)
      self.layer = nil
      self.button?.livesHereDone(self)
    }
  }
}

/// The take that lifts off: a white r18 card with the face, "<handle> · just now" and the text.
private struct ExpressSearchLivesHereCard: View {
  let take: ExpressSearchSentTake

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      ExpressSearchFace(url: take.faceURL, size: 30)
      VStack(alignment: .leading, spacing: 3) {
        Text("\(take.handle) · just now")
          .font(ExpressSearchStyle.inter(12.5, 600))
          .foregroundColor(ExpressSearchStyle.ink)
          .lineLimit(1)
          .frame(height: 15)
        let text = take.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
          Text(text)
            .font(ExpressSearchStyle.inter(14, 400))
            .lineSpacing(ExpressSearchMotion.lineSpacing(14, 19))
            .foregroundColor(ExpressSearchStyle.ink)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .frame(width: 300, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 18).fill(Color.white))
    .accessibilityHidden(true)
  }
}

/// The dark tooltip: the reader's face in a wasabi ring, "Your reaction lives here" and
/// "Anyone searching this sees it", with a pointer down at the button.
private struct ExpressSearchLivesHereTip: View {
  let faceURL: URL?
  /// The pointer's centre from the tooltip's leading edge.
  let arrowX: CGFloat
  let onTap: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      ExpressSearchFace(url: faceURL, size: 34)
        .frame(width: 38, height: 38)
        .background(Circle().fill(ExpressSearchStyle.wasabi))
      VStack(alignment: .leading, spacing: 2) {
        Text("Your reaction lives here")
          .font(ExpressSearchStyle.inter(14.5, 600))
          .foregroundColor(ExpressSearchStyle.warmWhite)
          .frame(minHeight: 18)
        Text("Anyone searching this sees it")
          .font(ExpressSearchStyle.inter(12.5, 400))
          .foregroundColor(ExpressSearchStyle.greyEyebrow)
          .frame(minHeight: 16)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .frame(width: 276, alignment: .leading)
    .background(alignment: .bottomLeading) {
      ZStack(alignment: .bottomLeading) {
        // The pointer: a 14 pt ink square turned 45°, half under the box.
        RoundedRectangle(cornerRadius: 2)
          .fill(ExpressSearchStyle.ink)
          .frame(width: 14, height: 14)
          .rotationEffect(.degrees(45))
          .offset(x: arrowX - 7, y: 6)
        RoundedRectangle(cornerRadius: 18)
          .fill(ExpressSearchStyle.ink)
      }
    }
    .shadow(color: Color.black.opacity(0.3), radius: 12, x: 0, y: 6)
    .contentShape(Rectangle())
    .onTapGesture(perform: onTap)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Your reaction lives here. Anyone searching this sees it")
    .accessibilityAddTraits(.isButton)
  }
}

// MARK: - The failure banner (08 · Start conversation upload fails)

/// "Couldn't post your reaction" + Retry, floating over the website just above the bar until
/// Retry is tapped or the reader leaves the search (Android's `LivesHereOverlay.showFailure`).
@MainActor
enum ExpressSearchFailureBanner {
  private static weak var current: UIView?

  /// Shows the banner in `view`, 12 pt above `barTop` (the pill's top edge, or nil when the pill
  /// is hidden: 24 pt above the bottom). Retry hides it and runs `retry`.
  static func show(in view: UIView, barTop: CGFloat?, retry: @escaping () -> Void) {
    hide()
    let banner = ExpressSearchHostedView(
      ExpressSearchFailureBannerView {
        hide()
        retry()
      },
      interactive: true
    )
    let width = max(0, view.bounds.width - 32)
    let height = banner.fittingSize(width: width).height
    let bottom = barTop ?? (view.bounds.height - view.safeAreaInsets.bottom - 24)
    let y = bottom - 12 - height
    banner.frame = CGRect(x: 16, y: y, width: width, height: height)
    banner.setShadow(cornerRadius: 16, radius: 12, opacity: 0.25, y: 6)
    view.addSubview(banner)
    current = banner
    let motion = ExpressSearchMotion.isOn
    banner.alpha = 0
    banner.transform = CGAffineTransform(translationX: 0, y: motion ? 12 : 0)
    let animator = UIViewPropertyAnimator(
      duration: motion ? 0.26 : ExpressSearchMotion.reducedMs / 1000,
      controlPoint1: CGPoint(x: 0.2, y: 0.9),
      controlPoint2: CGPoint(x: 0.3, y: 1)
    ) {
      banner.alpha = 1
      banner.transform = .identity
    }
    animator.startAnimation()
    UIAccessibility.post(notification: .announcement, argument: "Couldn't post your reaction")
  }

  static func hide() {
    current?.removeFromSuperview()
    current = nil
  }
}

private struct ExpressSearchFailureBannerView: View {
  let onRetry: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      Text("Couldn't post your reaction")
        .font(ExpressSearchStyle.inter(14, 500))
        .lineSpacing(ExpressSearchMotion.lineSpacing(14, 19))
        .foregroundColor(ExpressSearchStyle.warmWhite)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: onRetry) {
        Text("Retry")
          .font(ExpressSearchStyle.inter(14, 700))
          .foregroundColor(ExpressSearchStyle.wasabi)
          .padding(.horizontal, 12)
          .frame(minWidth: 48, minHeight: 48)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, 16)
    .padding(.trailing, 4)
    .frame(minHeight: 52)
    .background(RoundedRectangle(cornerRadius: 16).fill(ExpressSearchStyle.ink))
  }
}
