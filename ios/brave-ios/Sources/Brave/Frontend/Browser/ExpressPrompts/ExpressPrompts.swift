// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import Foundation
import SwiftUI
import UIKit
import os.log

// MARK: - Home feed scroll prompts

/// The two asks the Home feed makes, spaced out by scrolling (Android's `NtpScrollPrompts`): the
/// notification permission once the reader has scrolled past 5 posts, the default-browser sheet
/// once they are past 10. Posts are counted over all sessions (`ExpressFeedTelemetry` counts the
/// ones that go up past the top of the feed).
///
/// Every ask waits until 5 more posts have gone by since the one before, so two never come back
/// to back. That includes the once-per-install first default-browser ask
/// (`ExpressDefaultBrowserPrompt.firstAskDone`), iOS's stand-in for Android's launch-time ones.
///
/// This replaced the comment-drag count (Android's `CommentScrollPrompts`). An install that had
/// it starts its post count at 0; what it was already asked stays asked: the new tab page's
/// notification ask keeps its "asked" flag (`ExpressPushManager`), and the default-browser sheet
/// its "Next" cap and first ask.
@MainActor
enum ExpressNtpScrollPrompts {
  static let notificationPromptPosts = 5
  static let defaultBrowserPromptPosts = 10
  /// Posts to scroll past between one ask and the next.
  static let postsBetweenPrompts = 5

  private static let postsPassedKey = "express.ntp.posts_passed"
  private static let lastPromptAtPostsKey = "express.ntp.last_prompt_at_posts"
  /// The comment-drag count this replaced; its drags say nothing about posts, so it's dropped.
  private static let legacyCommentScrollsKey = "express.comments.scroll_count"

  /// The two asks, notifications first.
  enum Ask {
    case notifications
    case defaultBrowser
  }

  /// Once per launch, from the browser coming up (`installExpressPrompts`): drops the old count
  /// and, in Debug builds, applies `-ExpressNtpPostsPassed`.
  static func start() {
    guard !didStart else { return }
    didStart = true
    let defaults = UserDefaults.standard
    if let scrolls = defaults.object(forKey: legacyCommentScrollsKey) as? Int {
      defaults.removeObject(forKey: legacyCommentScrollsKey)
      let posts = postsPassed
      Logger.module.info(
        "UGC prompts: dropped the old comment-scroll count (\(scrolls, privacy: .public)), posts passed \(posts, privacy: .public)"
      )
    }
    #if DEBUG
    // `-ExpressNtpPostsPassed 9`: start this launch as if the reader had scrolled past that many
    // posts, with no earlier ask to wait on, to bring either ask close for testing.
    if let raw = defaults.string(forKey: "ExpressNtpPostsPassed"), let posts = Int(raw),
      posts >= 0
    {
      defaults.set(posts, forKey: postsPassedKey)
      defaults.removeObject(forKey: lastPromptAtPostsKey)
      Logger.module.info(
        "UGC prompts: debug posts passed set to \(posts, privacy: .public), last ask cleared"
      )
    }
    #endif
  }

  private static var didStart = false

  static var postsPassed: Int { UserDefaults.standard.integer(forKey: postsPassedKey) }

  /// `posts` more posts have gone up past the top of the Home feed.
  static func recordPostsPassed(_ posts: Int) {
    guard posts > 0 else { return }
    let total = postsPassed + posts
    UserDefaults.standard.set(total, forKey: postsPassedKey)
    Logger.module.info(
      "UGC prompts: \(posts, privacy: .public) more post(s) passed, \(total, privacy: .public) in all"
    )
  }

  /// The post count at the last ask; -1 before the first.
  static var lastPromptAtPosts: Int {
    UserDefaults.standard.object(forKey: lastPromptAtPostsKey) as? Int ?? -1
  }

  /// An ask was just made: the next waits for another `postsBetweenPrompts` posts.
  static func markPromptShown() {
    UserDefaults.standard.set(postsPassed, forKey: lastPromptAtPostsKey)
  }

  static func isSpacedFromLastPrompt(_ posts: Int) -> Bool {
    let last = lastPromptAtPosts
    return last < 0 || posts >= last + postsBetweenPrompts
  }

  /// The ask that's due on the Home now, notifications first, or nil (Android's
  /// `NtpScrollPrompts.maybeShowOnNtp`). The ask returned counts as made, before it shows, so a
  /// check arriving while it comes up finds the next one 5 posts away. The caller has checked
  /// that the Home is in front with nothing over it.
  ///
  /// - Parameter notificationBlock: why the notification ask can't be made (already asked from
  ///   the Home, permission already decided), or nil when the system would show its dialog
  ///   (`ExpressPushManager.newTabPageAskBlockReason`).
  static func takeDueAsk(notificationBlock: String?) -> Ask? {
    let posts = postsPassed
    let last = lastPromptAtPosts
    #if DEBUG
    if ExpressDefaultBrowserPrompt.isForcedForTesting,
      !ExpressDefaultBrowserPrompt.shownThisLaunch
    {
      markPromptShown()
      Logger.module.info(
        "UGC prompts: ask default browser (forced), \(posts, privacy: .public) posts"
      )
      return .defaultBrowser
    }
    #endif
    guard isSpacedFromLastPrompt(posts) else {
      let next = last + postsBetweenPrompts
      Logger.module.info(
        "UGC prompts: no ask, \(posts, privacy: .public) posts, waiting for \(next, privacy: .public) (last ask at \(last, privacy: .public))"
      )
      return nil
    }
    let notificationReason =
      posts < notificationPromptPosts ? "posts_\(posts)" : notificationBlock
    if notificationReason == nil {
      markPromptShown()
      Logger.module.info(
        "UGC prompts: ask notifications, \(posts, privacy: .public) posts (last ask at \(last, privacy: .public))"
      )
      return .notifications
    }
    let defaultBrowserReason = ExpressDefaultBrowserPrompt.blockReason()
    guard let defaultBrowserReason else {
      markPromptShown()
      let which = ExpressDefaultBrowserPrompt.firstAskDone ? "" : " (first ask)"
      Logger.module.info(
        "UGC prompts: ask default browser\(which, privacy: .public), \(posts, privacy: .public) posts (last ask at \(last, privacy: .public))"
      )
      return .defaultBrowser
    }
    let notifications = notificationReason ?? ""
    Logger.module.info(
      "UGC prompts: no ask, \(posts, privacy: .public) posts; notifications \(notifications, privacy: .public), default browser \(defaultBrowserReason, privacy: .public)"
    )
    return nil
  }

  private static var scrollEndTimer: Timer?

  /// Runs `action` once the reader has stopped scrolling, `delay` after the last call: from a
  /// default-mode timer, which the main run loop holds back while a scroll view is dragged or
  /// still gliding (it runs in `UITrackingRunLoopMode` then). Android checks for an ask when the
  /// feed goes idle (`SCROLL_STATE_IDLE`): the asks come between scrolls, never in one. A later
  /// call replaces one still waiting.
  static func afterScrolling(delay: TimeInterval = 0.3, _ action: @escaping @MainActor () -> Void) {
    scrollEndTimer?.invalidate()
    let timer = Timer(timeInterval: delay, repeats: false) { _ in
      MainActor.assumeIsolated {
        scrollEndTimer = nil
        action()
      }
    }
    RunLoop.main.add(timer, forMode: .default)
    scrollEndTimer = timer
  }

  /// A scroll view is being dragged or is still gliding.
  static var isScrolling: Bool { RunLoop.main.currentMode == .tracking }
}

// MARK: - Default browser

/// "Set Express Browser as your default browser" (Android's `SetDefaultBrowserBottomSheet`).
/// iPhone apps can't make themselves the default; "Next" opens the app's page in Settings,
/// where "Default Browser App" is.
enum ExpressDefaultBrowserPrompt {
  /// After this many "Next" taps it stops asking (Android's forced-prompt cap).
  static let maxNextTaps = 2
  private static let nextTapsKey = "express.default_browser.next_taps"
  /// At most once per launch.
  @MainActor static var shownThisLaunch = false
  /// The sheet is on screen (Android's `BraveSetDefaultBrowserUtils.isBottomSheetVisible`); the
  /// background-play rating waits while it is.
  @MainActor static var isShowing = false

  static var nextTaps: Int { UserDefaults.standard.integer(forKey: nextTapsKey) }

  static func noteNextTap() {
    UserDefaults.standard.set(nextTaps + 1, forKey: nextTapsKey)
  }

  /// Android's welcome flow opens with the system "set as default browser" dialog
  /// (`WelcomeOnboardingActivity.handleSetAsDefaultStep`), so new installs are asked once before
  /// any posts are scrolled past; iOS asks once per install, the first time the new tab page is
  /// free. Like every Home ask it then holds the next one off for 5 posts.
  private static let firstAskKey = "express.default_browser.first_asked"
  static var firstAskDone: Bool { UserDefaults.standard.bool(forKey: firstAskKey) }
  static func noteShown() { UserDefaults.standard.set(true, forKey: firstAskKey) }

  #if DEBUG
  /// `-ExpressForceDefaultBrowserPrompt YES`: show it on the new tab page (once per launch),
  /// whatever the post count, for testing.
  static var isForcedForTesting: Bool {
    UserDefaults.standard.bool(forKey: "ExpressForceDefaultBrowserPrompt")
  }
  #endif

  /// Whether the sheet may come now. The background-play rating and the golden shortcut wait
  /// while it is (Android's `shouldShowDefaultBrowserDialog` check in theirs).
  @MainActor static var isDue: Bool { blockReason() == nil }

  /// Why the sheet isn't due now, or nil when it is (Android's `NtpScrollPrompts.maybeShowOnNtp`
  /// conditions for it, with `isDefaultBrowserPromptDue`'s spacing). Android's Home path
  /// doesn't look at the server's `enableDefaultBrowser`; only its launch-count prompt does,
  /// which iOS doesn't have.
  @MainActor static func blockReason() -> String? {
    #if DEBUG
    if isForcedForTesting { return shownThisLaunch ? "shown_this_launch" : nil }
    #endif
    if shownThisLaunch { return "shown_this_launch" }
    if nextTaps >= maxNextTaps { return "next_tap_cap" }
    let posts = ExpressNtpScrollPrompts.postsPassed
    if firstAskDone, posts < ExpressNtpScrollPrompts.defaultBrowserPromptPosts {
      return "posts_\(posts)"
    }
    if !ExpressNtpScrollPrompts.isSpacedFromLastPrompt(posts) { return "spacing" }
    if DefaultBrowserHelper.isBraveLikelyDefaultBrowser() { return "already_default" }
    return nil
  }
}

struct ExpressDefaultBrowserSheet: View {
  var onNext: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      // The UGC app icon, as Android's sheet shows it (be_logo) beside the title.
      Image("ugc-app-icon", bundle: .module)
        .resizable()
        .frame(width: 52, height: 52)
        .padding(.top, 28)
        .accessibilityHidden(true)
      Text("To improve your privacy, set UGC as your default browser")
        .font(.system(size: 20, weight: .semibold))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 16)
      Text("On the next screen, tap Default Browser App and choose UGC.")
        .font(.system(size: 15))
        .foregroundColor(.secondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 10)
      Button(action: onNext) {
        Text("Next")
          .font(.system(size: 16, weight: .semibold))
          .foregroundColor(.white)
          .frame(maxWidth: .infinity, minHeight: 50)
          .background(RoundedRectangle(cornerRadius: 25).fill(Color(expressARGB: 0xFF57_7DFF)))
      }
      .buttonStyle(.plain)
      .padding(.top, 24)
    }
    .padding(.horizontal, 24)
    .padding(.bottom, 20)
  }
}

// MARK: - Back to the new tab page

/// After the app has been away longer than the server's `ntpLaunchDelay`, coming back lands on
/// the new tab page (Android's dormant-cooldown redirect in `BraveActivity`). Opening the app
/// through a link or a notification, or returning from picture in picture, keeps the reader
/// where they were.
@MainActor
final class ExpressNewTabReturn {
  private static let backgroundedAtKey = "express.app.backgrounded_at"
  /// Links and notifications that arrive around the return win over it.
  private var suppressedUntil = Date.distantPast
  private var observers: [NSObjectProtocol] = []

  /// Called once the return is due and nothing has claimed the screen.
  var perform: (() -> Void)?

  func start() {
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil,
        queue: .main
      ) { _ in
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.backgroundedAtKey)
      }
    )
    observers.append(
      center.addObserver(
        forName: UIApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.becameActive() }
      }
    )
  }

  /// A link or notification brought the app forward: stay with it.
  func suppress() {
    suppressedUntil = Date().addingTimeInterval(3)
  }

  private func becameActive() {
    let defaults = UserDefaults.standard
    let backgroundedAt = defaults.double(forKey: Self.backgroundedAtKey)
    defaults.removeObject(forKey: Self.backgroundedAtKey)
    let awayMs = (Date().timeIntervalSince1970 - backgroundedAt) * 1000
    var limit = Double(ExpressRemoteConfigStore.current.ntpLaunchDelayMs)
    #if DEBUG
    // `-ExpressNTPLaunchDelayMs 5000`: a short wait, for testing.
    let override = defaults.double(forKey: "ExpressNTPLaunchDelayMs")
    if override > 0 { limit = override }
    #endif
    Logger.module.info(
      "Express NTP return: away \(Int(awayMs), privacy: .public) ms, limit \(Int(limit), privacy: .public) ms"
    )
    guard backgroundedAt > 0, awayMs > limit else { return }
    // Give link and notification handlers a moment to claim the screen first.
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(700))
      guard let self, Date() >= self.suppressedUntil else { return }
      self.perform?()
    }
  }
}

extension Notification.Name {
  /// The new tab page came on screen (its prompts may be due).
  static let expressNewTabPageDidAppear = Notification.Name("ExpressNewTabPageDidAppear")
  /// The Home feed scrolled more posts up past its top and has stopped: an ask may have come due
  /// (Android's `BraveNewTabPageLayout` calling `maybeShowNtpPrompts` at `SCROLL_STATE_IDLE`).
  static let expressHomeFeedPostsPassed = Notification.Name("ExpressHomeFeedPostsPassed")
}

// MARK: - App Store update

/// "A new version is available" (Android's update check, on the App Store's terms): at most
/// once a day, the App Store's listing for this app is compared with the running version.
/// Nothing is shown until the app is listed, or for a version the reader already passed over.
enum ExpressAppStoreUpdate {
  struct Release: Equatable {
    let version: String
    let storeURL: URL
  }

  private static let checkedAtKey = "express.update.checked_at"
  private static let skippedVersionKey = "express.update.skipped_version"

  static var currentVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
  }

  /// A newer release the reader hasn't passed over, or nil.
  static func checkIfDue() async -> Release? {
    let defaults = UserDefaults.standard
    #if DEBUG
    // `-ExpressFakeStoreVersion 99.0`: pretend the App Store has this version, to see the alert.
    if let fake = defaults.string(forKey: "ExpressFakeStoreVersion"), isNewer(fake, than: currentVersion) {
      return Release(version: fake, storeURL: URL(string: "https://apps.apple.com/app/id0")!)
    }
    #endif
    let last = defaults.double(forKey: checkedAtKey)
    guard Date().timeIntervalSince1970 - last > 24 * 60 * 60,
      let bundleID = Bundle.main.bundleIdentifier
    else { return nil }
    defaults.set(Date().timeIntervalSince1970, forKey: checkedAtKey)

    var components = URLComponents(string: "https://itunes.apple.com/lookup")!
    components.queryItems = [
      URLQueryItem(name: "bundleId", value: bundleID),
      URLQueryItem(name: "country", value: Locale.current.region?.identifier.lowercased() ?? "us"),
    ]
    guard let url = components.url,
      let (data, response) = try? await URLSession.shared.data(from: url),
      (response as? HTTPURLResponse)?.statusCode == 200,
      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let first = (json["results"] as? [[String: Any]])?.first,
      let version = first["version"] as? String,
      let store = (first["trackViewUrl"] as? String).flatMap(URL.init(string:))
    else { return nil }
    guard isNewer(version, than: currentVersion),
      defaults.string(forKey: skippedVersionKey) != version
    else { return nil }
    return Release(version: version, storeURL: store)
  }

  static func skip(_ release: Release) {
    UserDefaults.standard.set(release.version, forKey: skippedVersionKey)
  }

  /// Dotted numeric comparison: "1.10" is newer than "1.9".
  static func isNewer(_ candidate: String, than current: String) -> Bool {
    let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
    let b = current.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(a.count, b.count) {
      let x = i < a.count ? a[i] : 0
      let y = i < b.count ? b[i] : 0
      if x != y { return x > y }
    }
    return false
  }
}
