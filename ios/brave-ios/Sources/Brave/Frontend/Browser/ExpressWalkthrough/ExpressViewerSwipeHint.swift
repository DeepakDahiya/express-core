// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import Foundation
import SwiftUI
import UIKit
import os.log

/// Shows that a post's full-screen video (`ExpressPostVideoViewer`) swipes away to the post's
/// takes (Android's `ViewerSwipeHint`). A moment after the video starts, a label says so while
/// the video lifts to show what is under it and a ghost finger swipes up: step 4's nudge, played
/// `cycles` times.
///
/// It comes on the first `times` viewers a reader opens, on any install, and no more once they
/// have swiped a viewer away themselves. A touch anywhere ends it at once, so it never fights the
/// reader's own swipe. It doesn't show in landscape full screen. One per viewer.
@MainActor
final class ExpressViewerSwipeHint: ObservableObject {
  /// How many viewers get the hint.
  static let times = 3
  /// Nudges per viewer before the hint goes.
  private static let cycles = 3
  /// How long the video plays before the hint comes; a touch starts the wait over.
  private static let showDelay = 1.2
  /// How long the still hint stays with Reduce Motion.
  private static let stillHold = 4.0
  /// Where the finger's swipe starts, as a share of the viewer's height.
  static let fingerBottomFraction: CGFloat = 0.68

  /// Android's keys, so the two apps read alike.
  private static let shownKey = "browser_express_viewer_swipe_hint_shown"
  private static let learnedKey = "browser_express_viewer_swipe_hint_learned"

  private enum State {
    case armed
    case showing
    /// Shown, or cut short, in this viewer.
    case done
  }

  /// The label and finger are up (they fade on this).
  @Published private(set) var isShowing = false
  /// The lift and the ghost finger, every frame while they run.
  let nudge = ExpressWalkthroughNudge()

  private let postID: String
  private var state: State
  private var playing = false
  private var suppressed = false
  /// Bumped to drop a scheduled show or finish.
  private var generation = 0

  init(postID: String) {
    self.postID = postID
    state = Self.isDue ? .armed : .done
  }

  /// Whether the next viewer gets the hint.
  private static var isDue: Bool {
    let defaults = UserDefaults.standard
    return !defaults.bool(forKey: learnedKey) && defaults.integer(forKey: shownKey) < times
  }

  /// The reader swiped a viewer away to the takes: they know, so no more hints.
  static func onSwipedAway() {
    UserDefaults.standard.set(true, forKey: learnedKey)
  }

  /// The walkthrough's replay (`-ExpressReplayWalkthrough YES`) brings the hint back too.
  nonisolated static func resetForQa() {
    UserDefaults.standard.removeObject(forKey: shownKey)
    UserDefaults.standard.removeObject(forKey: learnedKey)
  }

  /// Whether the video is playing; the hint comes a moment after it starts.
  func setPlaying(_ playing: Bool) {
    self.playing = playing
    guard state == .armed else { return }
    if playing {
      schedule()
    } else {
      generation += 1
    }
  }

  /// Landscape full screen (true) has no hint; one showing goes at once.
  func setSuppressed(_ suppressed: Bool) {
    self.suppressed = suppressed
    if suppressed {
      if state == .showing { stop(animated: false) }
      generation += 1
    } else if state == .armed, playing {
      schedule()
    }
  }

  /// A finger came down anywhere in the viewer.
  func onReaderTouch() {
    if state == .showing {
      // Let go before the reader's drag reads the video's position.
      stop(animated: false)
    } else if state == .armed, playing {
      // Busy with the video (a tap, the timeline): the hint waits until they stop.
      schedule()
    }
  }

  /// The viewer went out of sight (the app went away). A hint showing goes for good; one still
  /// waiting comes once the video plays again.
  func pause() {
    playing = false
    stop(animated: false)
    generation += 1
  }

  /// The viewer is going: the hint goes, and this viewer doesn't get it again.
  func destroy() {
    stop(animated: false)
    state = .done
    generation += 1
  }

  private func schedule() {
    generation += 1
    guard !suppressed else { return }
    let generation = self.generation
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay) { [weak self] in
      guard let self, self.generation == generation else { return }
      self.show()
    }
  }

  private func show() {
    guard state == .armed, !suppressed, playing, Self.isDue else { return }
    guard UIApplication.shared.applicationState == .active, !Self.isCovered else {
      // Something is over the viewer (a menu, the share sheet), or the app is going away.
      schedule()
      return
    }
    state = .showing
    let shown = UserDefaults.standard.integer(forKey: Self.shownKey) + 1
    UserDefaults.standard.set(shown, forKey: Self.shownKey)
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.viewerSwipeHintShown,
      ["count": shown, "post_id": postID]
    )
    Logger.module.info("UGC walkthrough: viewer swipe hint shown (\(shown, privacy: .public) of \(Self.times, privacy: .public))")
    let reduced = ExpressWalkthroughMotion.reduced
    withAnimation(reduced ? nil : ExpressWalkthroughMotion.easeOut.animation(ExpressWalkthroughMotion.s4LabelIn)) {
      isShowing = true
    }
    UIAccessibility.post(notification: .announcement, argument: "\(Copy.title). \(Copy.line)")
    if reduced {
      // A still hint: the finger part-way up its swipe, its trail drawn below it.
      nudge.showStill()
      let generation = self.generation
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.stillHold) { [weak self] in
        guard let self, self.generation == generation else { return }
        self.stop(animated: true)
      }
      return
    }
    nudge.run(cycles: Self.cycles, delay: ExpressWalkthroughMotion.s4LabelIn) { [weak self] in
      self?.stop(animated: true)
    }
  }

  /// Ends the hint in this viewer: faded out once it has run, at once when cut short.
  private func stop(animated: Bool) {
    guard state == .showing else { return }
    state = .done
    generation += 1
    nudge.stop()
    withAnimation(
      animated && !ExpressWalkthroughMotion.reduced
        ? ExpressWalkthroughMotion.easeInOut.animation(ExpressWalkthroughMotion.s4EndFade) : nil
    ) {
      isShowing = false
    }
  }

  /// A menu, the share sheet or another screen is up over the viewer (Android checks the
  /// viewer's window focus).
  private static var isCovered: Bool {
    guard
      let window = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive })?
        .keyWindow
    else { return true }
    var top = window.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    // The viewer is the top screen, hosted in a hosting controller; anything over it (the share
    // sheet, an alert) is not.
    return top is UIActivityViewController || top is UIAlertController
      || ExpressShareSheetState.shared.isPresented
  }

  /// Android's strings, word for word.
  enum Copy {
    static let title = "Swipe Up For The Takes"
    static let line = "See what everyone is saying"
  }
}

// MARK: - The layer

/// The hint's label and ghost finger, over the viewer. It keeps no touch.
struct ExpressViewerSwipeHintLayer: View {
  @ObservedObject var hint: ExpressViewerSwipeHint

  var body: some View {
    GeometryReader { proxy in
      let size = proxy.size
      let fingerBottom = size.height * ExpressViewerSwipeHint.fingerBottomFraction
      // The label sits above where the swipe ends, centred.
      let cardBottom =
        fingerBottom - 36 - ExpressWalkthroughMotion.s4FingerTravel
        - ExpressWalkthroughMotion.s4FingerDrift - 24
      if hint.isShowing {
        ZStack(alignment: .topLeading) {
          ExpressWalkthroughSwipeFinger(nudge: hint.nudge, width: size.width, fingerBottom: fingerBottom)
          label
            .frame(width: size.width, height: max(0, cardBottom), alignment: .bottom)
            .expressWalkthroughFadeIn(delay: 0, duration: ExpressWalkthroughMotion.s4LabelIn, rise: 6)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .transition(.opacity)
      }
    }
    .allowsHitTesting(false)
  }

  private var label: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(ExpressViewerSwipeHint.Copy.title)
        .font(.system(size: 15, weight: .medium))
        .foregroundColor(ExpressWalkthroughColors.warmWhite)
        .lineLimit(1)
      Text(ExpressViewerSwipeHint.Copy.line)
        .font(.system(size: 13))
        .foregroundColor(ExpressWalkthroughColors.text70)
        .lineLimit(1)
    }
    .padding(.leading, 16)
    .padding(.vertical, 12)
    .padding(.trailing, 14)
    // Nothing above it to point at: no caret.
    .expressWalkthroughCard(shadow: .light)
    .fixedSize()
    .accessibilityElement(children: .combine)
  }
}

/// Lifts the viewer's content with the hint's nudge, over a stand-in for the takes under it.
/// On Android the viewer lies over the comments, so the lift shows them; here it is presented
/// full screen on its own, so the comments' background shows instead.
struct ExpressViewerSwipeHintLift: ViewModifier {
  @ObservedObject var nudge: ExpressWalkthroughNudge

  func body(content: Content) -> some View {
    content
      .offset(y: nudge.lift)
      .background {
        if nudge.lift != 0 {
          Color(ExpressColors.commentsBackground).ignoresSafeArea()
        }
      }
  }
}

/// Notes every finger that comes down on the viewer and lets it go by to whatever is under it
/// (Android's full-screen tap zone on a layer that keeps no touch).
struct ExpressViewerTouchNotice: UIViewRepresentable {
  var onTouch: () -> Void

  func makeUIView(context: Context) -> NoticeView {
    let view = NoticeView()
    view.backgroundColor = .clear
    view.onTouch = onTouch
    return view
  }

  func updateUIView(_ view: NoticeView, context: Context) {
    view.onTouch = onTouch
  }

  final class NoticeView: UIView {
    var onTouch: (() -> Void)?
    private var lastNoticed: TimeInterval = 0

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      // Hit testing runs more than once for one touch; the timestamp tells them apart.
      if let event, event.type == .touches, event.timestamp != lastNoticed {
        lastNoticed = event.timestamp
        onTouch?()
      }
      return nil
    }
  }
}

/// Tells the hint about the viewer's video and the app, in one modifier so the viewer's own
/// body keeps its chain short.
struct ExpressViewerSwipeHintHooks: ViewModifier {
  let hint: ExpressViewerSwipeHint
  let isPlaying: Bool
  let isFullscreen: Bool

  func body(content: Content) -> some View {
    content
      .onChange(of: isPlaying, initial: true) { (_: Bool, playing: Bool) in
        hint.setPlaying(playing)
      }
      .onChange(of: isFullscreen, initial: true) { (_: Bool, fullscreen: Bool) in
        hint.setSuppressed(fullscreen)
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) {
        (_: Notification) in
        // A hint showing goes for good; one still waiting comes once the video plays again.
        hint.pause()
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) {
        (_: Notification) in
        hint.setPlaying(isPlaying)
      }
  }
}
