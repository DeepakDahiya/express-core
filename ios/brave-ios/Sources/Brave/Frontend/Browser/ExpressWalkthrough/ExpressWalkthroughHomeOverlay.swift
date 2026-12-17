// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UIKit

/// What the Home's walkthrough layer shows, set by `ExpressWalkthroughHome`. Rects are in window
/// coordinates, which the layer draws in.
@MainActor
final class ExpressWalkthroughHomeModel: ObservableObject {
  /// Step 1: the search bar spotlit, the card hanging under it.
  struct SearchStage: Equatable {
    var hole: CGRect
  }

  /// Step 3: the featured post spotlit, the hero card above it, a dot on its media.
  struct PostStage: Equatable {
    var hole: CGRect
    var tapAnchor: CGPoint
    /// The card keeps 8 pt below this (the status bar), on a post with no room above it.
    var visibleTop: CGFloat
  }

  /// Step 2's touch dot, travelling up with the scroll.
  struct ScrollDot: Equatable {
    var appearsAt: Date
    var fade: Double
    var from: CGPoint
    var to: CGPoint
  }

  enum Stage: Equatable {
    case clear
    case search(SearchStage)
    case post(PostStage)
  }

  @Published var stage: Stage = .clear
  /// A new id per showing, so a step shown again replays its entrance.
  @Published var stageID = UUID()
  @Published var scrollDot: ScrollDot?
  /// Step 1's ring does its one wider pulse from here.
  @Published var acknowledgedAt: Date?
  /// The first moments of a step: nothing answers a touch.
  @Published var touchLocked = false

  var onSearchAnswer: (String) -> Void = { _ in }
  var onDiveIn: (String) -> Void = { _ in }
  var onPickAnother: () -> Void = {}
  /// A tap on the layer outside the card, in window coordinates: the spotlit target's zones.
  var onTap: (CGPoint) -> Void = { _ in }
}

/// The Home's walkthrough layer, over the whole window, the toolbars included. It takes every
/// touch: the reader can only answer the prompt, and a tap on the spotlit target is an answer.
struct ExpressWalkthroughHomeOverlay: View {
  @ObservedObject var model: ExpressWalkthroughHomeModel

  var body: some View {
    ZStack(alignment: .topLeading) {
      tapCatcher
      stageLayer
      dotLayer
      if model.touchLocked {
        // Holds the prompt's own buttons too, until the reader has read it.
        Color.clear
          .contentShape(Rectangle())
          .onTapGesture {}
          .accessibilityHidden(true)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .ignoresSafeArea()
  }

  private var tapCatcher: some View {
    Color.clear
      .contentShape(Rectangle())
      .onTapGesture(coordinateSpace: .local) { point in
        model.onTap(point)
      }
      .accessibilityHidden(true)
  }

  @ViewBuilder private var stageLayer: some View {
    switch model.stage {
    case .clear:
      EmptyView()
    case .search(let stage):
      ExpressWalkthroughSearchStep(
        stage: stage,
        acknowledgedAt: model.acknowledgedAt,
        onAnswer: model.onSearchAnswer
      )
      .id(model.stageID)
      .transition(.opacity)
    case .post(let stage):
      ExpressWalkthroughPostStep(
        stage: stage,
        onDiveIn: model.onDiveIn,
        onPickAnother: model.onPickAnother
      )
      .id(model.stageID)
      .transition(.opacity)
    }
  }

  @ViewBuilder private var dotLayer: some View {
    if let dot = model.scrollDot {
      ExpressWalkthroughScrollDot(dot: dot)
        .transition(.opacity)
    }
  }
}

// MARK: - Step 1

/// The search bar spotlit, pulsing, with the light sweeping across it; the card hangs 14 pt
/// below it, its caret pointing up.
private struct ExpressWalkthroughSearchStep: View {
  let stage: ExpressWalkthroughHomeModel.SearchStage
  let acknowledgedAt: Date?
  let onAnswer: (String) -> Void

  @AccessibilityFocusState private var primaryFocused: Bool

  private var radius: CGFloat { stage.hole.height / 2 }

  var body: some View {
    let hole = stage.hole
    ZStack(alignment: .topLeading) {
      ExpressWalkthroughSpotlight(hole: hole, radius: radius)
        .expressWalkthroughFadeIn(
          delay: ExpressWalkthroughMotion.s1CardInStart,
          duration: ExpressWalkthroughMotion.s1CardIn
        )
      ExpressWalkthroughPulseRing(target: hole, radius: radius, acknowledgedAt: acknowledgedAt)
        .expressWalkthroughFadeIn(
          delay: ExpressWalkthroughMotion.s1CardInStart,
          duration: ExpressWalkthroughMotion.s1CardIn
        )
      ExpressWalkthroughSweep(
        target: hole,
        radius: radius,
        bandAlpha: 0.45,
        start: ExpressWalkthroughMotion.s1SweepStart,
        end: ExpressWalkthroughMotion.s1SweepEnd
      )
      card
        .frame(width: hole.width)
        .modifier(
          ExpressWalkthroughCardIn(delay: ExpressWalkthroughMotion.s1CardInStart, fromBottom: false)
        )
        .offset(x: hole.minX, y: hole.maxY + 14)
    }
    .onAppear(perform: announce)
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 0) {
      ExpressWalkthroughWordReveal(
        text: Copy.title,
        size: 18,
        tracking: -0.01,
        lineHeight: 22,
        start: ExpressWalkthroughMotion.s1TitleStart
      )
      .padding(.trailing, 5)
      VStack(alignment: .leading, spacing: 4) {
        Text(Copy.line)
          .font(.system(size: 13))
          .foregroundColor(ExpressWalkthroughColors.text78)
        Text(Copy.features)
          .font(.system(size: 12.5))
          .foregroundColor(ExpressWalkthroughColors.text56)
      }
      .padding(.top, 8)
      .expressWalkthroughFadeIn(delay: ExpressWalkthroughMotion.s1SubStart)
      hero
        .padding(.top, 12)
        .expressWalkthroughFadeIn(
          delay: ExpressWalkthroughMotion.s1HeroStart,
          rise: ExpressWalkthroughMotion.rise
        )
      HStack(spacing: 4) {
        Spacer(minLength: 0)
        ExpressWalkthroughTextButton(title: Copy.skip, color: ExpressWalkthroughColors.text68) {
          onAnswer("skip")
        }
        ExpressWalkthroughPrimaryButton(title: Copy.reveal) { onAnswer("reveal") }
          .accessibilityFocused($primaryFocused)
      }
      .padding(.top, 6)
      .expressWalkthroughFadeIn(delay: ExpressWalkthroughMotion.s1ButtonsStart)
    }
    .padding(.leading, 16)
    .padding(.top, 16)
    .padding(.trailing, 14)
    .padding(.bottom, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .onTapGesture { onAnswer("card") }
    .expressWalkthroughCard(caretX: 31)
    .accessibilityElement(children: .contain)
  }

  /// The hero tile: the reels icon and "The Best Reactions On Everything You Love", inside the
  /// travelling outline and its glow.
  private var hero: some View {
    ExpressWalkthroughHeroOutline(radius: 14, glow: 22) {
      HStack(spacing: 12) {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(ExpressWalkthroughColors.wasabi)
          .frame(width: 36, height: 36)
          .overlay(ExpressWalkthroughIcon.Reels().frame(width: 24, height: 24))
        VStack(alignment: .leading, spacing: 3) {
          ExpressWalkthroughEyebrow(text: Copy.eyebrow)
          Text(Copy.hero)
            .font(.system(size: 17, weight: .medium))
            .tracking(17 * -0.01)
            .foregroundColor(ExpressWalkthroughColors.warmWhite)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.leading, 12)
      .padding(.vertical, 14)
      .padding(.trailing, 14)
      .background(
        RoundedRectangle(cornerRadius: 13, style: .continuous)
          .fill(ExpressWalkthroughColors.heroInner)
      )
    }
    .accessibilityElement(children: .combine)
  }

  /// Screen readers hear the card, then land on its primary button. Moving their focus is
  /// deliberate: the layer hides the rest of the window from them.
  private func announce() {
    let text = [Copy.title, Copy.line, Copy.features, Copy.eyebrow, Copy.hero].joined(separator: ". ")
    UIAccessibility.post(notification: .announcement, argument: text)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { primaryFocused = true }
  }

  /// Android's strings, word for word.
  private enum Copy {
    static let title = "The Internet, Upgraded"
    static let line = "Your web browser just levelled up"
    static let features = "Web search · AI answers · Private"
    static let eyebrow = "A NEW CONTENT FORMAT"
    static let hero = "The Best Reactions On Everything You Love"
    static let skip = "Skip"
    static let reveal = "Reveal it"
  }
}

// MARK: - Step 2

/// A soft touch dot travelling up the screen with the feed's scroll, to show the gesture: in over
/// the moments before it, up with it, out over 300 ms after (the reference's x 300, y 720 to
/// 420, on a screen 402 wide and 893 tall).
private struct ExpressWalkthroughScrollDot: View {
  let dot: ExpressWalkthroughHomeModel.ScrollDot

  var body: some View {
    TimelineView(.animation) { timeline in
      let state = self.state(at: timeline.date)
      ExpressWalkthroughTouchDot(size: 44, fill: 0.55)
        .opacity(state.alpha)
        .offset(x: state.center.x - 22, y: state.center.y - 22)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }

  private func state(at date: Date) -> (center: CGPoint, alpha: Double) {
    let elapsed = date.timeIntervalSince(dot.appearsAt)
    let scroll = ExpressWalkthroughMotion.s2Scroll
    if elapsed < 0 { return (dot.from, 0) }
    if elapsed < dot.fade {
      return (dot.from, ExpressWalkthroughMotion.easeOut(elapsed / dot.fade))
    }
    let moving = elapsed - dot.fade
    if moving < scroll {
      let k = ExpressWalkthroughMotion.easeInOut(moving / scroll)
      return (
        CGPoint(x: dot.from.x, y: dot.from.y + (dot.to.y - dot.from.y) * k),
        1
      )
    }
    let out = (moving - scroll) / ExpressWalkthroughMotion.s2DotOut
    return (dot.to, max(0, 1 - ExpressWalkthroughMotion.easeInOut(out)))
  }
}

// MARK: - Step 3

/// The featured post spotlit, pulsing, the light sweeping across it once; the hero card rises in
/// 14 pt above it, and a touch dot pulses over its media.
private struct ExpressWalkthroughPostStep: View {
  let stage: ExpressWalkthroughHomeModel.PostStage
  let onDiveIn: (String) -> Void
  let onPickAnother: () -> Void

  @State private var cardHeight: CGFloat = 0
  @AccessibilityFocusState private var primaryFocused: Bool

  private static let radius: CGFloat = 4

  var body: some View {
    let hole = stage.hole
    // On a post that leaves no room above it, the card keeps clear of the status bar.
    let top = max(hole.minY - 14 - cardHeight, stage.visibleTop + 8)
    ZStack(alignment: .topLeading) {
      ExpressWalkthroughSpotlight(hole: hole, radius: Self.radius)
        .expressWalkthroughFadeIn(delay: 0, duration: ExpressWalkthroughMotion.s3RingIn)
      ExpressWalkthroughPulseRing(target: hole, radius: Self.radius)
        .expressWalkthroughFadeIn(delay: 0, duration: ExpressWalkthroughMotion.s3RingIn)
      ExpressWalkthroughSweep(
        target: hole,
        radius: Self.radius,
        bandAlpha: 0.35,
        start: ExpressWalkthroughMotion.s3SweepStart,
        end: ExpressWalkthroughMotion.s3SweepEnd
      )
      ExpressWalkthroughTapDot()
        .offset(x: stage.tapAnchor.x - 22, y: stage.tapAnchor.y - 22)
      card
        .frame(width: hole.width)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
        .modifier(
          ExpressWalkthroughCardIn(delay: ExpressWalkthroughMotion.s3CardInStart, fromBottom: true)
        )
        .opacity(cardHeight > 0 ? 1 : 0)
        .offset(x: hole.minX, y: top)
    }
    .onAppear(perform: announce)
  }

  private var card: some View {
    ExpressWalkthroughHeroOutline(radius: 16) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(ExpressWalkthroughColors.wasabi)
            .frame(width: 28, height: 28)
            .overlay(ExpressWalkthroughIcon.Reactions().frame(width: 22, height: 22))
          ExpressWalkthroughEyebrow(text: Copy.eyebrow)
        }
        ExpressWalkthroughWordReveal(
          text: Copy.title,
          size: 21,
          tracking: -0.02,
          lineHeight: 26,
          start: ExpressWalkthroughMotion.s3TitleStart
        )
        .padding(.trailing, 6)
        .padding(.top, 12)
        Text(Copy.line)
          .font(.system(size: 13.5))
          .foregroundColor(ExpressWalkthroughColors.text72)
          .padding(.top, 4)
          .expressWalkthroughFadeIn(delay: ExpressWalkthroughMotion.s3SubStart)
        HStack(spacing: 6) {
          Spacer(minLength: 0)
          ExpressWalkthroughTextButton(
            title: Copy.pickAnother,
            color: ExpressWalkthroughColors.text70,
            action: onPickAnother
          )
          ExpressWalkthroughPrimaryButton(title: Copy.diveIn) { onDiveIn("dive_in") }
            .accessibilityFocused($primaryFocused)
        }
        .padding(.top, 6)
        .expressWalkthroughFadeIn(delay: ExpressWalkthroughMotion.s3ButtonsStart)
      }
      .padding(.leading, 16)
      .padding(.top, 14)
      .padding(.trailing, 14)
      .padding(.bottom, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 15, style: .continuous).fill(ExpressWalkthroughColors.ink)
      )
    }
    .contentShape(Rectangle())
    .onTapGesture { onDiveIn("card") }
    .expressWalkthroughCard(heroGlow: true, drawsBackground: false)
    .accessibilityElement(children: .contain)
  }

  private func announce() {
    let text = [Copy.title, Copy.line, Copy.eyebrow].joined(separator: ". ")
    UIAccessibility.post(notification: .announcement, argument: text)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { primaryFocused = true }
  }

  /// Android's strings, word for word.
  private enum Copy {
    static let eyebrow = "SEE WHAT EVERYONE IS SAYING"
    static let title = "The Best User Reactions"
    static let line = "From all over the internet"
    static let pickAnother = "Pick another post"
    static let diveIn = "Dive in"
  }
}

/// A touch dot over the post's play button (its media's centre): it fades in, then dims to half
/// and shrinks to 86% and back, every 1.3 s. Still with Reduce Motion.
private struct ExpressWalkthroughTapDot: View {
  @State private var visible = false
  @State private var pulsing = false

  var body: some View {
    ExpressWalkthroughTouchDot(size: 44, fill: 0.55)
      .scaleEffect(pulsing ? 0.86 : 1)
      .opacity(visible ? (pulsing ? 0.5 : 1) : 0)
      .onAppear {
        guard !ExpressWalkthroughMotion.reduced else {
          visible = true
          return
        }
        withAnimation(
          ExpressWalkthroughMotion.easeOut.animation(0.3).delay(ExpressWalkthroughMotion.s3DotInStart)
        ) {
          visible = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + ExpressWalkthroughMotion.s3DotInStart + 0.3) {
          withAnimation(
            ExpressWalkthroughMotion.cssEaseInOut.animation(ExpressWalkthroughMotion.s3TapDot / 2)
              .repeatForever(autoreverses: true)
          ) {
            pulsing = true
          }
        }
      }
  }
}
