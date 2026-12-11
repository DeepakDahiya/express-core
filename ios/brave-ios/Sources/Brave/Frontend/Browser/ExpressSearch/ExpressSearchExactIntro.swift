// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import BraveUI
import ExpressCore
import SwiftUI
import UIKit

/// Case 2's intro (Android's `ExactIntro`; spec/04 "Intro timeline", reference Exact Post Phone,
/// variant hybrid), ~2.1 s, every time: the post's first take blurred behind everything
/// ("<handle> · now playing"), two faint real posts flicking through while it searches, then the
/// matched post landing as its real Home card with a bump, a wasabi ring ping and glow, the search
/// glyph turning into a check, "FOUND IT" stamping in and the marker sweeping the matched words.
/// The card then shrinks toward the top bar where the hashtag takes its place, the blur clears
/// and the stream opens. Tap anywhere to skip to the stream. If the first take's still isn't
/// ready, the searching stage holds up to 3 s, after which the intro lands on the post page.
@MainActor
final class ExpressSearchExactIntroModel: ObservableObject {
  // Timeline (ms).
  static let cardAt: Double = 620
  static let pingAt: Double = 1000
  static let fold0: Double = 2150
  static let streamAt: Double = fold0 + 200
  static let endAt: Double = fold0 + 650
  static let holdMax: Double = 3000
  /// How long the intro stays under the stream's sheet while it slides up.
  static let coverHold: TimeInterval = 0.6
  static let reducedHold: TimeInterval = 1.2

  private(set) weak var exact: ExpressSearchExactModel?
  let answer: ExpressSearchUGC
  let post: ExpressPost?
  /// The post's first take, behind everything.
  let first: ExpressComment?
  /// Up to two faint real posts while searching.
  let ghosts: [ExpressPost]
  let tagTitle: String

  /// The draw time (ms on the intro's timeline, holds taken out).
  @Published private(set) var time: Double = 0
  /// The searching stage is holding for the first take: only the ghosts move, at this time.
  @Published private(set) var holdTime: Double?
  /// Reduced motion: the found stage at once.
  @Published private(set) var isReduced = false
  @Published private(set) var showsTag = false
  @Published private(set) var opacity: Double = 1

  private(set) var isReady: Bool
  private var started = false
  private var streamRequested = false
  private var done = false
  private var shift: Double = 0
  private let clock = ExpressSearchPageClock()
  private var pending: [Task<Void, Never>] = []

  init(exact: ExpressSearchExactModel) {
    self.exact = exact
    answer = exact.answer
    post = exact.post
    let first = exact.takes.first
    self.first = first
    ghosts = Array(exact.answer.morePosts.prefix(2))
    tagTitle = exact.tagTitle
    isReady = first == nil || first?.searchPageIsText == true
  }

  /// The first take's still is up: the found card may land.
  func stillReady() {
    isReady = true
  }

  /// Plays the intro; it then opens the stream or lands on the post page.
  func start() {
    guard !done, !started else { return }
    started = true
    guard ExpressSearchPageMotion.isOn else {
      startReduced()
      return
    }
    clock.start { [weak self] seconds in
      self?.tick(seconds * 1000) ?? false
    }
  }

  /// Stops at once and takes the intro away (the page is going).
  func cancel() {
    done = true
    clock.stop()
    pending.forEach { $0.cancel() }
    pending = []
  }

  /// Tap anywhere: straight to the stream.
  func skip() {
    guard !done, !streamRequested else { return }
    clock.stop()
    openStream()
  }

  // MARK: Timeline

  private func tick(_ e: Double) -> Bool {
    guard !done else { return false }
    if exact?.page?.isClosing ?? true {
      cancel()
      return false
    }
    // The stream isn't ready when the card would land: keep searching, up to 3 s.
    if !isReady, e >= Self.cardAt {
      if e > Self.holdMax {
        landOnPostPage()
        return false
      }
      holdTime = 160 + (e - 160).truncatingRemainder(dividingBy: 440)
      return true
    }
    if holdTime != nil {
      holdTime = nil
      shift = e - Self.cardAt
    }
    let ee = e - shift
    time = ee
    if ee >= Self.streamAt, !streamRequested { openStream() }
    return ee < Self.endAt
  }

  // MARK: Endings

  private func openStream() {
    streamRequested = true
    guard exact?.openStream(leadTakeID: nil, resumeAt: 0) == true else {
      landOnPostPage()
      return
    }
    // The stream's sheet slides up over the intro; then it goes.
    pending.append(
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(Self.coverHold * 1_000_000_000))
        guard !Task.isCancelled else { return }
        self?.finish(then: nil)
      }
    )
  }

  private func landOnPostPage() {
    guard !done else { return }
    clock.stop()
    finish { [weak self] in self?.exact?.pageArrive() }
  }

  private func finish(then: (() -> Void)?) {
    guard !done else { return }
    done = true
    clock.stop()
    pending.forEach { $0.cancel() }
    pending = []
    then?()
    withAnimation(.easeOut(duration: ExpressSearchPageMotion.reduced)) {
      opacity = 0
    } completion: { [weak self] in
      self?.exact?.introFinished()
    }
  }

  /// Reduced motion: no searching stage; the found card crossfades in, then the stream.
  private func startReduced() {
    isReduced = true
    let startedAt = Date()
    pending.append(
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(Self.reducedHold * 1_000_000_000))
        while !Task.isCancelled {
          guard let self, !self.done else { return }
          let waited = Date().timeIntervalSince(startedAt)
          if self.isReady, waited >= Self.reducedHold {
            self.showsTag = true
            self.openStream()
            return
          }
          if !self.isReady, waited > Self.holdMax / 1000 {
            self.landOnPostPage()
            return
          }
          try? await Task.sleep(nanoseconds: 100_000_000)
        }
      }
    )
  }

  // MARK: Frame values

  /// Everything the intro draws at its current time.
  struct Frame {
    var ghosts: [(alpha: Double, y: Double)] = []
    var stageAlpha: Double = 0
    var stageX: Double = 0
    var stageY: Double = 0
    var stageScale: Double = 1
    var ringOut: Double = 0
    var ringAlpha: Double = 0
    var ringRadius: Double = 12
    var glowRadius: Double = 0
    var glowAlpha: Double = 0
    var checkScale: Double = 0
    var glyphInk = false
    var check: Double = 0
    var foundScale: Double = 0.7
    var foundAlpha: Double = 0
    var sweep: Double = 1
    var nowPlaying: Double = 0
    var blurred: Double = 1
    var tag: Double = 0
  }

  var frame: Frame {
    if isReduced {
      var f = Frame()
      f.ghosts = ghosts.map { _ in (0, 40) }
      f.stageAlpha = 1
      f.checkScale = 1
      f.glyphInk = true
      f.check = 1
      f.foundScale = 1
      f.foundAlpha = 1
      f.nowPlaying = 1
      f.tag = showsTag ? 1 : 0
      return f
    }
    if let holdTime {
      // Holding: only the ghosts pass, over the stage as it was before the card.
      var f = Self.draw(Self.cardAt - 1, ghostCount: ghosts.count)
      f.ghosts = Self.ghostValues(holdTime, count: ghosts.count)
      return f
    }
    return Self.draw(time, ghostCount: ghosts.count)
  }

  private static func draw(_ ee: Double, ghostCount: Int) -> Frame {
    let m = ExpressSearchPageMotion.self
    var f = Frame()
    f.ghosts = ghostValues(ee, count: ghostCount)
    let fold = m.eio((ee - fold0) / 420)
    f.stageAlpha = m.cl((ee - cardAt) / 160) * (1 - m.cl((ee - fold0 - 60) / 260))
    f.stageX = -78 * fold
    f.stageY = (1 - m.eo((ee - cardAt) / 380)) * 60 - 236 * fold
    f.stageScale = (0.9 + 0.1 * m.ob((ee - cardAt) / 420)) * (1 - 0.62 * fold)
    // Found: ring ping and glow, the glyph turning into a check, FOUND IT, the marker.
    let ping = m.eo((ee - pingAt) / 600)
    let glow = m.cl((ee - pingAt) / 900)
    let pinged = ee >= pingAt
    f.ringOut = pinged ? 2 + 20 * ping : 0
    f.ringAlpha = pinged ? 0.95 * (1 - m.cl((ee - pingAt) / 600)) : 0
    f.ringRadius = 12 + 20 * ping
    f.glowRadius = 30 * (1 - glow)
    f.glowAlpha = pinged ? 0.45 * (1 - glow) : 0
    f.checkScale = m.ob((ee - pingAt) / 380)
    f.glyphInk = pinged
    f.check = pinged ? m.eo((ee - pingAt) / 400) : 0
    f.foundScale = 0.7 + 0.3 * m.ob((ee - 1040) / 380)
    f.foundAlpha = m.cl((ee - 1040) / 150)
    f.sweep = m.eio((ee - 1250) / 380)
    f.nowPlaying = m.cl((ee - 1500) / 300) * (1 - m.cl((ee - fold0) / 250))
    f.blurred = 1 - m.cl((ee - fold0) / 450)
    f.tag = m.cl((ee - fold0 - 200) / 300)
    return f
  }

  /// Ghost j passes 160 + 210j → +230: rising 40 → −50, fading in and out to .75.
  private static func ghostValues(_ e: Double, count: Int) -> [(alpha: Double, y: Double)] {
    let m = ExpressSearchPageMotion.self
    return (0..<count).map { j in
      let a = 160 + Double(j) * 210
      let p = m.cl((e - a) / 230)
      let visible = e >= a && e < a + 230
      return (visible ? sin(.pi * p) * 0.75 : 0, 40 - 90 * m.eio(p))
    }
  }
}

// MARK: - View

struct ExpressSearchExactIntro: View {
  @ObservedObject var intro: ExpressSearchExactIntroModel
  let exact: ExpressSearchExactModel
  let barHeight: CGFloat
  let size: CGSize

  @State private var appeared = false

  private static let dim = Color(red: 12 / 255, green: 14 / 255, blue: 13 / 255).opacity(0.55)

  var body: some View {
    let f = intro.frame
    // Where the card lands: 280 down an 893-tall screen on the reference phone; the ghosts pass
    // 26 below that.
    let stageTop = (size.height * 280 / 893).rounded()
    ZStack(alignment: .topLeading) {
      ExpressSearchStyle.ink
      if let first = intro.first, !first.searchPageIsText {
        // The first take: sharp underneath, blurred and dimmed on top until the handoff.
        ExpressSearchPageStill(take: first, onReady: { intro.stillReady() })
          .frame(width: size.width, height: size.height)
        ZStack {
          ExpressSearchStyle.ink
          ExpressSearchPageStill(take: first, blur: 22)
          Self.dim
        }
        .frame(width: size.width, height: size.height)
        .opacity(f.blurred)
        nowPlaying(first)
          .frame(width: size.width, height: size.height - 64, alignment: .bottom)
          .opacity(f.nowPlaying)
      }
      ForEach(Array(intro.ghosts.enumerated()), id: \.offset) { j, post in
        let values = f.ghosts.indices.contains(j) ? f.ghosts[j] : (alpha: 0, y: 40)
        ExpressSearchIntroGhost(post: post)
          .frame(width: max(1, size.width - 24))
          .scaleEffect(0.94)
          .offset(x: 12, y: stageTop + 26 + values.y)
          .opacity(values.alpha)
      }
      stage(f)
        .frame(width: max(1, size.width - 24))
        .scaleEffect(f.stageScale, anchor: .top)
        .offset(x: 12 + f.stageX, y: stageTop + f.stageY)
        .opacity(f.stageAlpha)
      tagRow
        .opacity(f.tag)
      // Tap anywhere: straight to the stream.
      Color.clear
        .contentShape(Rectangle())
        .onTapGesture { intro.skip() }
        .accessibilityElement()
        .accessibilityLabel("Found it")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { intro.skip() }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .clipped()
    .opacity(intro.opacity * (appeared ? 1 : 0))
    .onAppear {
      withAnimation(.easeOut(duration: 0.15)) { appeared = true }
    }
  }

  /// "<handle> · now playing", centred 64 above the bottom: face 20, gap 7.
  private func nowPlaying(_ first: ExpressComment) -> some View {
    HStack(spacing: 7) {
      ExpressSearchPageFace(url: first.avatarURL, size: 20, ring: true)
      Text("\(first.searchPageHandle) · now playing")
        .font(ExpressSearchStyle.inter(12, 500))
        .foregroundColor(ExpressSearchStyle.captionOnVideo)
        .lineLimit(1)
    }
    .accessibilityHidden(true)
  }

  /// The found post: the "FOUND IT" row (padding 0 8, gap 6) over the Home card, gap 12.
  private func stage(_ f: ExpressSearchExactIntroModel.Frame) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        ZStack {
          Circle()
            .fill(ExpressSearchStyle.wasabi)
            .scaleEffect(f.checkScale)
          ExpressSearchPageCheckGlyph(
            size: 12,
            color: f.glyphInk ? ExpressSearchStyle.ink : ExpressSearchStyle.wasabi,
            check: f.check
          )
        }
        .frame(width: 16, height: 16)
        Text("FOUND IT")
          .font(ExpressSearchStyle.inter(13, 700))
          .tracking(13 * 0.08)
          .foregroundColor(ExpressSearchStyle.wasabi)
          .lineLimit(1)
          .fixedSize()
          .scaleEffect(f.foundScale, anchor: .leading)
          .opacity(f.foundAlpha)
      }
      .padding(.horizontal, 8)
      if let post = intro.post {
        ExpressSearchExactHomeCard(
          answer: intro.answer,
          post: post,
          aspect: exact.aspect,
          markerProgress: CGFloat(f.sweep)
        )
        .allowsHitTesting(false)
        .background { ping(f) }
      }
    }
    .accessibilityHidden(true)
  }

  /// The found card's ping, beyond the card: a soft wasabi glow and a thin wasabi ring pinging
  /// out from it.
  private func ping(_ f: ExpressSearchExactIntroModel.Frame) -> some View {
    ZStack {
      if f.glowAlpha > 0, f.glowRadius > 0.5 {
        RoundedRectangle(cornerRadius: 12)
          .fill(ExpressSearchStyle.wasabi)
          .blur(radius: f.glowRadius * 0.58)
          .opacity(f.glowAlpha)
      }
      if f.ringAlpha > 0, f.ringOut > 0 {
        // A 2-wide border whose outer edge sits ringOut outside the card.
        RoundedRectangle(cornerRadius: f.ringRadius)
          .stroke(ExpressSearchStyle.wasabi, lineWidth: 2)
          .padding(-(f.ringOut - 1))
          .opacity(f.ringAlpha)
      }
    }
    .allowsHitTesting(false)
  }

  /// The top bar's row as the stream shows it: Back arrow (40 × 44) and the hashtag, Inter 600
  /// 17/22 white.
  private var tagRow: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      HStack(spacing: 6) {
        ExpressSearchIntroArrow()
          .frame(width: 40, height: 44)
        Text(intro.tagTitle)
          .font(ExpressSearchStyle.inter(17, 600))
          .foregroundColor(.white)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.leading, 6)
      .padding(.trailing, 12)
      .frame(height: 52)
    }
    .frame(width: size.width, height: barHeight)
    .accessibilityHidden(true)
  }
}

/// A faint real post while searching: face 16 + author, one line of caption, its 201-tall
/// picture, on a white card (radius 12, padding 10).
private struct ExpressSearchIntroGhost: View {
  let post: ExpressPost

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        ExpressAvatarView(url: post.avatarURL, size: 16)
        Text(post.authorName)
          .font(ExpressSearchStyle.inter(12, 400))
          .foregroundColor(Color(expressHex: 0x676767))
          .lineLimit(1)
      }
      .frame(height: 16)
      Text(post.caption ?? "")
        .font(ExpressSearchStyle.inter(14, 400))
        .foregroundColor(Color(expressHex: 0x111111))
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 10)
      Color(expressHex: 0xDCDAD2)
        .frame(height: 201)
        .overlay {
          if let url = post.mediaImageURL {
            WebImageReader(url: url) { image in
              if let image {
                Image(uiImage: image).resizable().scaledToFill()
              } else {
                Color.clear
              }
            }
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.top, 10)
    }
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
    .accessibilityHidden(true)
  }
}

/// The stream's Back arrow: 24, white, 2 stroke, round caps.
private struct ExpressSearchIntroArrow: View {
  var body: some View {
    Canvas { context, canvas in
      let s: CGFloat = 1
      let ox = (canvas.width - 24) / 2
      let oy = (canvas.height - 24) / 2
      var arrow = Path()
      arrow.move(to: CGPoint(x: ox + 20 * s, y: oy + 12 * s))
      arrow.addLine(to: CGPoint(x: ox + 4 * s, y: oy + 12 * s))
      arrow.move(to: CGPoint(x: ox + 10 * s, y: oy + 6 * s))
      arrow.addLine(to: CGPoint(x: ox + 4 * s, y: oy + 12 * s))
      arrow.addLine(to: CGPoint(x: ox + 10 * s, y: oy + 18 * s))
      context.stroke(
        arrow,
        with: .color(.white),
        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
      )
    }
    .accessibilityHidden(true)
  }
}
