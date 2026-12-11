// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import BraveShared
import ExpressCore
import SwiftUI
import UIKit

// The full-screen UGC results page for a web search (Android's `SearchResultsPage`; design
// handoff spec/01 and 03–08): the ink top bar with Back and the search, the case's hero, and the
// warm-white sheet of Home feed cards overlapping it by 24. The presenter opens and closes it as
// a circle from the Comments button; this page loads the answer when it wasn't handed one, waits
// with the quoted search, says when it couldn't load, and plays each case's arrival once open.

// MARK: - Model

/// One case's hero (Android's `SearchResultsPage.Case`).
@MainActor
protocol ExpressSearchResultsCase: AnyObject {
  /// The page has opened: play the arrival.
  func arrive()
  /// The page is going: stop clocks and players.
  func release()
}

/// The results page for one search: its answer, which case shows, the sheet, and the streams and
/// composer it opens over itself.
@MainActor
final class ExpressSearchResultsModel: ObservableObject {
  /// The hero for the answer's case.
  enum Hero {
    case compiled(ExpressSearchCompiledModel)
    case exact(ExpressSearchExactModel)
    case noMatch(ExpressSearchNoMatchModel)

    fileprivate var model: ExpressSearchResultsCase {
      switch self {
      case .compiled(let model): return model
      case .exact(let model): return model
      case .noMatch(let model): return model
      }
    }
  }

  /// Spec/08: after this long without an answer the hero offers Retry.
  static let loadTimeout: TimeInterval = 8
  /// How long a handed-over answer stands in for a new call (`ExpressSearchClient`'s cache).
  static let answerLifetime: TimeInterval = 60

  let query: String
  /// The controller showing the page; streams and the composer present over it. Set by the presenter.
  weak var presenter: UIViewController?
  private(set) weak var host: ExpressSearchHost?

  /// The answer, once there is one.
  @Published private(set) var answer: ExpressSearchUGC?
  @Published private(set) var hero: Hero?
  /// The load failed or took longer than 8 s, and no answer came: the hero says so with Retry.
  @Published private(set) var failure: Failure?
  /// The hero fades in over 200 ms when the answer lands after the page opened.
  @Published private(set) var heroOpacity: Double = 1
  /// A stream or the composer is up over the page: videos and loops pause.
  @Published private(set) var isCovered = false
  /// The page is on screen.
  @Published private(set) var isVisible = false

  struct Failure: Equatable {
    var offline: Bool
  }

  /// The sheet under the hero.
  let sheet = ExpressSearchSheetModel()
  /// Autoplay for the sheet's video cards (and the exact post's card), as on Home.
  let videos = ExpressFeedVideoPlayback()

  /// The open (circle) has finished; heroes arrive from here.
  private(set) var isOpened = false
  /// Back was pressed or the page is going: nothing opens any more.
  private(set) var isClosing = false

  private var staleAnswer: ExpressSearchUGC?
  private var openTask: Task<Void, Never>?
  private var loadTask: Task<Void, Never>?
  private var timeoutTask: Task<Void, Never>?
  private var coverTask: Task<Void, Never>?

  init(query: String, answer: ExpressSearchUGC?, host: ExpressSearchHost) {
    self.query = query
    self.host = host
    sheet.page = self
    if let answer, Date().timeIntervalSince(answer.loadedAt) <= Self.answerLifetime {
      setResult(answer)
    } else {
      // Stale: ask again, keeping it in case asking fails.
      staleAnswer = answer
      load()
    }
  }

  // MARK: Page lifecycle

  /// The page's view appeared. The open runs for `reveal` (the presenter's circle), then the
  /// hero arrives, unless the presenter says sooner with `pageDidOpen()`.
  func pageAppeared() {
    isVisible = true
    videos.isPageVisible = true
    guard !isOpened, openTask == nil else { return }
    let wait = ExpressSearchPageMotion.isOn ? ExpressSearchPageMotion.reveal : ExpressSearchPageMotion.reduced
    openTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.pageDidOpen()
    }
  }

  func pageDisappeared() {
    isVisible = false
    videos.isPageVisible = false
  }

  /// The open has finished (Android's `onOpened`): the hero plays its arrival. Optional for the
  /// presenter; the page calls it itself `reveal` after appearing.
  func pageDidOpen() {
    openTask?.cancel()
    guard !isOpened, !isClosing else { return }
    isOpened = true
    hero?.model.arrive()
  }

  /// Back: closes into the Comments button, back to the website.
  func back() {
    guard !isClosing else { return }
    release()
    host?.expressSearchCloseResults(animated: true, completion: nil)
  }

  /// The page is going (closed by the presenter, or Back): stops everything. Safe to call twice.
  func release() {
    guard !isClosing else { return }
    isClosing = true
    openTask?.cancel()
    loadTask?.cancel()
    timeoutTask?.cancel()
    coverTask?.cancel()
    hero?.model.release()
    videos.isPageVisible = false
  }

  // MARK: Data

  /// Asks for the answer; "Couldn't load reactions" after 8 s without one.
  func load() {
    guard !isClosing else { return }
    withAnimation(.easeOut(duration: ExpressSearchPageMotion.reduced)) { failure = nil }
    loadTask?.cancel()
    timeoutTask?.cancel()
    timeoutTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(Self.loadTimeout * 1_000_000_000))
      guard !Task.isCancelled, let self else { return }
      self.showFailure(offline: Reachability.shared.status.connectionType == .offline)
    }
    let query = query
    loadTask = Task { [weak self] in
      let result = await ExpressSearchClient.shared.load(query)
      guard !Task.isCancelled, let self, !self.isClosing else { return }
      self.timeoutTask?.cancel()
      switch result {
      case .loaded(let answer):
        self.setResult(answer)
      case .failed(let offline):
        if let stale = self.staleAnswer, self.answer == nil {
          self.setResult(stale)
        } else {
          self.showFailure(offline: offline)
        }
      case .disabled:
        // AI search was switched off: back to the website, then the page's own comments.
        self.release()
        self.host?.expressSearchFallBackToPageComments()
      }
    }
  }

  /// Retry in the failed hero.
  func retry() {
    load()
  }

  private func showFailure(offline: Bool) {
    // A late answer still replaces the message; an answer already shown stays.
    guard answer == nil, !isClosing else { return }
    withAnimation(.easeOut(duration: ExpressSearchPageMotion.reduced)) {
      failure = Failure(offline: offline)
    }
  }

  /// Builds the page for `answer`: the case's hero, then its sheet (Android's `setResult`).
  private func setResult(_ answer: ExpressSearchUGC) {
    guard self.answer == nil, !isClosing else { return }
    timeoutTask?.cancel()
    staleAnswer = nil
    self.answer = answer
    failure = nil
    switch answer.searchCase {
    case .exact:
      hero = .exact(ExpressSearchExactModel(page: self, answer: answer))
      sheet.bind(
        eyebrow: "More on",
        title: ExpressSearchPageFormat.hashtagTitle(answer.exactPost?.hashtag),
        posts: answer.morePosts,
        markWords: []
      )
    case .compiled:
      hero = .compiled(ExpressSearchCompiledModel(page: self, answer: answer))
      sheet.bind(
        eyebrow: "More on",
        title: ExpressSearchPageFormat.hashtagTitle(answer.topicHashtag),
        posts: answer.morePosts,
        markWords: []
      )
    case .partial:
      hero = .noMatch(ExpressSearchNoMatchModel(page: self, answer: answer))
      sheet.bind(
        eyebrow: nil,
        title: answer.partialPosts.count == 1 ? "Partial match" : "Partial matches",
        posts: answer.partialPosts,
        markWords: answer.matchedWords
      )
    case .none:
      hero = .noMatch(ExpressSearchNoMatchModel(page: self, answer: answer))
      sheet.bind(
        eyebrow: "Something else?",
        title: "Hot on UGC",
        posts: answer.trending,
        markWords: []
      )
    }
    if answer.isHit {
      // Opening the results clears the unseen dot; the next count-up starts from here.
      ExpressSearchClient.shared.reportSeen(
        query: query,
        total: answer.total,
        postID: answer.exactPost?.id,
        takeIndex: 0
      )
    }
    if isOpened {
      heroOpacity = 0
      withAnimation(.easeInOut(duration: ExpressSearchPageMotion.reduced)) { heroOpacity = 1 }
      hero?.model.arrive()
    }
  }

  /// The search's matched spans (case 3's underlines): the server's, else found here.
  var queryMatches: [NSRange] {
    let text = query
    if let answer, !answer.queryMatches.isEmpty {
      return answer.queryMatches.compactMap { span in
        guard let range = span.range(in: text) else { return nil }
        return NSRange(range, in: text)
      }
    }
    return ExpressSearchMarks.ranges(of: answer?.matchedWords ?? [], in: text)
      .map { NSRange($0, in: text) }
  }

  /// The sheet's cards rise in after `delay` (each case says when).
  func sheetArrive(after delay: TimeInterval) {
    sheet.arrive(after: delay)
  }

  // MARK: Streams and the composer

  /// Whether something can open over the page now.
  private var canPresent: Bool {
    guard !isClosing, let presenter, presenter.viewIfLoaded?.window != nil,
      presenter.presentedViewController == nil, !presenter.isBeingDismissed
    else { return false }
    return true
  }

  /// Opens something over the page through the host; true if it opened. The page counts as
  /// covered while anything is presented over it.
  @discardableResult
  func present(_ open: (ExpressSearchHost, UIViewController) -> Void) -> Bool {
    guard canPresent, let host, let presenter else { return false }
    open(host, presenter)
    let opened = presenter.presentedViewController != nil
    if opened { watchCover() }
    return opened
  }

  /// Covered until nothing is presented over the page any more.
  private func watchCover() {
    isCovered = true
    videos.isCovered = true
    coverTask?.cancel()
    coverTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard let self, !Task.isCancelled else { return }
        if self.presenter?.presentedViewController == nil {
          self.isCovered = false
          self.videos.isCovered = false
          return
        }
      }
    }
  }

  /// A sheet card: its post's stream from the first take.
  func openSheetPost(_ post: ExpressPost) {
    present { host, presenter in
      host.expressSearchOpenPost(
        post,
        leadTakeID: nil,
        resumeAt: 0,
        title: nil,
        founderID: nil,
        from: presenter,
        onClosed: { _, _ in }
      )
    }
  }

  /// Cases 3 and 4: the locked composer for this search.
  func startConversation() {
    let avatars = answer?.composerAvatars ?? []
    let query = query
    present { host, presenter in
      host.expressSearchStartConversation(query: query, composerAvatars: avatars, from: presenter)
    }
  }
}

// MARK: - Page

/// The named coordinate space of the whole page (tiles measure where they are for the zoom).
enum ExpressSearchPageSpace {
  static let name = "ExpressSearchResultsPage"
}

/// The results page. Full screen, edge to edge; the presenter shows it with light status bar
/// content over the ink.
struct ExpressSearchResultsPage: View {
  @ObservedObject private var model: ExpressSearchResultsModel

  init(model: ExpressSearchResultsModel) {
    self.model = model
  }

  var body: some View {
    GeometryReader { proxy in
      let window = ExpressSearchPageWindow.safeAreaInsets
      let top = max(proxy.safeAreaInsets.top, window.top)
      let bottom = max(proxy.safeAreaInsets.bottom, window.bottom)
      let bar = max(top + 52, 64)
      let size = proxy.size
      ZStack(alignment: .top) {
        // What a bounce shows: ink above, warm white below.
        VStack(spacing: 0) {
          ExpressSearchStyle.ink
          ExpressSearchStyle.warmWhite
        }
        ScrollView(.vertical) {
          content(width: size.width, height: size.height, bar: bar, bottom: bottom)
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        ExpressSearchPageTopBar(
          query: model.query,
          isHit: model.answer?.isHit ?? false,
          height: bar,
          onBack: { model.back() }
        )
        if case .exact(let exact) = model.hero {
          ExpressSearchExactOverlays(model: exact, barHeight: bar, size: size)
        }
      }
      .frame(width: size.width, height: size.height)
      .coordinateSpace(name: ExpressSearchPageSpace.name)
      .onAppear {
        model.videos.setViewport(viewport(proxy.frame(in: .global), bar: bar))
      }
      .onChange(of: proxy.frame(in: .global)) { _, frame in
        model.videos.setViewport(viewport(frame, bar: bar))
      }
    }
    .background(ExpressSearchStyle.ink)
    .ignoresSafeArea()
    .onAppear { model.pageAppeared() }
    .onDisappear { model.pageDisappeared() }
  }

  /// The part of the page cards can play in: under the top bar.
  private func viewport(_ frame: CGRect, bar: CGFloat) -> CGRect {
    CGRect(x: frame.minX, y: frame.minY + bar, width: frame.width, height: max(0, frame.height - bar))
  }

  private func content(width: CGFloat, height: CGFloat, bar: CGFloat, bottom: CGFloat) -> some View {
    VStack(spacing: 0) {
      // Under the top bar.
      ExpressSearchStyle.ink.frame(height: bar)
      hero(width: width)
        .opacity(model.heroOpacity)
      if model.hero != nil, model.sheet.isVisible {
        ExpressSearchSheet(model: model.sheet, page: model)
          .padding(.top, -24)
          .opacity(model.heroOpacity)
      }
      // The home indicator's strip, on the warm white.
      Color.clear.frame(height: bottom)
    }
    // Android's filler: warm white down to the bottom of a short page.
    .frame(width: width)
    .frame(minHeight: height, alignment: .top)
    .background(alignment: .top) {
      VStack(spacing: 0) {
        ExpressSearchStyle.ink.frame(height: bar + 1)
        ExpressSearchStyle.warmWhite
      }
    }
  }

  @ViewBuilder
  private func hero(width: CGFloat) -> some View {
    switch model.hero {
    case .compiled(let compiled):
      ExpressSearchCompiledHero(model: compiled, width: width)
    case .exact(let exact):
      ExpressSearchExactPostHero(model: exact, width: width)
    case .noMatch(let noMatch):
      ExpressSearchNoMatchHero(model: noMatch, width: width)
    case nil:
      ExpressSearchPageWaiting(model: model, width: width)
    }
  }
}

// MARK: - Top bar

/// The top bar, identical in every case (spec/00 "Top bar"): Back (44 × 44) and the search in a
/// 44-tall raised field with the 18 pt glyph, wasabi for a hit and grey otherwise.
struct ExpressSearchPageTopBar: View {
  let query: String
  let isHit: Bool
  let height: CGFloat
  let onBack: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      HStack(spacing: 0) {
        Button(action: onBack) {
          ExpressSearchPageBackArrow()
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(ExpressSearchPagePressStyle())
        .accessibilityLabel("Back to the website")
        HStack(spacing: 10) {
          ExpressSearchPageGlyph(
            size: 18,
            color: isHit ? ExpressSearchStyle.wasabi : ExpressSearchStyle.greyEyebrow,
            svgStroke: 2.2
          )
          Text(query)
            .font(ExpressSearchStyle.inter(15, 500))
            .foregroundColor(ExpressSearchStyle.warmWhite)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 22).fill(ExpressSearchStyle.inkRaised))
        .padding(.leading, 4)
        .accessibilityElement(children: .combine)
      }
      .padding(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 12))
    }
    .frame(height: height)
    .frame(maxWidth: .infinity)
    .background(ExpressSearchStyle.ink)
  }
}

// MARK: - Waiting and failure

/// Before the answer (spec/08): the quoted search on the ink; after 8 s, or when the load fails,
/// "Couldn't load reactions" (or "You're offline") and Retry.
struct ExpressSearchPageWaiting: View {
  @ObservedObject var model: ExpressSearchResultsModel
  let width: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ExpressSearchPageTitle(text: ExpressSearchStyle.quoted(model.query), isHeading: true)
        .frame(width: max(1, width - 36), alignment: .leading)
      if let failure = model.failure {
        VStack(alignment: .leading, spacing: 14) {
          Text(failure.offline ? "You're offline" : "Couldn't load reactions")
            .font(ExpressSearchStyle.inter(14, 500))
            .lineSpacing(19 - ExpressSearchStyle.uiInter(14, 500).lineHeight)
            .foregroundColor(ExpressSearchStyle.greyEyebrow)
          ExpressSearchPagePill(label: "Retry") { model.retry() }
            .frame(minHeight: 44)
        }
        .padding(.top, 14)
        .transition(.opacity)
      }
    }
    .padding(EdgeInsets(top: 18, leading: 18, bottom: 48, trailing: 18))
    .frame(width: width, alignment: .leading)
    .background(ExpressSearchStyle.ink)
  }
}
