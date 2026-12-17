// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import Foundation
import Growth
import Preferences
import os.log

/// The analytics events of the walkthrough and the video viewer's swipe hint, named as Android's
/// `PostHogEventKeys` names them so both apps report into the same dashboards.
enum ExpressWalkthroughEvents {
  /// `step` (search, scroll, post, video); step 3 adds `post_id` and `category`.
  static let stepShown = "Walkthrough Step Shown"
  /// `step` and `action` (reveal, skip, card, search_bar, dive_in, post, video, pick_another,
  /// picked_post, reached_stream); opening a post adds `post_id`.
  static let action = "Walkthrough Action"
  /// `nudged`: always true now that only a swipe after the nudge finishes; kept for dashboards.
  static let completed = "Walkthrough Completed"
  static let bonusTipShown = "Walkthrough Bonus Tip Shown"
  /// `dismissed_by`: got_it, swipe, rail, timeout or covered.
  static let bonusTipDismissed = "Walkthrough Bonus Tip Dismissed"
  /// `count` (1...3) and `post_id`.
  static let viewerSwipeHintShown = "Viewer Swipe Hint Shown"
}

/// Where the first-launch walkthrough is (Android's `WalkthroughState`): search bar, feed scroll,
/// featured post, the post's video stream, done.
///
/// Only an install on its first launch gets it, in any country; an install updated over an older
/// one never does (Android's `SHOW_TO_EXISTING_INSTALLS = false`). The step is kept across
/// launches, so a walkthrough cut short carries on where it was the next time the Home shows, and
/// once done it never shows again. Steps 1 to 3 run on the Home (`ExpressWalkthroughHome`), step 4
/// and the bonus tip in a post's stream (`ExpressWalkthroughReel`).
///
/// Not main-actor bound: the Home's other prompts ask `blocksNtpPrompts` from wherever they run,
/// and everything here is either `UserDefaults` or process-only flags set on the main thread.
///
/// Debug launch argument `-ExpressReplayWalkthrough YES`: the walkthrough starts over as on a
/// fresh install, its bonus tip and the video viewer's swipe hint included (Android's QA
/// Preferences replay). It replays on every launch the argument is passed.
enum ExpressWalkthroughState {
  enum Step: String {
    case search
    case scroll
    case post
    case video
    case done
  }

  /// The vertical-video take on which the bonus tip comes, counted across streams.
  static let bonusTipTake = 3

  private static let stepKey = "browser_express_walkthrough_step"
  private static let bonusTipShownKey = "browser_express_walkthrough_bonus_tip_shown"
  private static let videoTakesSeenKey = "browser_express_walkthrough_video_takes_seen"

  /// "Pick another post" took the prompt away so the reader can choose for themselves. Held for
  /// this process only: the step is still the post step, and a relaunch shows its prompt again.
  private static var pickingPost = false

  /// When the reader's first swipe finished the walkthrough in this process, for the bonus tip's
  /// delay; nil otherwise.
  private(set) static var finishedAt: Date?

  private static var defaults: UserDefaults { .standard }

  /// Runs once per process before anything reads the step: the debug replay.
  private static let launchCheck: Void = {
    #if DEBUG
    if UserDefaults.standard.bool(forKey: "ExpressReplayWalkthrough") {
      Logger.module.info("UGC walkthrough: replay requested by -ExpressReplayWalkthrough")
      replay()
    }
    #endif
  }()

  /// The current step, deciding on the first read whether this install gets a walkthrough: its
  /// first launch, in any country.
  static var step: Step {
    _ = launchCheck
    if let raw = defaults.string(forKey: stepKey), let step = Step(rawValue: raw) {
      return step
    }
    // Brave counts launches as the app starts (`AppDelegate`), before the browser's first
    // screen; 1 is the first launch after installing. Updates keep the count.
    let launches = Preferences.Review.launchCount.value
    let starts = launches <= 1
    let step: Step = starts ? .search : .done
    Logger.module.info(
      "UGC walkthrough: first read: fresh install \(starts, privacy: .public) (launch \(launches, privacy: .public)), walkthrough \(starts ? "starts" : "skipped", privacy: .public)"
    )
    defaults.set(step.rawValue, forKey: stepKey)
    // An install that never had the walkthrough doesn't get its bonus tip either.
    if !starts { defaults.set(true, forKey: bonusTipShownKey) }
    return step
  }

  static func setStep(_ step: Step) {
    _ = launchCheck
    guard defaults.string(forKey: stepKey) != step.rawValue else { return }
    defaults.set(step.rawValue, forKey: stepKey)
    pickingPost = false
    Logger.module.info("UGC walkthrough: step \(step.rawValue, privacy: .public)")
  }

  /// Settles the install question early in the process, before a later launch could count as
  /// the first read.
  static func decideEarly() {
    _ = step
  }

  /// One of the Home steps (search bar, scroll, featured post) is current.
  static var isOnHome: Bool {
    switch step {
    case .search, .scroll, .post: return true
    case .video, .done: return false
    }
  }

  /// The Home's other prompts (sign-in, notifications, default browser) wait while the
  /// walkthrough is on the Home, so they never land on top of it (Android's
  /// `WalkthroughState.blocksNtpPrompts`).
  static var blocksNtpPrompts: Bool {
    isOnHome
  }

  static var isWaitingForVideo: Bool {
    step == .video
  }

  /// The reader asked to pick a post themselves: the next post they open runs step 4.
  static var isPickingPost: Bool {
    pickingPost && step == .post
  }

  static func setPickingPost(_ picking: Bool) {
    pickingPost = picking
  }

  /// A post's stream is opening: the featured post from "Dive in" (or a tap on its video, which
  /// opens full screen over the stream), or any post the reader picked after "Pick another post".
  /// The video step takes over from here, once the stream shows uncovered.
  @MainActor
  static func onPostOpened(how: String, postID: String?) {
    guard step == .post else { return }
    pickingPost = false
    setStep(.video)
    Logger.module.info(
      "UGC walkthrough: post \(postID ?? "", privacy: .public) opened (\(how, privacy: .public))"
    )
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.action,
      ["step": Step.post.rawValue, "action": how, "post_id": postID ?? ""]
    )
  }

  /// The reader got to a vertical video in a stream on their own while the walkthrough was still
  /// on the Home, usually by tapping a video post while a Home step had stepped aside. The
  /// walkthrough moves on to the video step there, so it doesn't sit on a Home step the reader
  /// has already gone past.
  @MainActor
  static func onStreamReachedFromHome() {
    let current = step
    guard isOnHome else { return }
    setStep(.video)
    Logger.module.info(
      "UGC walkthrough: stream reached from Home step \(current.rawValue, privacy: .public): on to the video step"
    )
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.action,
      ["step": current.rawValue, "action": "reached_stream"]
    )
  }

  /// The reader's first swipe once step 4 showed.
  static func finish() {
    setStep(.done)
    finishedAt = Date()
  }

  static var isBonusTipShown: Bool {
    defaults.bool(forKey: bonusTipShownKey)
  }

  static func setBonusTipShown() {
    defaults.set(true, forKey: bonusTipShownKey)
  }

  /// Counts one more vertical-video take, up to `bonusTipTake`, and returns the count.
  static func countVideoTake() -> Int {
    var seen = defaults.integer(forKey: videoTakesSeenKey)
    guard seen < bonusTipTake else { return seen }
    seen += 1
    defaults.set(seen, forKey: videoTakesSeenKey)
    return seen
  }

  /// QA only: the walkthrough starts over as on a fresh install, bonus tip and the video viewer's
  /// swipe hint included, the next time the Home is on screen. Readers get no replay.
  private static func replay() {
    defaults.set(Step.search.rawValue, forKey: stepKey)
    defaults.set(false, forKey: bonusTipShownKey)
    defaults.set(0, forKey: videoTakesSeenKey)
    pickingPost = false
    finishedAt = nil
    ExpressViewerSwipeHint.resetForQa()
  }
}
