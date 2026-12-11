// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

/// Case 2, the exact post (Android's `ExactPostHero`; spec/04), as its post page: on the ink the
/// "UGC RESULTS" eyebrow with the Play all / Resume / Watch pill, the post exactly as its Home
/// card, and three static take tiles. Arriving plays `ExpressSearchExactIntro` and then the
/// post's stream; Back from the stream lands here, Back from here goes to the website. A tile
/// grows from its own rectangle into the stream, which opens at that take and then plays #1, #2…
/// without it.
@MainActor
final class ExpressSearchExactModel: ObservableObject, ExpressSearchResultsCase {
  static let expandDuration: TimeInterval = 0.44
  /// How long a cover stays over the page while the stream's sheet slides up over it.
  static let coverHold: TimeInterval = 0.6

  /// A tile growing into the whole page before its stream opens.
  struct Zoom {
    let take: ExpressComment
    let from: CGRect
    var expanded = false
    var opacity: Double = 1
  }

  private(set) weak var page: ExpressSearchResultsModel?
  let answer: ExpressSearchUGC
  let query: String
  let post: ExpressPost?
  let takes: [ExpressComment]
  /// The three columns' takes (nil leaves a column blank). The first take plays behind the
  /// intro and leads the stream; with 4+ takes the tiles are the next three.
  let tileTakes: [ExpressComment?]

  /// Furthest take read, 1-based; 0 before any.
  @Published private(set) var seen: Int
  @Published private(set) var intro: ExpressSearchExactIntroModel?
  @Published private(set) var zoom: Zoom?
  @Published private(set) var aspect: CGFloat?
  // The post page coming into view; hidden until it first does.
  @Published private(set) var headerShown = false
  @Published private(set) var cardShown = false
  @Published private(set) var cardSettled = false
  @Published private(set) var tilesShown = [false, false, false]
  @Published private(set) var tileTravel: CGFloat = 24

  /// Where each column's tile is on the page, for the zoom.
  var tileFrames: [Int: CGRect] = [:]

  private(set) var isStreamOpen = false
  private var isExpanding = false
  private var released = false
  private var hasArrived = false

  init(page: ExpressSearchResultsModel, answer: ExpressSearchUGC) {
    self.page = page
    self.answer = answer
    query = page.query
    post = answer.exactPost
    takes = answer.exactTakes
    seen = answer.lastSeenIndex
    let from = answer.exactTakes.count >= 4 ? 1 : 0
    tileTakes = (0..<3).map { column in
      let index = from + column
      return answer.exactTakes.indices.contains(index) ? answer.exactTakes[index] : nil
    }
    aspect = answer.exactPost?.mediaAspectRatio
    // The intro's first frame goes up now, so the page's circle opens onto it.
    if answer.exactPost != nil {
      intro = ExpressSearchExactIntroModel(exact: self)
    }
    probeAspect()
  }

  // MARK: Pill

  /// Takes in the post, at least as many as there are.
  var total: Int { max(answer.total, takes.count) }

  var pillLabel: String {
    if answer.newConversation { return "Watch" }
    if seen > 0 {
      let of = max(total, seen)
      return "Resume · \(ExpressSearchPageFormat.count(min(seen, of))) / \(ExpressSearchPageFormat.count(of))"
    }
    return "Play all \(ExpressSearchPageFormat.count(total))"
  }

  var pillAccessibility: String? {
    guard !answer.newConversation, seen == 0 else { return nil }
    return "Play all \(ExpressSearchPageFormat.count(total)) reactions"
  }

  /// The top bar's title once the card folds into it: "#Hashtag", else the quoted search.
  var tagTitle: String {
    let hashtag = ExpressSearchPageFormat.hashtagTitle(post?.hashtag)
    return !answer.newConversation && !hashtag.isEmpty ? hashtag : ExpressSearchStyle.quoted(query)
  }

  // MARK: ExpressSearchResultsCase

  func arrive() {
    guard !released else { return }
    // The intro plays every time the page opens, then the post's stream from #1.
    guard let intro else {
      pageArrive()
      return
    }
    intro.start()
  }

  func release() {
    released = true
    intro?.cancel()
    intro = nil
  }

  /// The intro has finished and faded.
  func introFinished() {
    intro = nil
  }

  /// The post page coming into view (after the stream, or when the intro lands here): header
  /// fades, the card settles .96 → 1, the tiles rise 24 staggered 90, the sheet's cards follow.
  /// Android replays this after every stream; here the stream is a page sheet whose dismissal
  /// already shows the page underneath, so it plays the first time only.
  func pageArrive() {
    guard !released, !hasArrived else { return }
    hasArrived = true
    let motion = ExpressSearchPageMotion.isOn
    var instant = Transaction()
    instant.disablesAnimations = true
    withTransaction(instant) {
      headerShown = false
      cardShown = false
      cardSettled = !motion
      tilesShown = [false, false, false]
      tileTravel = motion ? 24 : 0
    }
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.released else { return }
      let reduced = ExpressSearchPageMotion.reduced
      withAnimation(.easeInOut(duration: motion ? 0.3 : reduced)) { self.headerShown = true }
      withAnimation(.easeInOut(duration: reduced)) { self.cardShown = true }
      if motion {
        withAnimation(ExpressSearchPageMotion.decelerate(0.45)) { self.cardSettled = true }
      }
      for q in 0..<3 {
        withAnimation(
          ExpressSearchPageMotion.decelerate(motion ? 0.45 : reduced)
            .delay(motion ? 0.25 + Double(q) * 0.09 : 0)
        ) {
          self.tilesShown[q] = true
        }
      }
    }
    page?.sheetArrive(after: motion ? 0.15 : 0)
  }

  // MARK: Stream

  /// The pill and the card: on from where the reader got to, else from #1.
  func resume() {
    openStream(leadTakeID: nil, resumeAt: answer.newConversation ? 0 : seen)
  }

  /// The post's stream over the page; false when it couldn't open.
  @discardableResult
  func openStream(leadTakeID: String?, resumeAt: Int) -> Bool {
    guard let post, !isStreamOpen, !released, let page, !page.isClosing else { return false }
    let title = answer.newConversation ? ExpressSearchStyle.quoted(query) : nil
    let founder = answer.startedBy
    let opened = page.present { host, presenter in
      host.expressSearchOpenPost(
        post,
        leadTakeID: leadTakeID,
        resumeAt: resumeAt,
        title: title,
        founderID: founder,
        from: presenter
      ) { [weak self] seen, total in
        self?.streamClosed(seen: seen, total: total)
      }
    }
    isStreamOpen = opened
    return opened
  }

  private func streamClosed(seen: Int, total: Int) {
    isStreamOpen = false
    guard !released else { return }
    if seen > 0 {
      if seen > self.seen { self.seen = seen }
      if let post {
        ExpressSearchClient.shared.reportSeen(
          query: query,
          total: max(answer.total, total),
          postID: post.id,
          takeIndex: self.seen
        )
      }
    }
    pageArrive()
  }

  /// The tile grows from its exact rectangle to the whole page (440 ms ease-in-out, corners
  /// 12 → 42), then the stream opens at its take.
  func expandThenOpen(column: Int) {
    guard !isExpanding, !isStreamOpen, !released, let page, !page.isClosing,
      tileTakes.indices.contains(column), let take = tileTakes[column]
    else { return }
    guard ExpressSearchPageMotion.isOn, let from = tileFrames[column] else {
      openStream(leadTakeID: take.id, resumeAt: 0)
      return
    }
    isExpanding = true
    zoom = Zoom(take: take, from: from)
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      withAnimation(ExpressSearchPageMotion.easeInOutAnimation(Self.expandDuration)) {
        self.zoom?.expanded = true
      } completion: { [weak self] in
        guard let self else { return }
        self.isExpanding = false
        let opened = self.openStream(leadTakeID: take.id, resumeAt: 0)
        // The take stays up while the stream's sheet comes over it, then goes.
        Task { [weak self] in
          if opened {
            try? await Task.sleep(nanoseconds: UInt64(Self.coverHold * 1_000_000_000))
          }
          guard let self else { return }
          withAnimation(.easeOut(duration: ExpressSearchPageMotion.reduced)) {
            self.zoom?.opacity = 0
          } completion: { [weak self] in
            self?.zoom = nil
          }
        }
      }
    }
  }

  private func probeAspect() {
    guard aspect == nil, let url = post?.mediaVideoURL else { return }
    Task { [weak self] in
      guard let size = await ExpressVideoDimensions.shared.size(for: url), size.width > 0,
        size.height > 0
      else { return }
      self?.aspect = min(max(size.width / size.height, 0.8), 1.91)
    }
  }
}

// MARK: - Post page

struct ExpressSearchExactPostHero: View {
  @ObservedObject var model: ExpressSearchExactModel
  let width: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      header
        .opacity(model.headerShown ? 1 : 0)
      if let post = model.post {
        card(post)
      }
      if !model.takes.isEmpty {
        tiles
      }
    }
    .padding(EdgeInsets(top: 14, leading: 12, bottom: 40, trailing: 12))
    .frame(width: width, alignment: .leading)
    .background(ExpressSearchStyle.ink)
  }

  /// Eyebrow left (padding 0 8), the wasabi pill right (padding-right 2).
  private var header: some View {
    HStack(spacing: 12) {
      ExpressSearchPageEyebrow(text: "UGC results", color: ExpressSearchStyle.wasabi)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      ExpressSearchPagePill(
        label: model.pillLabel,
        play: true,
        accessibilityText: model.pillAccessibility
      ) {
        model.resume()
      }
    }
    .padding(.trailing, 2)
  }

  /// The post as its Home card; a tap anywhere on it resumes the stream.
  private func card(_ post: ExpressPost) -> some View {
    ExpressSearchExactHomeCard(
      answer: model.answer,
      post: post,
      aspect: model.aspect,
      videos: model.page?.videos
    )
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .overlay {
      // The tap layer speaks for the card.
      Button {
        model.resume()
      } label: {
        Color.clear.contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(post.caption ?? post.title ?? "")
    }
    .opacity(model.cardShown ? 1 : 0)
    .scaleEffect(model.cardSettled ? 1 : 0.96)
  }

  /// Three static take tiles in a 3-column grid: gap 6, 200 tall, radius 12, no "+N".
  private var tiles: some View {
    HStack(spacing: 6) {
      ForEach(0..<3, id: \.self) { column in
        if let take = model.tileTakes[column] {
          Button {
            model.expandThenOpen(column: column)
          } label: {
            ExpressSearchTakeTile(
              take: take,
              style: .post,
              matchedWords: model.answer.matchedWords
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          .buttonStyle(ExpressSearchPagePressStyle())
          .accessibilityAddTraits(.isButton)
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(ExpressSearchPageSpace.name))
          } action: { frame in
            model.tileFrames[column] = frame
          }
          .opacity(model.tilesShown[column] ? 1 : 0)
          .offset(y: model.tilesShown[column] ? 0 : model.tileTravel)
        } else {
          Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .frame(height: 200)
  }
}

/// The post exactly as its Home card (Android's `ExactPostHero.homeCard`), shared with the
/// intro: the caption's matched words marked; a new conversation's media slot shows its first
/// take as a quote with "1 take".
struct ExpressSearchExactHomeCard: View {
  let answer: ExpressSearchUGC
  let post: ExpressPost
  var aspect: CGFloat?
  var videos: ExpressFeedVideoPlayback?
  var markerProgress: CGFloat = 1

  private static let countGrey = Color(expressHex: 0x5A5F5C)

  var body: some View {
    ExpressPostCardView(
      post: post,
      isHidden: false,
      isExpanded: false,
      showsNewTakes: false,
      mediaAspectRatio: aspect,
      videos: quote == nil ? videos : nil,
      matchedWords: answer.matchedWords,
      markerProgress: markerProgress,
      mediaOverride: quote,
      onOpen: {},
      onHide: {},
      onUndo: {},
      onToggleExpanded: {}
    )
  }

  private var quote: AnyView? {
    guard answer.newConversation, let first = answer.exactTakes.first else { return nil }
    return AnyView(
      ZStack(alignment: .topTrailing) {
        ExpressSearchTakeTile(
          take: first,
          style: .post,
          matchedWords: answer.matchedWords,
          textClamp: 5
        )
        Text("1 take")
          .font(ExpressSearchStyle.inter(11.5, 600))
          .foregroundColor(Self.countGrey)
          .padding(.top, 12)
          .padding(.trailing, 12)
      }
    )
  }
}

// MARK: - Overlays

/// Case 2's full-page layers over everything, the top bar included: the intro, and a tile
/// growing into its stream.
struct ExpressSearchExactOverlays: View {
  @ObservedObject var model: ExpressSearchExactModel
  let barHeight: CGFloat
  let size: CGSize

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let intro = model.intro {
        ExpressSearchExactIntro(intro: intro, exact: model, barHeight: barHeight, size: size)
      }
      if let zoom = model.zoom {
        zoomLayer(zoom)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    // Only while something is up; the page underneath takes its own touches otherwise.
    .allowsHitTesting(model.intro != nil || model.zoom != nil)
  }

  private func zoomLayer(_ zoom: ExpressSearchExactModel.Zoom) -> some View {
    let rect = zoom.expanded ? CGRect(origin: .zero, size: size) : zoom.from
    let text = zoom.take.searchPageIsText
    return ZStack {
      text ? ExpressSearchStyle.ink : Color.black
      if !text {
        ExpressSearchPageStill(take: zoom.take)
      }
    }
    .frame(width: rect.width, height: rect.height)
    .clipShape(RoundedRectangle(cornerRadius: zoom.expanded ? 42 : 12))
    .position(x: rect.midX, y: rect.midY)
    .opacity(zoom.opacity)
    .accessibilityHidden(true)
  }
}
