// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Combine
import ExpressCore
import SwiftUI
import UIKit
import os.log

/// The walkthrough's Home steps (Android's `WalkthroughHome`), over the new tab page's feed:
///
/// 1. The search bar is spotlit with a card under it. "Reveal it", Skip, the card or the bar
///    itself moves on.
/// 2. The feed scrolls to the featured post (`ExpressFeaturedPostPicker`), a touch dot showing
///    the gesture.
/// 3. The post is spotlit with a card above it. "Dive in", the card or the post opens its stream
///    (its video full screen when that is what was tapped), where step 4 runs. "Pick another
///    post" steps aside, and the next post the reader opens runs step 4.
///
/// It shows only while the Home is what the reader sees: nothing over it (a sheet, another
/// screen), the launch splash gone, the app active. Anything that comes in front takes it away,
/// and it comes back at its current step once the Home is clear again. Step 1 needs only the
/// search bar; steps 2 and 3 need the feed's posts, and the featured post's checks start as they
/// arrive.
///
/// There is one for the app's feed: each new tab page (one per tab) shows the same feed, and the
/// one on screen is the one its cells last attached.
@MainActor
final class ExpressWalkthroughHome {
  /// How often, and how many times, step 1 looks for the search bar in view.
  private static let searchRetry = 0.032
  private static let searchAttempts = 30
  /// How often, and how many times, step 3 looks for the featured post on screen.
  private static let postRetry = 0.05
  private static let postAttempts = 30
  /// A jump to the featured post, then a pass that measures it once laid out.
  private static let placePass = 0.032
  /// How long step 2 holds the Home for a feed that hadn't come in when step 1 was answered.
  private static let feedWait = 8.0
  private static let feedCheck = 0.25
  /// How long step 2 may wait for the featured post to be decided; a resumed step 3 longer.
  private static let pickWait = 1.2
  private static let resumePickWait = 2.5
  /// A featured post further down than this moves up to the first slot below the screen, the
  /// third at the earliest, so the scroll is short and nothing on screen moves.
  private static let farthestFeaturedIndex = 5
  private static let nearestMovedIndex = 2
  private static let postBottomGap: CGFloat = 24
  /// How often the Home is checked for whether the walkthrough may show (Android listens for
  /// window focus; here a sheet, a pushed screen or the app going away is noticed on the tick).
  private static let watchInterval = 0.25

  private static var instance: ExpressWalkthroughHome?

  /// The feed's walkthrough, made on first use.
  static func shared(for dataSource: ExpressFeedDataSource) -> ExpressWalkthroughHome {
    if let instance, instance.dataSource === dataSource { return instance }
    let home = ExpressWalkthroughHome(dataSource: dataSource)
    instance = home
    return home
  }

  private let dataSource: ExpressFeedDataSource
  /// The attached page's way of opening a post (it scrolls the card into place first).
  private var openPost: (ExpressPost, IndexPath, ExpressPostOpening) -> Void = { _, _, _ in }
  private weak var collectionView: UICollectionView?
  private var feedSection = 0

  /// Where the feed's cards put their media and rail, for step 3's tap zones.
  let cardAnchors = ExpressWalkthroughCardAnchors()

  private let model = ExpressWalkthroughHomeModel()
  private var layer: ExpressWalkthroughLayerView?
  private var picker: ExpressFeaturedPostPicker?
  private var pickerPostIDs: [String] = []
  private var featuredID: String?
  private var featuredCategory: String?
  /// Where step 3 last measured the featured post, while waiting for it to hold still.
  private var settlingHole: CGRect?
  private let scroller = ExpressWalkthroughTicker()
  private var watch: Timer?
  private var cancellables: Set<AnyCancellable> = []

  private var running = false
  private var acknowledged = false
  /// Step 1 was answered before the feed came in; step 2 scrolls once it does.
  private var waitingForFeed = false
  private var feedWaitStartedAt = Date()
  /// Bumped whenever the walkthrough leaves the Home, so work scheduled before then is dropped.
  private var generation = 0
  private var lockGeneration = 0
  private var lastBlocker: String?

  private init(dataSource: ExpressFeedDataSource) {
    self.dataSource = dataSource
    model.onSearchAnswer = { [weak self] how in self?.acknowledge(how) }
    model.onDiveIn = { [weak self] how in self?.diveIn(how) }
    model.onPickAnother = { [weak self] in self?.pickAnother() }
    model.onTap = { [weak self] point in self?.tapped(at: point) }
  }

  /// The feed is in `collectionView`'s `section`, opening posts with `openPost`. Called as its
  /// cells are set up, so another tab's new tab page takes over once it is the one on screen.
  func attach(
    to collectionView: UICollectionView,
    section: Int,
    openPost: @escaping (ExpressPost, IndexPath, ExpressPostOpening) -> Void
  ) {
    if let current = self.collectionView, current !== collectionView {
      // A page laid out off screen (a tab in the background) doesn't take over the one shown.
      if current.window != nil, collectionView.window == nil { return }
      if running {
        Logger.module.info("UGC walkthrough: Home step paused: another new tab page")
        pause()
      }
    }
    feedSection = section
    self.openPost = openPost
    self.collectionView = collectionView
    guard ExpressWalkthroughState.isOnHome else { return }
    if cancellables.isEmpty { observe() }
    startWatching()
  }

  private func observe() {
    let center = NotificationCenter.default
    // Sooner than the next tick: the splash going, the app coming back.
    center.publisher(for: .expressSplashDidFinish)
      .merge(with: center.publisher(for: UIApplication.didBecomeActiveNotification))
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.maybeStart() }
      .store(in: &cancellables)
    // `@Published` sends before the value changes; on the next turn the posts are in.
    dataSource.$posts
      .receive(on: RunLoop.main)
      .sink { [weak self] posts in
        if !posts.isEmpty { self?.onFeedReady() }
      }
      .store(in: &cancellables)
  }

  private func startWatching() {
    guard watch == nil else { return }
    let timer = Timer(timeInterval: Self.watchInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer, forMode: .common)
    watch = timer
    maybeStart()
  }

  private func stopWatching() {
    watch?.invalidate()
    watch = nil
  }

  private func tick() {
    if running {
      if let blocker = pauseBlocker {
        Logger.module.info("UGC walkthrough: Home step paused: \(blocker, privacy: .public)")
        pause()
      }
      return
    }
    guard ExpressWalkthroughState.isOnHome else {
      // On to the stream, or done: the Home has nothing more to show.
      stopWatching()
      picker?.cancel()
      picker = nil
      return
    }
    maybeStart()
  }

  // MARK: Starting and pausing

  private var feedReady: Bool {
    !dataSource.posts.isEmpty
  }

  /// Something that takes a running step off the Home.
  private var pauseBlocker: String? {
    guard let collectionView else { return "page gone" }
    guard let window = collectionView.window else { return "feed not in window" }
    if UIApplication.shared.applicationState != .active { return "app not active" }
    if window.rootViewController?.presentedViewController != nil { return "screen over the Home" }
    if dataSource.videos.isCovered { return "comments over the Home" }
    return nil
  }

  /// What keeps the walkthrough off the Home right now, or nil when it can show.
  private var blocker: String? {
    guard collectionView != nil else { return "page gone" }
    let step = ExpressWalkthroughState.step
    guard ExpressWalkthroughState.isOnHome else { return "step \(step.rawValue)" }
    // Step 1 points at the search bar only; the steps after it feature a post.
    if step != .search, !feedReady { return "no posts yet" }
    if let blocker = pauseBlocker { return blocker }
    if ExpressSplash.isShowing { return "launch splash showing" }
    if Self.isEditingText { return "keyboard up" }
    if ExpressWalkthroughState.isPickingPost { return "reader picking a post" }
    return nil
  }

  private func maybeStart() {
    guard !running else { return }
    if let blocker {
      // Logged as it changes, for when a device never shows the walkthrough.
      if blocker != lastBlocker, ExpressWalkthroughState.isOnHome {
        Logger.module.info(
          "UGC walkthrough: Home step \(ExpressWalkthroughState.step.rawValue, privacy: .public) waits: \(blocker, privacy: .public)"
        )
      }
      lastBlocker = blocker
      return
    }
    lastBlocker = nil
    let generation = self.generation
    DispatchQueue.main.async { [weak self] in
      guard let self, self.generation == generation else { return }
      self.startCurrentStep()
    }
  }

  private func startCurrentStep() {
    guard !running, blocker == nil, let collectionView else { return }
    // Taken from the feed's first page; until that is in, `onFeedReady` starts it.
    if feedReady { _ = currentPicker() }
    running = true
    let step = ExpressWalkthroughState.step
    Logger.module.info("UGC walkthrough: Home step \(step.rawValue, privacy: .public) starts")
    switch step {
    case .search:
      showSearchStep(attempt: 0)
    case .scroll:
      // A scroll that was cut short runs again from the top.
      scrollToTop(collectionView)
      after(0) { $0.runScrollStep(afterSearch: false) }
    default:
      resumePostStep()
    }
  }

  /// The feed's posts are in (or changed), so there is something to feature.
  private func onFeedReady() {
    guard collectionView != nil, ExpressWalkthroughState.isOnHome else { return }
    // The featured post's checks run while the reader reads step 1.
    _ = currentPicker()
    if running, waitingForFeed {
      waitingForFeed = false
      runScrollStep(afterSearch: false)
      return
    }
    maybeStart()
  }

  /// Takes the walkthrough off the Home until `maybeStart` brings it back.
  private func pause() {
    generation += 1
    waitingForFeed = false
    scroller.stop()
    releaseTouches()
    guard running else { return }
    running = false
    acknowledged = false
    removeLayer()
  }

  /// Runs `work` after `delay` seconds, unless the walkthrough has left the Home since.
  private func after(
    _ delay: TimeInterval,
    _ work: @escaping @MainActor (ExpressWalkthroughHome) -> Void
  ) {
    let generation = self.generation
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self, self.generation == generation, self.running else { return }
      work(self)
    }
  }

  // MARK: Step 1: the search bar

  private func showSearchStep(attempt: Int) {
    guard running, let collectionView else { return }
    let visible = Self.visibleFrame(of: collectionView)
    let hole = collectionView.expressWalkthroughSearchBox?().map {
      collectionView.convert($0, to: nil)
    }
    // A bar scrolled up under the toolbar isn't seen; one lower down is (a short feed page).
    guard let hole, hole.width > 0, hole.minY >= visible.minY - 1 else {
      // The feed isn't at its top, or the header isn't laid out yet: bring the bar into view
      // first. The layer already holds the Home meanwhile.
      if attempt >= Self.searchAttempts {
        Logger.module.info("UGC walkthrough: search step gave up: search bar not on screen")
        pause()
        return
      }
      _ = layerView()
      scrollToTop(collectionView)
      after(Self.searchRetry) { $0.showSearchStep(attempt: attempt + 1) }
      return
    }
    _ = layerView()
    acknowledged = false
    holdTouches()
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.stepShown,
      ["step": ExpressWalkthroughState.Step.search.rawValue]
    )
    Logger.module.info("UGC walkthrough: search step shown")
    model.acknowledgedAt = nil
    model.scrollDot = nil
    model.stageID = UUID()
    model.stage = .search(.init(hole: hole))
  }

  /// The search tap zone; step 3's zones are the post's.
  private func tapped(at point: CGPoint) {
    guard running, !model.touchLocked else { return }
    switch model.stage {
    case .search(let stage):
      if stage.hole.contains(point) { acknowledge("search_bar") }
    case .post(let stage):
      guard stage.hole.contains(point), let id = featuredID else { return }
      // A tap on the post's video opens it full screen, as it does any other time; the rest of
      // the post (its reactions rail included) opens its stream. The first zone a tap is in
      // decides.
      let origin = stage.hole.origin
      if let rail = cardAnchors.rail[id]?.offsetBy(dx: origin.x, dy: origin.y),
        rail.contains(point)
      {
        diveIn("post")
      } else if featuredPost?.mediaVideoURL != nil,
        let media = cardAnchors.media[id]?.offsetBy(dx: origin.x, dy: origin.y),
        media.contains(point)
      {
        diveIn("video")
      } else {
        diveIn("post")
      }
    case .clear:
      break
    }
  }

  /// "Reveal it", Skip, the card or the bar: the ring pulses once, then step 2.
  private func acknowledge(_ how: String) {
    guard running, !acknowledged, !model.touchLocked else { return }
    acknowledged = true
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.action,
      ["step": ExpressWalkthroughState.Step.search.rawValue, "action": how]
    )
    Logger.module.info("UGC walkthrough: search step answered (\(how, privacy: .public))")
    model.acknowledgedAt = Date()
    after(ExpressWalkthroughMotion.s1AckPulse) {
      ExpressWalkthroughState.setStep(.scroll)
      $0.runScrollStep(afterSearch: true)
    }
  }

  // MARK: Step 2: the feed scrolls to the featured post

  /// - Parameter afterSearch: step 1's prompt is still up, to fade out over the first 250 ms.
  private func runScrollStep(afterSearch: Bool) {
    guard running else { return }
    if afterSearch {
      withAnimation(ExpressWalkthroughMotion.easeInOut.animation(ExpressWalkthroughMotion.s1DimOut)) {
        model.stage = .clear
      }
    }
    guard feedReady else {
      // Step 1 was answered before the feed's first page came in. The layer stays, clear, over
      // the feed's loading rows, and the scroll starts as the posts arrive.
      waitingForFeed = true
      feedWaitStartedAt = Date()
      after(Self.feedCheck) { $0.checkFeedWait() }
      return
    }
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.stepShown,
      ["step": ExpressWalkthroughState.Step.scroll.rawValue]
    )
    let startedAt = Date()
    let generation = self.generation
    // Touches are ignored until the scroll is done: the layer stays, now clear.
    currentPicker().whenReady(maxWait: Self.pickWait) { [weak self] post in
      guard let self, self.generation == generation, self.running else { return }
      guard let post else {
        self.pause()
        return
      }
      self.feature(post)
      let waited = Date().timeIntervalSince(startedAt)
      let scrollAt = max(0, ExpressWalkthroughMotion.s2ScrollStart - waited)
      self.after(scrollAt) { $0.scrollToFeatured(animated: true) }
      self.playScrollDot(scrollAt: scrollAt)
      let showAt = max(
        scrollAt + ExpressWalkthroughMotion.s2Scroll,
        ExpressWalkthroughMotion.s2Total - waited
      )
      self.after(showAt) {
        ExpressWalkthroughState.setStep(.post)
        $0.showPostStep(attempt: 0)
      }
    }
  }

  /// Gives the Home back while step 2 waits for a feed that failed or is taking too long; step 2
  /// runs once the posts arrive.
  private func checkFeedWait() {
    guard running, waitingForFeed else { return }
    if case .failed = dataSource.state {
      Logger.module.info("UGC walkthrough: scroll step waits: the feed failed to load")
      pause()
    } else if Date().timeIntervalSince(feedWaitStartedAt) >= Self.feedWait {
      Logger.module.info("UGC walkthrough: scroll step waits: the feed didn't load in time")
      pause()
    } else {
      after(Self.feedCheck) { $0.checkFeedWait() }
    }
  }

  /// `post` is the one steps 2 and 3 feature, brought up the feed if it is far down.
  private func feature(_ post: ExpressPost) {
    featuredID = post.id
    featuredCategory = post.category
    guard let index = dataSource.posts.firstIndex(where: { $0.id == post.id }) else { return }
    Logger.module.info(
      "UGC walkthrough: featured post \(post.id, privacy: .public), category \(post.category ?? "", privacy: .public), post \(index + 1, privacy: .public) of the feed"
    )
    guard index > Self.farthestFeaturedIndex, let collectionView else { return }
    let lastShown =
      collectionView.indexPathsForVisibleItems
      .filter { $0.section == feedSection }
      .map(\.item)
      .max() ?? 0
    let to = max(Self.nearestMovedIndex, lastShown + 1)
    guard to < index else { return }
    dataSource.movePost(id: post.id, to: to)
    Logger.module.info("UGC walkthrough: featured post moved up to post \(to + 1, privacy: .public)")
  }

  private var featuredPost: ExpressPost? {
    guard let featuredID else { return nil }
    return dataSource.posts.first { $0.id == featuredID }
  }

  private var featuredIndexPath: IndexPath? {
    guard let featuredID, let collectionView,
      let item = dataSource.posts.firstIndex(where: { $0.id == featuredID }),
      feedSection < collectionView.numberOfSections,
      item < collectionView.numberOfItems(inSection: feedSection)
    else { return nil }
    return IndexPath(item: item, section: feedSection)
  }

  /// The offset that brings the featured post fully into view, its bottom 24 pt above the
  /// bottom of the feed's visible part; a post too tall for that keeps its top 8 pt below the
  /// toolbar instead. Read again on every frame of the scroll, as cards size themselves.
  private func featuredTargetOffset() -> CGFloat? {
    guard let collectionView, let indexPath = featuredIndexPath,
      let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame
    else { return nil }
    let insets = collectionView.adjustedContentInset
    let height = collectionView.bounds.height
    let bottomAligned = frame.maxY + Self.postBottomGap - (height - insets.bottom)
    let topLimited = frame.minY - insets.top - 8
    let lowest = -insets.top
    let highest = max(lowest, collectionView.contentSize.height + insets.bottom - height)
    return min(max(min(bottomAligned, topLimited), lowest), highest)
  }

  private func scrollToFeatured(animated: Bool) {
    guard running, let collectionView, let indexPath = featuredIndexPath else { return }
    if animated, !ExpressWalkthroughMotion.reduced {
      let start = collectionView.contentOffset.y
      let duration = ExpressWalkthroughMotion.s2Scroll
      scroller.start { [weak self] elapsed in
        guard let self, let collectionView = self.collectionView, self.running else {
          self?.scroller.stop()
          return
        }
        let k = min(1, elapsed / duration)
        if let target = self.featuredTargetOffset() {
          let y = start + (target - start) * ExpressWalkthroughMotion.easeInOut(k)
          collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: y), animated: false)
        }
        if k >= 1 { self.scroller.stop() }
      }
      return
    }
    // Not laid out yet, further down: jump to it, then settle it 24 pt up from the end.
    if collectionView.cellForItem(at: indexPath) == nil {
      collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
      collectionView.layoutIfNeeded()
    }
    if let target = featuredTargetOffset() {
      collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: target), animated: false)
    }
  }

  /// A soft touch dot travels up the screen with the scroll: in over the 250 ms before it, up
  /// with it, out over 300 ms after. None with Reduce Motion.
  private func playScrollDot(scrollAt: TimeInterval) {
    guard !ExpressWalkthroughMotion.reduced, let layer else { return }
    let size = layer.bounds.size
    let x = size.width * 300 / 402
    let fade = min(scrollAt, ExpressWalkthroughMotion.s2DotFade)
    model.scrollDot = .init(
      appearsAt: Date().addingTimeInterval(scrollAt - fade),
      fade: fade,
      from: CGPoint(x: x, y: size.height * 720 / 893),
      to: CGPoint(x: x, y: size.height * 420 / 893)
    )
    after(scrollAt + ExpressWalkthroughMotion.s2Scroll + ExpressWalkthroughMotion.s2DotOut + 0.05) {
      $0.model.scrollDot = nil
    }
  }

  // MARK: Step 3: the featured post

  /// Back to step 3 after a pause or a relaunch: the post goes back into place first.
  private func resumePostStep() {
    if featuredIndexPath != nil {
      placeFeaturedThenShow()
      return
    }
    let generation = self.generation
    currentPicker().whenReady(maxWait: Self.resumePickWait) { [weak self] post in
      guard let self, self.generation == generation, self.running else { return }
      guard let post else {
        self.pause()
        return
      }
      self.feature(post)
      // The move (if any) reaches the list on its next reload.
      self.after(0.1) { $0.placeFeaturedThenShow() }
    }
  }

  private func placeFeaturedThenShow() {
    scrollToFeatured(animated: false)
    // A second pass once the jump has laid the post out measures it on screen.
    after(Self.placePass) {
      $0.scrollToFeatured(animated: false)
      $0.after(Self.placePass) { $0.showPostStep(attempt: 0) }
    }
  }

  private func showPostStep(attempt: Int) {
    guard running, let featuredID, let collectionView else { return }
    if attempt == 0 { settlingHole = nil }
    // The move up the feed reaches the list on its next reload, and cards size themselves as
    // they come on screen: measure the laid-out list.
    collectionView.layoutIfNeeded()
    guard let indexPath = featuredIndexPath, let cell = collectionView.cellForItem(at: indexPath)
    else {
      if attempt >= Self.postAttempts {
        Logger.module.info("UGC walkthrough: post step gave up: featured post not on screen")
        pause()
        return
      }
      // The scroll hasn't brought it in yet.
      scrollToFeatured(animated: false)
      after(Self.postRetry) { $0.showPostStep(attempt: attempt + 1) }
      return
    }
    let hole = cell.convert(cell.bounds, to: nil)
    // Cards are laid out at an estimated height (420 pt with media, 160 without) until they come
    // on screen; one above the featured post that turns out taller pushes it down after the
    // scroll, behind the toolbar. Settle it again until it sits inside the feed's visible part:
    // whole, or for a post taller than that, its top under the toolbar.
    let visible = Self.visibleFrame(of: collectionView)
    let inView =
      hole.height <= visible.height
      ? hole.minY >= visible.minY - 1 && hole.maxY <= visible.maxY + 1
      : hole.minY >= visible.minY - 1 && hole.minY <= visible.minY + 40
    if !inView {
      if attempt < Self.postAttempts {
        scrollToFeatured(animated: false)
        after(Self.postRetry) { $0.showPostStep(attempt: attempt + 1) }
        return
      }
      Logger.module.info(
        "UGC walkthrough: featured post still not settled in view after \(attempt, privacy: .public) tries; showing it where it is"
      )
    }
    // The spotlight is cut where the post is now and doesn't follow it: wait until the post has
    // stayed put between two looks, so a reload or a card above resizing can't leave the
    // spotlight on the wrong card.
    if inView, attempt < Self.postAttempts {
      let settled = settlingHole.map {
        abs($0.minY - hole.minY) < 1 && abs($0.height - hole.height) < 1
      } ?? false
      if !settled {
        settlingHole = hole
        after(Self.postRetry) { $0.showPostStep(attempt: attempt + 1) }
        return
      }
    }
    settlingHole = nil
    if attempt > 1 {
      Logger.module.info(
        "UGC walkthrough: featured post settled in view after \(attempt, privacy: .public) looks"
      )
    }
    _ = layerView()
    holdTouches()
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.stepShown,
      [
        "step": ExpressWalkthroughState.Step.post.rawValue, "post_id": featuredID,
        "category": featuredCategory ?? "",
      ]
    )
    Logger.module.info("UGC walkthrough: post step shown on \(featuredID, privacy: .public)")
    let media = cardAnchors.media[featuredID]?.offsetBy(dx: hole.minX, dy: hole.minY)
    let tapAnchor = media.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: hole.midX, y: hole.midY)
    model.scrollDot = nil
    model.stageID = UUID()
    model.stage = .post(
      .init(
        hole: hole,
        tapAnchor: tapAnchor,
        visibleTop: collectionView.window?.safeAreaInsets.top ?? 0
      )
    )
  }

  /// "Dive in", the card or the post: its stream opens, and step 4 runs there. A tap on the
  /// post's video (`how` "video") opens the video full screen over the stream, as usual; step 4
  /// waits under it and runs once the reader swipes the video away onto the takes.
  private func diveIn(_ how: String) {
    guard running, !model.touchLocked, let post = featuredPost, let indexPath = featuredIndexPath
    else { return }
    ExpressWalkthroughState.onPostOpened(how: how, postID: post.id)
    running = false
    generation += 1
    removeLayer()
    let telemetry = dataSource.videos.telemetry
    if how == "video", let videoURL = post.mediaVideoURL {
      telemetry.opened(post, target: "video", position: indexPath.item)
      openPost(
        post,
        indexPath,
        .video(videoURL, startSeconds: dataSource.videos.handoffSeconds(for: post.id))
      )
    } else {
      telemetry.opened(post, target: "comments", position: indexPath.item)
      openPost(post, indexPath, .comments)
    }
  }

  /// The prompt steps aside; the next post the reader opens runs step 4 (the feed's `onOpen`).
  private func pickAnother() {
    guard running, !model.touchLocked else { return }
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.action,
      ["step": ExpressWalkthroughState.Step.post.rawValue, "action": "pick_another"]
    )
    Logger.module.info("UGC walkthrough: reader picks another post")
    ExpressWalkthroughState.setPickingPost(true)
    running = false
    generation += 1
    // The Home is the reader's again at once.
    removeLayer()
  }

  // MARK: Helpers

  /// The picker for the feed as it is; a feed replaced since (a reload) gets a new one. One that
  /// has featured a post still in the feed stays (moving that post up changes the order).
  private func currentPicker() -> ExpressFeaturedPostPicker {
    let ids = dataSource.posts.prefix(9).map(\.id)
    if let picker, ids == pickerPostIDs || featuredPost != nil { return picker }
    picker?.cancel()
    let picker = ExpressFeaturedPostPicker(posts: dataSource.posts)
    picker.start()
    self.picker = picker
    pickerPostIDs = ids
    return picker
  }

  private func layerView() -> ExpressWalkthroughLayerView {
    if let layer { return layer }
    let layer = ExpressWalkthroughLayerView(model: model)
    if let window = collectionView?.window {
      layer.frame = window.bounds
      window.addSubview(layer)
    }
    self.layer = layer
    return layer
  }

  private func removeLayer() {
    releaseTouches()
    scroller.stop()
    model.stage = .clear
    model.scrollDot = nil
    model.acknowledgedAt = nil
    layer?.removeFromSuperview()
    layer = nil
  }

  /// Holds every touch for the step's first moments (Android's `WalkthroughTouchLock`).
  private func holdTouches() {
    lockGeneration += 1
    let lock = lockGeneration
    model.touchLocked = true
    DispatchQueue.main.asyncAfter(deadline: .now() + ExpressWalkthroughMotion.stepTouchLock) {
      [weak self] in
      guard let self, self.lockGeneration == lock else { return }
      self.model.touchLocked = false
    }
  }

  private func releaseTouches() {
    lockGeneration += 1
    model.touchLocked = false
  }

  private func scrollToTop(_ collectionView: UICollectionView) {
    collectionView.setContentOffset(
      CGPoint(x: collectionView.contentOffset.x, y: -collectionView.adjustedContentInset.top),
      animated: false
    )
  }

  /// The part of the window the feed shows, between the toolbars.
  private static func visibleFrame(of collectionView: UICollectionView) -> CGRect {
    collectionView.convert(collectionView.bounds.inset(by: collectionView.adjustedContentInset), to: nil)
  }

  /// The address bar (or another field) is being typed in: search is over the Home. A web view
  /// keeping focus behind the new tab page doesn't count.
  private static var isEditingText: Bool {
    guard let field = ExpressFirstResponder.current as? UIView, field.window != nil else {
      return false
    }
    return field is UITextField || field is UITextView
  }
}

// MARK: - The layer

/// The Home's walkthrough layer in the window, over the browser and its toolbars. It keeps every
/// touch, whatever the SwiftUI content under the finger, and keeps screen readers inside it.
final class ExpressWalkthroughLayerView: UIView {
  private let host: UIHostingController<ExpressWalkthroughHomeOverlay>

  @MainActor
  init(model: ExpressWalkthroughHomeModel) {
    host = UIHostingController(rootView: ExpressWalkthroughHomeOverlay(model: model))
    super.init(frame: .zero)
    autoresizingMask = [.flexibleWidth, .flexibleHeight]
    accessibilityViewIsModal = true
    host.view.backgroundColor = .clear
    host.safeAreaRegions = []
    host.view.frame = bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(host.view)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    guard self.point(inside: point, with: event) else { return nil }
    return super.hitTest(point, with: event) ?? self
  }
}

/// Finds the first responder (the field being typed in, if any).
enum ExpressFirstResponder {
  private static weak var found: UIResponder?

  @MainActor
  static var current: UIResponder? {
    found = nil
    UIApplication.shared.sendAction(#selector(UIResponder.expressReportFirstResponder), to: nil, from: nil, for: nil)
    return found
  }

  fileprivate static func report(_ responder: UIResponder) {
    found = responder
  }
}

extension UIResponder {
  @objc fileprivate func expressReportFirstResponder() {
    ExpressFirstResponder.report(self)
  }
}

// MARK: - Anchors

/// Where a feed card's media and reactions rail sit in the card (Android's `getPostVideoView`,
/// `getPostMediaRail` and `getPostTapAnchor`), reported by the cards while the walkthrough is on
/// the Home. Cards report in their own coordinates, which don't change as the feed scrolls.
@MainActor
final class ExpressWalkthroughCardAnchors {
  enum Kind {
    case media
    case rail
  }

  /// The card's coordinate space, set on its outermost view.
  nonisolated static let space = "expressWalkthroughCard"

  private(set) var media: [String: CGRect] = [:]
  private(set) var rail: [String: CGRect] = [:]

  func set(_ frame: CGRect, kind: Kind, postID: String) {
    switch kind {
    case .media: media[postID] = frame
    case .rail: rail[postID] = frame
    }
  }
}

private struct ExpressWalkthroughCardAnchorsKey: EnvironmentKey {
  static let defaultValue: ExpressWalkthroughCardAnchors? = nil
}

extension EnvironmentValues {
  /// Set on the Home's feed cards while the walkthrough may feature one of them.
  var expressWalkthroughCardAnchors: ExpressWalkthroughCardAnchors? {
    get { self[ExpressWalkthroughCardAnchorsKey.self] }
    set { self[ExpressWalkthroughCardAnchorsKey.self] = newValue }
  }
}

extension View {
  /// Reports this part of a feed card to the walkthrough, when the Home asks for it.
  func expressWalkthroughCardAnchor(_ kind: ExpressWalkthroughCardAnchors.Kind, postID: String) -> some View {
    modifier(ExpressWalkthroughCardAnchorMarker(kind: kind, postID: postID))
  }
}

private struct ExpressWalkthroughCardAnchorMarker: ViewModifier {
  let kind: ExpressWalkthroughCardAnchors.Kind
  let postID: String
  @Environment(\.expressWalkthroughCardAnchors) private var anchors

  func body(content: Content) -> some View {
    // Always on, measuring only when asked: switching it on and off would rebuild the card's
    // media (its video would start over).
    let reporting = anchors != nil
    return content.onGeometryChange(for: CGRect?.self) { proxy -> CGRect? in
      reporting ? proxy.frame(in: .named(ExpressWalkthroughCardAnchors.space)) : nil
    } action: { (frame: CGRect?) in
      if let frame { anchors?.set(frame, kind: kind, postID: postID) }
    }
  }
}

// MARK: - The search bar

extension UICollectionView {
  private enum WalkthroughKeys {
    static var searchBox = 0
  }

  private final class SearchBoxBox {
    let frame: @MainActor () -> CGRect?
    init(_ frame: @escaping @MainActor () -> CGRect?) { self.frame = frame }
  }

  /// The new tab page header's search box in this collection view's content, set by the header
  /// so the walkthrough's step 1 can spotlight it.
  var expressWalkthroughSearchBox: (@MainActor () -> CGRect?)? {
    get {
      (objc_getAssociatedObject(self, &WalkthroughKeys.searchBox) as? SearchBoxBox)?.frame
    }
    set {
      objc_setAssociatedObject(
        self,
        &WalkthroughKeys.searchBox,
        newValue.map(SearchBoxBox.init),
        .OBJC_ASSOCIATION_RETAIN_NONATOMIC
      )
    }
  }
}
