// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import Foundation
import QuartzCore
import os.log

/// Turns what the Home feed shows into `ExpressFeedEvents` and PostHog (Android's
/// `PostListAdapter` rules), and counts the posts scrolled past for the Home's asks
/// (`ExpressNtpScrollPrompts`):
/// - a card is on screen at 50% visible (of the card, or of the screen for tall cards); its time
///   counts only while the page is showing and nothing covers it;
/// - a card on screen for half a second is a `story_impression`, sent when that stretch ends
///   with its time on screen: once per card per feed page (`requestId|postId`), however often the
///   page is shown again or the card scrolls back;
/// - "Not interested" waits until its "Post hidden · Undo" row leaves the screen, the feed
///   leaves, or the app goes to the background;
/// - each showing of the feed ends with PostHog's `Feed Session Ended` totals;
/// - each post that goes up past the top of the feed counts once towards the notification and
///   default-browser asks, which are checked once the feed stops.
///
/// The post's own video is not a take: its watching only counts in those totals.
@MainActor
final class ExpressFeedTelemetry {
  private(set) var isActive = false

  /// A card counts as seen once it has been on screen this long.
  private static let minImpressionMs: Int64 = 500
  /// Cards already reported seen, by `impressionKey`, newest last; process-wide, as Android's.
  private static var impressionsSent: Set<String> = []
  private static var impressionsSentOrder: [String] = []
  private static let maxImpressionsSent = 2000

  /// A card's time on screen in this showing of the feed.
  private final class Impression {
    let postID: String
    let slot: ExpressFeedSlot?
    let position: Int
    /// `CACurrentMediaTime` when it last came on screen; nil while off it.
    var visibleSince: CFTimeInterval?
    var totalMs: Int64 = 0
    var reported = false

    init(postID: String, slot: ExpressFeedSlot?, position: Int) {
      self.postID = postID
      self.slot = slot
      self.position = position
    }
  }

  private var impressions: [String: Impression] = [:]
  private var newTakesShown: Set<String> = []
  /// What the reader did in this showing, for `Feed Session Ended`.
  private var postsOpened = 0
  private var postsHidden = 0
  private var videoWatchMs: Int64 = 0
  private var videoSince: (postID: String, at: CFTimeInterval)?
  /// "Post hidden · Undo" rows on screen.
  private var hiddenRowsOnScreen: Set<String> = []

  /// Posts whose "N new takes" callout is showing, with the count (for `New Takes Shown`).
  var newTakesCounts: [String: Int] = [:]

  /// One card in one feed page: the same post in a refreshed page is seen anew.
  private static func impressionKey(_ post: ExpressPost) -> String {
    "\(post.requestID ?? "")|\(post.id)"
  }

  // MARK: Showing and activity

  /// The new tab page came on screen: a fresh count.
  func pageAppeared() {
    endImpressions(stillOnScreen: [])
    reportFeedSession()
  }

  /// The new tab page left the screen: what was on it stops being seen, a "Not interested" can
  /// no longer be undone, and the events go out.
  func pageLeft() {
    endImpressions(stillOnScreen: [])
    videoStopped()
    hiddenRowsOnScreen = []
    let events = ExpressFeedEvents.shared
    events.releaseAllHeld()
    events.flush(reason: "feed_left")
    reportFeedSession()
  }

  /// Asked for what's on screen when the feed becomes active again (no scroll needed).
  var onBecameActive: (() -> Void)?

  /// Showing and uncovered (and the app in front).
  func setActive(_ active: Bool) {
    guard active != isActive else { return }
    isActive = active
    if active {
      onBecameActive?()
    } else {
      endImpressions(stillOnScreen: [])
      videoStopped()
    }
  }

  /// `Feed Session Ended`, unless nothing was seen or opened; then a fresh count.
  private func reportFeedSession() {
    let reported = impressions.values.filter(\.reported)
    defer {
      impressions = [:]
      newTakesShown = []
      postsOpened = 0
      postsHidden = 0
      videoWatchMs = 0
    }
    guard !reported.isEmpty || postsOpened > 0 else { return }
    ExpressAnalytics.shared.capture(
      "Feed Session Ended",
      [
        "posts_seen": reported.count,
        "deepest_position": reported.map(\.position).max() ?? -1,
        "seen_ms": reported.reduce(Int64(0)) { $0 + $1.totalMs },
        "posts_opened": postsOpened,
        "posts_hidden": max(0, postsHidden),
        "video_watch_ms": videoWatchMs,
      ]
    )
  }

  // MARK: Impressions

  /// The posts at least half on screen now, each with its place in the list.
  func updateOnScreen(_ visible: [(post: ExpressPost, position: Int)]) {
    guard isActive else {
      endImpressions(stillOnScreen: [])
      return
    }
    countPostsPassed(visible)
    let now = CACurrentMediaTime()
    var onScreen: Set<String> = []
    for (post, position) in visible {
      let key = Self.impressionKey(post)
      onScreen.insert(key)
      if let count = newTakesCounts[post.id], newTakesShown.insert(post.id).inserted {
        ExpressAnalytics.shared.capture("New Takes Shown", ["post_id": post.id, "count": count])
      }
      let impression =
        impressions[key]
        ?? {
          let new = Impression(postID: post.id, slot: post.feedSlot, position: position)
          impressions[key] = new
          return new
        }()
      if impression.visibleSince == nil { impression.visibleSince = now }
    }
    endImpressions(stillOnScreen: onScreen)
  }

  /// Stops the clock of every card on screen until now except `stillOnScreen`, and reports each
  /// that has now been on screen for half a second, once per feed page.
  private func endImpressions(stillOnScreen: Set<String>) {
    let now = CACurrentMediaTime()
    for (key, impression) in impressions {
      guard let since = impression.visibleSince, !stillOnScreen.contains(key) else { continue }
      impression.totalMs += Int64((now - since) * 1000)
      impression.visibleSince = nil
      guard !impression.reported, impression.totalMs >= Self.minImpressionMs else { continue }
      impression.reported = true
      guard Self.noteSent(key) else { continue }
      ExpressFeedEvents.shared.recordStoryImpression(
        postID: impression.postID,
        slot: impression.slot,
        timeOnScreenMs: impression.totalMs
      )
    }
  }

  /// Whether `key` is reported for the first time.
  private static func noteSent(_ key: String) -> Bool {
    guard impressionsSent.insert(key).inserted else { return false }
    impressionsSentOrder.append(key)
    if impressionsSentOrder.count > maxImpressionsSent {
      let drop = impressionsSentOrder.count - maxImpressionsSent
      impressionsSent.subtract(impressionsSentOrder.prefix(drop))
      impressionsSentOrder.removeFirst(drop)
    }
    return true
  }

  // MARK: Posts scrolled past

  /// How many posts of the list on screen have gone up past the top of the feed, at the
  /// furthest the reader has scrolled it (Android's `BraveNewTabPageLayout.mMaxPostsPassed`).
  /// Only going further counts, so scrolling back and down again counts nothing twice.
  private var maxPostsPassed = 0
  /// The post seen at each place in the list. Android keeps its count per new tab page, each
  /// with posts of its own; here every page shows the one shared feed, so a post turning up at a
  /// place that held another means the list was replaced (a fresh first page, a refresh, a reset)
  /// or shifted (posts muted or hidden rows dropped), and the count goes on from where the
  /// reader now is.
  private var postIDsByPlace: [Int: String] = [:]

  /// Every post above the first one on screen has been scrolled past (Android's
  /// `countPostsScrolledPast` takes the first item showing at all; here a post leaves the screen
  /// once less than half of it shows, half a card sooner). New ones are recorded, and once the
  /// feed stops, the Home checks whether an ask has come due.
  private func countPostsPassed(_ visible: [(post: ExpressPost, position: Int)]) {
    guard let first = visible.map({ $0.position }).min() else { return }
    let listChanged = visible.contains { item in
      postIDsByPlace[item.position].map { $0 != item.post.id } ?? false
    }
    if listChanged {
      postIDsByPlace = [:]
      maxPostsPassed = first
      Logger.module.info(
        "UGC prompts: the feed's posts changed, counting on from post \(first, privacy: .public)"
      )
    }
    for item in visible { postIDsByPlace[item.position] = item.post.id }
    guard first > maxPostsPassed else { return }
    ExpressNtpScrollPrompts.recordPostsPassed(first - maxPostsPassed)
    maxPostsPassed = first
    ExpressNtpScrollPrompts.afterScrolling {
      NotificationCenter.default.post(name: .expressHomeFeedPostsPassed, object: nil)
    }
  }

  // MARK: Not interested

  /// The "Post hidden · Undo" rows on screen now: one that scrolled away can't be undone any
  /// more, so its "Not interested" goes.
  func updateHiddenRows(_ visible: Set<String>) {
    for id in hiddenRowsOnScreen.subtracting(visible) {
      ExpressFeedEvents.shared.releaseHeld(id)
    }
    hiddenRowsOnScreen = visible
  }

  /// "Not interested" (`undo` false) or its undo.
  func hid(_ post: ExpressPost, undo: Bool, position: Int) {
    if undo {
      ExpressFeedEvents.shared.cancelHeld(post.id)
      postsHidden -= 1
    } else {
      ExpressFeedEvents.shared.holdNotInterested(key: post.id, postID: post.id, slot: post.feedSlot)
      postsHidden += 1
      hiddenRowsOnScreen.insert(post.id)
    }
    ExpressAnalytics.shared.capture(
      undo ? "Post Unhidden" : "Post Hidden",
      ["post_id": post.id, "position": position]
    )
  }

  // MARK: Video

  /// The card's video started playing (or its sound changed: one stretch, as far as the totals
  /// go).
  func videoStarted(postID: String, audible: Bool, durationMs: Int64) {
    if videoSince?.postID == postID { return }
    videoStopped()
    videoSince = (postID, CACurrentMediaTime())
  }

  func videoStopped() {
    guard let since = videoSince else { return }
    videoSince = nil
    videoWatchMs += max(0, Int64((CACurrentMediaTime() - since.at) * 1000))
  }

  // MARK: Taps

  /// The post was tapped through to `target`: "comments", "video" or "article". Its comments,
  /// when they close, report the feed slot they came from.
  func opened(_ post: ExpressPost, target: String, position: Int) {
    postsOpened += 1
    if target != "article" {
      ExpressFeedSlot.noteOpenedFromFeed(post.id, slot: post.feedSlot)
    }
    ExpressAnalytics.shared.capture(
      "Post Clicked On",
      ["post_id": post.id, "target": target, "position": position]
    )
  }
}
