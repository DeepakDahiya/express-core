// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI

/// The warm-white sheet under every hero (Android's `SearchSheet`; spec/00 "Sheet"): top corners
/// 24, a soft shadow up over the ink, an optional eyebrow, a title, then the posts as the exact
/// Home feed cards (`ExpressPostCardView`), autoplaying their videos like Home. It scrolls with
/// the page. The cards rise in when the case says (`arrive(after:)`), and the matched words then
/// sweep their marker in.
@MainActor
final class ExpressSearchSheetModel: ObservableObject {
  /// When the cards rise in.
  struct Arrival: Equatable {
    let id: Int
    let startedAt: Date
    let delay: TimeInterval
    let motion: Bool
  }

  /// Android's `sheetArrive`: cards staggered 110, 520 ease-out over 36.
  static let stagger: TimeInterval = 0.11
  static let duration: TimeInterval = 0.52
  static let travel: CGFloat = 36
  static let markerDuration: TimeInterval = 0.42
  /// Only the cards that can be on screen when they arrive rise in (Android animates its
  /// attached cards); the rest are simply there when scrolled to.
  static let risingCards = 6

  weak var page: ExpressSearchResultsModel?

  @Published private(set) var eyebrow: String?
  @Published private(set) var title = ""
  @Published private(set) var posts: [ExpressPost] = []
  /// The matched search words to mark in captions (case 3); empty for none.
  @Published private(set) var markWords: [String] = []
  /// "Not interested" here only hides the card for this page.
  @Published private(set) var hiddenIDs: Set<String> = []
  @Published private(set) var expandedIDs: Set<String> = []
  /// Probed video shapes, as Home does for posts without one.
  @Published private(set) var aspects: [String: CGFloat] = [:]
  @Published private(set) var arrival: Arrival?

  private var arrivals = 0

  /// Shown unless there's neither a title nor a post.
  var isVisible: Bool { !(posts.isEmpty && title.isEmpty) }

  func bind(eyebrow: String?, title: String, posts: [ExpressPost], markWords: [String]) {
    self.eyebrow = eyebrow
    self.title = title
    self.posts = posts
    self.markWords = markWords
    hiddenIDs = []
    expandedIDs = []
    probeVideoShapes(posts)
  }

  /// The cards rise in after `delay` (with reduced motion they crossfade).
  func arrive(after delay: TimeInterval) {
    arrivals += 1
    arrival = Arrival(
      id: arrivals,
      startedAt: Date(),
      delay: max(0, delay),
      motion: ExpressSearchPageMotion.isOn
    )
  }

  func aspect(for post: ExpressPost) -> CGFloat? {
    post.mediaAspectRatio ?? aspects[post.id]
  }

  func hide(_ id: String) {
    hiddenIDs.insert(id)
  }

  func undoHide(_ id: String) {
    hiddenIDs.remove(id)
  }

  func toggleExpanded(_ id: String) {
    if expandedIDs.contains(id) {
      expandedIDs.remove(id)
    } else {
      expandedIDs.insert(id)
    }
  }

  private func probeVideoShapes(_ posts: [ExpressPost]) {
    let unknown = posts.compactMap { post -> (String, URL)? in
      guard post.mediaAspectRatio == nil, aspects[post.id] == nil, let url = post.mediaVideoURL
      else { return nil }
      return (post.id, url)
    }
    guard !unknown.isEmpty else { return }
    Task { [weak self] in
      var found: [String: CGFloat] = [:]
      await withTaskGroup(of: (String, CGSize?).self) { group in
        for (id, url) in unknown {
          group.addTask { (id, await ExpressVideoDimensions.shared.size(for: url)) }
        }
        for await (id, size) in group {
          if let size, size.width > 0, size.height > 0 {
            found[id] = min(max(size.width / size.height, 0.8), 1.91)
          }
        }
      }
      guard let self, !found.isEmpty else { return }
      self.aspects.merge(found) { _, new in new }
    }
  }
}

struct ExpressSearchSheet: View {
  @ObservedObject var model: ExpressSearchSheetModel
  let page: ExpressSearchResultsModel

  private static let eyebrowGrey = Color(expressHex: 0x6F726F)

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
        .padding(.horizontal, 4)
      LazyVStack(spacing: 4) {
        ForEach(Array(model.posts.enumerated()), id: \.offset) { index, post in
          ExpressSearchSheetSlot(sheet: model, index: index) { marker in
            card(post, marker: marker)
          }
          .id("\(index)-\(post.id)")
        }
      }
      .padding(.top, 12)
    }
    .padding(EdgeInsets(top: 18, leading: 12, bottom: 32, trailing: 12))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
        .fill(ExpressSearchStyle.warmWhite)
        // 0 -6px 18px rgba(0,0,0,.18)
        .shadow(color: .black.opacity(0.18), radius: 9, x: 0, y: -6)
    )
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let eyebrow = model.eyebrow {
        Text(eyebrow.uppercased())
          .font(ExpressSearchStyle.inter(11.5, 600))
          .tracking(11.5 * 0.08)
          .foregroundColor(Self.eyebrowGrey)
          .lineLimit(1)
      }
      if !model.title.isEmpty {
        Text(model.title)
          .font(ExpressSearchStyle.inter(20, 700))
          .tracking(-0.02 * 20)
          .lineSpacing(max(0, 25 - ExpressSearchStyle.uiInter(20, 700).lineHeight))
          .foregroundColor(ExpressSearchStyle.ink)
          .padding(.top, 3)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }

  private func card(_ post: ExpressPost, marker: CGFloat) -> some View {
    ExpressSearchSheetCard(
      markerProgress: marker,
      post: post,
      isHidden: model.hiddenIDs.contains(post.id),
      isExpanded: model.expandedIDs.contains(post.id),
      aspect: model.aspect(for: post),
      videos: page.videos,
      markWords: model.markWords,
      onOpen: { page.openSheetPost(post) },
      onHide: { model.hide(post.id) },
      onUndo: { model.undoHide(post.id) },
      onToggleExpanded: { model.toggleExpanded(post.id) }
    )
  }
}

/// A Home card whose caption marker can be animated (the sweep after the card rises).
private struct ExpressSearchSheetCard: View, Animatable {
  var markerProgress: CGFloat
  let post: ExpressPost
  let isHidden: Bool
  let isExpanded: Bool
  let aspect: CGFloat?
  let videos: ExpressFeedVideoPlayback
  let markWords: [String]
  let onOpen: () -> Void
  let onHide: () -> Void
  let onUndo: () -> Void
  let onToggleExpanded: () -> Void

  var animatableData: CGFloat {
    get { markerProgress }
    set { markerProgress = newValue }
  }

  var body: some View {
    ExpressPostCardView(
      post: post,
      isHidden: isHidden,
      isExpanded: isExpanded,
      showsNewTakes: false,
      mediaAspectRatio: aspect,
      videos: videos,
      matchedWords: markWords,
      markerProgress: markerProgress,
      onOpen: onOpen,
      onOpenRail: onOpen,
      onHide: onHide,
      onUndo: onUndo,
      onToggleExpanded: onToggleExpanded
    )
  }
}

/// One card's place on the sheet: hidden until its arrival, then rising 36 with a 520 ms
/// ease-out (crossfading with reduced motion), the marker sweeping in halfway through.
private struct ExpressSearchSheetSlot<Content: View>: View {
  @ObservedObject var sheet: ExpressSearchSheetModel
  let index: Int
  let content: (CGFloat) -> Content

  @State private var shown: Bool
  @State private var marker: CGFloat
  @State private var travel: CGFloat

  init(sheet: ExpressSearchSheetModel, index: Int, @ViewBuilder content: @escaping (CGFloat) -> Content) {
    self.sheet = sheet
    self.index = index
    self.content = content
    let waits = index < ExpressSearchSheetModel.risingCards && Self.isPending(sheet.arrival, index: index)
    _shown = State(initialValue: !waits)
    _marker = State(initialValue: waits && (sheet.arrival?.motion ?? ExpressSearchPageMotion.isOn) ? 0 : 1)
    _travel = State(initialValue: waits && (sheet.arrival?.motion ?? ExpressSearchPageMotion.isOn) ? ExpressSearchSheetModel.travel : 0)
  }

  var body: some View {
    content(marker)
      .opacity(shown ? 1 : 0)
      .offset(y: shown ? 0 : travel)
      .onAppear {
        if let arrival = sheet.arrival { play(arrival, reset: false) }
      }
      .onChange(of: sheet.arrival) { _, arrival in
        if let arrival { play(arrival, reset: true) }
      }
  }

  /// No arrival yet, or this card's turn hasn't come.
  private static func isPending(_ arrival: ExpressSearchSheetModel.Arrival?, index: Int) -> Bool {
    guard let arrival else { return true }
    return Date().timeIntervalSince(arrival.startedAt) < start(arrival, index: index)
  }

  private static func start(_ arrival: ExpressSearchSheetModel.Arrival, index: Int) -> TimeInterval {
    arrival.delay + (arrival.motion ? Double(index) * ExpressSearchSheetModel.stagger : 0)
  }

  private func play(_ arrival: ExpressSearchSheetModel.Arrival, reset: Bool) {
    let duration = arrival.motion ? ExpressSearchSheetModel.duration : ExpressSearchPageMotion.reduced
    let wait = Self.start(arrival, index: index) - Date().timeIntervalSince(arrival.startedAt)
    guard index < ExpressSearchSheetModel.risingCards, wait > -duration else {
      // Past its turn (or never rising): simply there.
      var instant = Transaction()
      instant.disablesAnimations = true
      withTransaction(instant) {
        shown = true
        marker = 1
        travel = 0
      }
      return
    }
    if reset || shown {
      var instant = Transaction()
      instant.disablesAnimations = true
      withTransaction(instant) {
        shown = false
        marker = arrival.motion ? 0 : 1
        travel = arrival.motion ? ExpressSearchSheetModel.travel : 0
      }
    }
    // Next turn of the run loop, so the reset lands before the animation starts.
    DispatchQueue.main.async {
      withAnimation(.timingCurve(0.2, 0.9, 0.3, 1, duration: duration).delay(max(0, wait))) {
        shown = true
      }
      if arrival.motion {
        withAnimation(
          .timingCurve(0.2, 0.9, 0.3, 1, duration: ExpressSearchSheetModel.markerDuration)
            .delay(max(0, wait + duration / 2))
        ) {
          marker = 1
        }
      }
    }
  }
}
