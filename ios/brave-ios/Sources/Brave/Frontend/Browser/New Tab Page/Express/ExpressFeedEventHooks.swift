// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import ExpressCore
import SwiftUI
import UIKit

// Where the comments sheet and its screens meet the feed events (Android's
// `BrowserExpressCommentsBottomSheetFragment` parts of `FeedEvents`, `FeedSlot` and
// `TakeViews`).

// MARK: - A story's comments, open

/// A story's comments sheet from opening to closing, for its `comments_open` event: the feed
/// slot it was opened from (`ExpressFeedSlot.claimOpenedFromFeed`), when it opened on the
/// foreground clock, and how far through the takes the reader got. Only for a post's comments.
@MainActor
enum ExpressCommentsVisit {
  private final class Visit {
    let slot: ExpressFeedSlot?
    let openedAtMs: Int64
    var maxScrollDepth: Double = -1
    var isClosing = false

    init(slot: ExpressFeedSlot?, openedAtMs: Int64) {
      self.slot = slot
      self.openedAtMs = openedAtMs
    }
  }

  private static var visits: [String: Visit] = [:]

  /// The sheet for `postID` came up. A sheet already open (back from something over it) goes on.
  static func begin(postID: String) {
    guard visits[postID] == nil else { return }
    visits[postID] = Visit(
      slot: ExpressFeedSlot.claimOpenedFromFeed(postID),
      openedAtMs: ExpressFeedSession.shared.foregroundClockMs
    )
  }

  /// The feed card slot the sheet for `postID` was opened from; nil when not from the feed.
  static func slot(for postID: String?) -> ExpressFeedSlot? {
    postID.flatMap { visits[$0]?.slot }
  }

  /// The reader has got `depth` (0 to 1) of the way through the story's takes.
  static func noteScrollDepth(postID: String, depth: Double) {
    guard let visit = visits[postID], depth > visit.maxScrollDepth else { return }
    visit.maxScrollDepth = min(1, depth)
  }

  /// The sheet is on its way out (or the reader is swiping it down): takes leaving the screen
  /// now leave by "back".
  static func setClosing(postID: String, _ closing: Bool) {
    visits[postID]?.isClosing = closing
  }

  static func isClosing(postID: String) -> Bool {
    visits[postID]?.isClosing ?? false
  }

  /// The sheet has gone: the takes on screen leave with it, before the sheet's own event.
  static func end(postID: String) {
    guard let visit = visits.removeValue(forKey: postID) else { return }
    ExpressTakeViews.endStream(postID: postID, endedBy: .back)
    ExpressFeedEvents.shared.recordCommentsOpen(
      postID: postID,
      slot: visit.slot,
      timeSpentMs: ExpressFeedSession.shared.foregroundClockMs - visit.openedAtMs,
      scrollDepth: visit.maxScrollDepth
    )
  }
}

/// Follows the comments sheet's controller for `ExpressCommentsVisit`: it begins when the sheet
/// appears and ends when the sheet is dismissed (not when something is presented over it).
struct ExpressCommentsVisitProbe: UIViewControllerRepresentable {
  let target: ExpressCommentsTarget

  func makeUIViewController(context: Context) -> ProbeController {
    ProbeController(postID: Self.postID(of: target))
  }

  func updateUIViewController(_ controller: ProbeController, context: Context) {}

  /// A post's own comments; a stream of takes from several posts has no one story.
  private static func postID(of target: ExpressCommentsTarget) -> String? {
    if case .post(let id, _) = target, ExpressFeedEvents.isObjectID(id) { return id }
    return nil
  }

  final class ProbeController: UIViewController {
    private let postID: String?

    init(postID: String?) {
      self.postID = postID
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
      view = UIView()
      view.isUserInteractionEnabled = false
      view.backgroundColor = .clear
    }

    /// The controller the sheet was presented as.
    private var sheet: UIViewController {
      var top: UIViewController = self
      while let parent = top.parent { top = parent }
      return top
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      guard let postID else { return }
      ExpressCommentsVisit.begin(postID: postID)
      // A swipe down that the reader took back.
      ExpressCommentsVisit.setClosing(postID: postID, false)
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      guard let postID, sheet.isBeingDismissed else { return }
      ExpressCommentsVisit.setClosing(postID: postID, true)
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      let sheet = self.sheet
      guard let postID, sheet.isBeingDismissed || sheet.presentingViewController == nil else {
        return
      }
      ExpressCommentsVisit.end(postID: postID)
    }
  }
}

// MARK: - Not interested, from a take

/// "Not interested" from one of a story's own takes (Android's `notInterestedInTake`): the server
/// hides the whole story for the reader from now on, and learns from the take.
@MainActor
enum ExpressTakeNotInterested {
  /// Whether `take`'s menu offers it: a post's own takes, not replies, not a web page's comments,
  /// not a sending card.
  static func isOffered(for take: ExpressComment, in model: ExpressCommentsListModel) -> Bool {
    guard case .root = model.mode, !model.isTakesStream else { return false }
    return storyID(of: model) != nil && ExpressFeedEvents.isObjectID(take.id)
  }

  /// The menu item's action for `take`, or nil when its menu doesn't offer it.
  static func action(for take: ExpressComment, in model: ExpressCommentsListModel) -> (() -> Void)? {
    guard isOffered(for: take, in: model) else { return nil }
    return { [weak model] in
      guard let model else { return }
      mark(take, in: model)
    }
  }

  static func mark(_ take: ExpressComment, in model: ExpressCommentsListModel) {
    guard isOffered(for: take, in: model), let postID = storyID(of: model) else { return }
    ExpressTakeViews.end(takeID: take.id, endedBy: .other)
    ExpressFeedEvents.shared.recordNotInterested(
      postID: postID,
      takeID: take.id,
      slot: ExpressFeedSlot.forTake(take.id)
    )
    ExpressAnalytics.shared.capture("Take Not Interested", ["post_id": postID, "take_id": take.id])
    model.removeComment(take.id)
    // The screen's toast host shows it, long, as Android's `Toast.LENGTH_LONG`.
    model.errorMessage = "Got it. You won't see this story in your feed again."
  }

  private static func storyID(of model: ExpressCommentsListModel) -> String? {
    if case .post(let id, _) = model.rootTarget, ExpressFeedEvents.isObjectID(id) { return id }
    return nil
  }
}

// MARK: - A take's video, playing

/// Tells `ExpressTakeViews` when one take's player plays, with or without sound, and when it
/// loops (Android's `CommentListAdapter.reportTakePlaying` and `onPositionDiscontinuity`). The
/// reel's players loop through `AVPlayerLooper`, which moves to a fresh item at each end.
@MainActor
final class ExpressTakePlayObserver {
  private weak var player: AVPlayer?
  private var takeID: String?
  private var observations: [NSKeyValueObservation] = []
  private var isPlaying = false
  private var soundOn = false

  /// Follows `player` as `takeID`'s video; nil for none. The take it followed before stops.
  func follow(_ player: AVPlayer?, takeID: String?) {
    guard player !== self.player || takeID != self.takeID else { return }
    stop()
    guard let player, let takeID else { return }
    self.player = player
    self.takeID = takeID
    observations = [
      player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
      },
      player.observe(\.isMuted, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
      },
      player.observe(\.volume, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
      },
      player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.itemChanged() } }
      },
    ]
  }

  /// The player is going: its take's video stops playing, whatever the player says.
  func stop() {
    observations = []
    if let takeID, isPlaying {
      ExpressTakeViews.playing(takeID: takeID, isPlaying: false, soundOn: false, lengthMs: 0)
    }
    player = nil
    takeID = nil
    isPlaying = false
    soundOn = false
  }

  private func update() {
    guard let player, let takeID else { return }
    let playing = player.timeControlStatus == .playing
    let sound = !player.isMuted && player.volume > 0
    guard playing != isPlaying || (playing && sound != soundOn) else { return }
    isPlaying = playing
    soundOn = sound
    ExpressTakeViews.playing(takeID: takeID, isPlaying: playing, soundOn: sound, lengthMs: lengthMs)
  }

  /// A looper moving on to its next copy of the video: a loop past the end.
  private func itemChanged() {
    guard isPlaying, let takeID else { return }
    ExpressTakeViews.looped(takeID: takeID)
  }

  private var lengthMs: Int64 {
    guard let seconds = player?.currentItem?.duration.seconds, seconds.isFinite, seconds > 0
    else { return 0 }
    return Int64(seconds * 1000)
  }
}

// MARK: - The post's video, full screen

/// Whether the post's full-screen video is over the comments; the takes under it aren't seen
/// (Android's `GlobalVideoPlaybackManager.isHeld`).
@MainActor
final class ExpressPostViewerPresence: ObservableObject {
  static let shared = ExpressPostViewerPresence()
  @Published var isOpen = false
}

// MARK: - Feed toasts

/// A toast over the whole window, for the Home feed, which has no toast host of its own (the
/// comments' pill, as `BVC+ExpressCommentsPill` shows it): Android's `Toast` from the feed.
@MainActor
enum ExpressFeedToast {
  static func show(_ message: String, length: ExpressToast.Length = .short, in view: UIView?) {
    guard let window = view?.window else { return }
    let host = UIHostingController(
      rootView: ExpressToastView(toast: ExpressToast(message: message, length: length))
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    )
    let toast = host.view!
    toast.backgroundColor = .clear
    toast.isUserInteractionEnabled = false
    toast.translatesAutoresizingMaskIntoConstraints = false
    window.addSubview(toast)
    NSLayoutConstraint.activate([
      toast.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      toast.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      // Clear of the bottom toolbar.
      toast.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -72),
      toast.heightAnchor.constraint(equalToConstant: 140),
    ])
    toast.alpha = 0
    UIAccessibility.post(notification: .announcement, argument: message)
    UIView.animate(withDuration: 0.29) { toast.alpha = 1 }
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(length.seconds * 1_000_000_000))
      UIView.animate(withDuration: 0.36) {
        toast.alpha = 0
      } completion: { _ in
        toast.removeFromSuperview()
        _ = host
      }
    }
  }
}

// MARK: - A feed card's ⋯ menu

/// Share, "Hide sports stories" and "Hide #IPLFinal" from a Home feed card (Android's
/// `PostListAdapter.sharePost`, `muteTopic` and `muteHashtag`).
@MainActor
enum ExpressFeedCardActions {
  /// Shares the post's page on the website (getugc.app), which opens the post in the app for
  /// people who have it. The app picked is the `share` event's channel.
  static func share(_ post: ExpressPost, position: Int, from view: UIView?) {
    guard let link = ExpressShareLinks.forPost(post.id, by: ExpressShareLinks.storedSharerID)
    else { return }
    ExpressAnalytics.shared.capture(
      "Post Shared",
      ["post_id": post.id, "surface": "feed", "position": position]
    )
    let slot = post.feedSlot
    ExpressShareSheet.present([link]) { activity in
      ExpressShareChannel.report(activityType: activity, postID: post.id, takeID: nil, slot: slot)
    }
  }

  /// The server leaves the topic out from the next page on; its cards go now.
  static func muteTopic(_ topic: String, dataSource: ExpressFeedDataSource, from view: UIView?) {
    ExpressFeedControls.shared.setTopicMuted(topic, muted: true)
    ExpressAnalytics.shared.capture("Feed Topic Muted", ["topic": topic])
    dataSource.removeMutedPosts()
    ExpressFeedToast.show(
      "You won't see \(ExpressFeedControls.topicLabel(topic)) stories. Change this in Settings › Your feed.",
      length: .long,
      in: view
    )
  }

  static func muteHashtag(_ hashtag: String, dataSource: ExpressFeedDataSource, from view: UIView?) {
    ExpressFeedControls.shared.setHashtagMuted(hashtag, muted: true)
    ExpressAnalytics.shared.capture("Feed Hashtag Muted", ["hashtag": hashtag])
    dataSource.removeMutedPosts()
    ExpressFeedToast.show(
      "You won't see #\(hashtag). Change this in Settings › Your feed.",
      length: .long,
      in: view
    )
  }
}
