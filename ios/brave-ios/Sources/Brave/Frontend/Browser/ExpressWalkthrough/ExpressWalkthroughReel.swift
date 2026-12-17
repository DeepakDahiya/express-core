// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit
import os.log

/// The walkthrough's step 4 and its bonus tip, over a post's stream (Android's `WalkthroughReel`).
///
/// Step 4 runs on the first vertical video the reader rests on while the walkthrough waits for
/// one (or is still on a Home step: the reader got here another way). A ring goes round the
/// hashtag and the stream position, held on screen, with "Every Take On #…" under it, and every
/// 2.6 s the video lifts to show the next take below while a ghost finger swipes up. The reader's
/// first swipe after it has been up half a second completes the walkthrough ("All set"). A swipe
/// sooner, or something covering the stream, puts it away until the next vertical video.
///
/// The bonus tip comes on the reader's third vertical-video take after the walkthrough, a while
/// after it finished: rings on the emoji chips and the reply button, and a card naming them. It
/// goes on "Got it", a swipe, a tap on the rail, after 7 s, or when something covers the stream.
@MainActor
final class ExpressWalkthroughReel: ObservableObject {
  enum Phase {
    case idle
    /// Started, waiting for the page's title to be laid out.
    case waiting
    case nudging
  }

  /// The pager's scroll, as the iOS 18 scroll phases tell it.
  enum ScrollPhase {
    case idle
    /// A finger is down but hasn't moved the pager yet.
    case touching
    /// The reader is dragging the pager.
    case dragging
    /// Let go: the pager is coming to rest.
    case settling
  }

  /// What the stream says about itself, as it changes.
  struct Context: Equatable {
    var slideID: String?
    /// The current page's take, when it is a video page.
    var reelAnchor: String?
    /// Something is over the takes: a sheet, a viewer, the app away.
    var isCovered = false
    /// The stream is on screen.
    var isActive = false
    /// The stream's hashtag (with its #), or a social search stream's own title.
    var hashtag: String?
  }

  /// The bonus tip's rings and where its card may reach, in global coordinates.
  struct Tip: Equatable {
    var chips: CGRect?
    var reply: CGRect?
  }

  @Published private(set) var phase: Phase = .idle
  /// The ring and label are up (they fade on this).
  @Published private(set) var showsStep = false
  @Published private(set) var labelTitle = ""
  /// The stream position stays under the hashtag while step 4 shows.
  @Published private(set) var holdsProgress = false
  /// The first moments of a step: the reel doesn't move and nothing in it answers a touch.
  @Published private(set) var touchLocked = false
  @Published private(set) var showsToast = false
  @Published private(set) var tip: Tip?
  /// The video page the pager rests on, whose anchors the layer follows.
  @Published private(set) var currentTake: String?

  /// The lift and the ghost finger, every frame while they run.
  let nudge = ExpressWalkthroughNudge()
  /// Where the current page's hashtag, stream position, chips and reply button are.
  let anchors = ExpressWalkthroughReelAnchors()

  private var context = Context()
  private var scrollPhase: ScrollPhase = .idle
  private var stepAnchor: String?
  private var shownAt = Date.distantPast
  /// Takes counted toward the bonus tip in this stream.
  private var countedTakes: Set<String> = []
  private var tipScheduled = false
  /// Bumped to drop scheduled work: step 4's (showing, restarting the nudge), the tip's, the
  /// lock's.
  private var stepGeneration = 0
  private var tipGeneration = 0
  private var lockGeneration = 0
  private var settleGeneration = 0

  /// The iOS 18 scroll phases tell a drag from a settle; earlier systems only see the page change.
  static var readsScrollPhases: Bool {
    if #available(iOS 18.0, *) { return true }
    return false
  }

  /// Whether the current page should report where its pieces are: while step 4 or the bonus tip
  /// may still come here. Decided up front, so a page reports from its first layout.
  var wantsAnchors: Bool {
    phase != .idle || tip != nil || Self.wantsStep4 || !ExpressWalkthroughState.isBonusTipShown
  }

  var isNudging: Bool { phase == .nudging }

  /// The pager is moving (a drag, or coming to rest after one).
  private var isScrolling: Bool {
    scrollPhase == .dragging || scrollPhase == .settling
  }

  /// Whether step 4 may run in a stream: the walkthrough waits for a video, or it is still on a
  /// Home step and the reader reached a stream another way.
  private static var wantsStep4: Bool {
    ExpressWalkthroughState.isWaitingForVideo || ExpressWalkthroughState.isOnHome
  }

  // MARK: The stream's events

  func update(_ new: Context) {
    let old = context
    guard new != old else { return }
    context = new
    if currentTake != new.reelAnchor {
      currentTake = new.reelAnchor
      anchors.keep(only: new.reelAnchor)
    }
    if !new.isActive {
      if old.isActive { pause() }
      return
    }
    if !old.isActive {
      // On screen again: wherever the pager rests counts as arriving there.
      settled()
      return
    }
    if Self.readsScrollPhases {
      if !isScrolling, new.slideID != old.slideID {
        // Moved without a drag (a re-pack, a jump to a send); a drag settles in
        // `scrollPhaseChanged`.
        settled()
      }
    } else if new.slideID != old.slideID {
      // Without scroll phases the page changing is all there is: the reader's swipe, then a
      // moment to come to rest.
      if old.slideID != nil { onUserDrag() }
      settleGeneration += 1
      let generation = settleGeneration
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
        guard let self, self.settleGeneration == generation else { return }
        self.settled()
      }
    }
    watch()
  }

  /// The pager's scroll phase changed (iOS 18), with the stream as it is at that moment: the
  /// pager has already moved its current page to the one it rests on.
  func scrollPhaseChanged(_ phase: ScrollPhase, context: Context) {
    update(context)
    let old = scrollPhase
    guard phase != old else { return }
    scrollPhase = phase
    switch phase {
    case .touching:
      onFingerDown()
    case .dragging:
      onFingerDown()
      onUserDrag()
    case .settling:
      break
    case .idle:
      onFingerUp()
      // A finger that only touched leaves the pager where it was.
      if old != .touching { settled() }
    }
  }

  /// The reader started dragging the pager: their swipe.
  private func onUserDrag() {
    // A tip that hadn't come up yet comes on the next new vertical video.
    if tip != nil { dismissTip("swipe") }
    tipGeneration += 1
    tipScheduled = false
    if phase == .nudging, Date().timeIntervalSince(shownAt) >= ExpressWalkthroughMotion.s4MinSeen {
      finish()
    } else if phase != .idle {
      // The swipe beat the step, or came while it was still fading in, so the reader never
      // really saw it: it waits for the next vertical video rather than counting as done.
      stopStep4(animated: false)
    }
  }

  /// A finger on the reel: the lift lets go at once so it can't fight it.
  private func onFingerDown() {
    guard phase == .nudging, nudge.isRunning else { return }
    stepGeneration += 1
    nudge.stop()
  }

  /// The finger lifted: the nudge comes back after a cycle's pause, if the step is still up.
  private func onFingerUp() {
    guard phase == .nudging, !nudge.isRunning, !ExpressWalkthroughMotion.reduced else { return }
    stepGeneration += 1
    let generation = stepGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + ExpressWalkthroughMotion.s4Nudge) {
      [weak self] in
      guard let self, self.stepGeneration == generation, self.phase == .nudging,
        !self.nudge.isRunning, !self.context.isCovered
      else { return }
      self.nudge.run()
    }
  }

  /// An emoji chip or the reply button was tapped: it works as usual, and puts the tip away.
  func railTapped() {
    if tip != nil { dismissTip("rail") }
  }

  func dismissTipByButton() {
    dismissTip("got_it")
  }

  // MARK: Settling and watching

  /// The pager came to rest on a page. A vertical video counts toward the bonus tip, and may
  /// start step 4.
  private func settled() {
    guard context.isActive else { return }
    let anchor = isScrolling ? nil : context.reelAnchor
    if let anchor, countedTakes.insert(anchor).inserted {
      let seen = ExpressWalkthroughState.countVideoTake()
      if seen >= ExpressWalkthroughState.bonusTipTake { scheduleBonusTip() }
    }
    if let anchor, phase != .idle, anchor != stepAnchor {
      // Moved without a swipe (a re-pack): start over on the page now showing.
      stopStep4(animated: false)
    }
    maybeStartStep4()
  }

  /// Takes step 4 and the tip away while something covers the reel, so step 4 starts again once
  /// the reel is back.
  private func watch() {
    guard context.isActive else { return }
    if context.isCovered {
      if phase != .idle { stopStep4(animated: false) }
      if tip != nil { dismissTip("covered") }
    } else {
      maybeStartStep4()
    }
  }

  /// The stream left the screen (back to Home, the app went away): everything stops.
  private func pause() {
    scrollPhase = .idle
    stopStep4(animated: false)
    dismissTip("covered")
    tipGeneration += 1
    tipScheduled = false
    settleGeneration += 1
  }

  // MARK: Step 4

  private func maybeStartStep4() {
    guard phase == .idle, Self.wantsStep4, !isScrolling, !context.isCovered,
      let anchor = context.reelAnchor
    else { return }
    // The Home steps were still pending, but the reader has reached a stream anyway (e.g. a
    // video post's video opened full screen over its comments, and this runs once it closes).
    // The walkthrough carries on here rather than waiting for them back on the Home.
    ExpressWalkthroughState.onStreamReachedFromHome()
    phase = .waiting
    stepAnchor = anchor
    // The reel holds still from here, so no swipe beats the step; `showNudge` renews the hold
    // from the moment the label is up. The stream position comes up under the hashtag and stays.
    holdTouches()
    holdsProgress = true
    stepGeneration += 1
    showNudge(generation: stepGeneration)
  }

  /// The ring and label, and the nudge every 2.6 s.
  private func showNudge(generation: Int) {
    guard phase == .waiting, stepGeneration == generation, !context.isCovered else { return }
    guard let take = context.reelAnchor, anchors.byTake[take]?.title != nil else {
      // A stream just opened may not have laid its first page out yet.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
        self?.showNudge(generation: generation)
      }
      return
    }
    phase = .nudging
    shownAt = Date()
    holdTouches()
    ExpressAnalytics.shared.capture(
      ExpressWalkthroughEvents.stepShown,
      ["step": ExpressWalkthroughState.Step.video.rawValue]
    )
    Logger.module.info(
      "UGC walkthrough: video step shown on take \(self.stepAnchor ?? "", privacy: .public)"
    )
    labelTitle = context.hashtag.map { Copy.title($0) } ?? Copy.titleFallback
    withAnimation(
      ExpressWalkthroughMotion.reduced
        ? nil : ExpressWalkthroughMotion.easeOut.animation(ExpressWalkthroughMotion.s4LabelIn)
    ) {
      showsStep = true
    }
    UIAccessibility.post(notification: .announcement, argument: "\(labelTitle). \(Copy.line)")
    if ExpressWalkthroughMotion.reduced {
      nudge.showStill()
    } else {
      nudge.run()
    }
  }

  /// Ends step 4 here. `animated` fades its pieces (the reader swiped) rather than taking them
  /// away at once (the stream went or something covered it).
  private func stopStep4(animated: Bool) {
    guard phase != .idle else { return }
    phase = .idle
    stepAnchor = nil
    stepGeneration += 1
    releaseTouches()
    nudge.stop()
    holdsProgress = false
    withAnimation(
      animated && !ExpressWalkthroughMotion.reduced
        ? ExpressWalkthroughMotion.easeInOut.animation(ExpressWalkthroughMotion.s4EndFade) : nil
    ) {
      showsStep = false
    }
  }

  /// The reader's first swipe once step 4 showed: the walkthrough is complete.
  private func finish() {
    stopStep4(animated: true)
    ExpressWalkthroughState.finish()
    // Always true now that a swipe before the nudge no longer finishes; kept for the dashboards.
    ExpressAnalytics.shared.capture(ExpressWalkthroughEvents.completed, ["nudged": true])
    Logger.module.info("UGC walkthrough: completed")
    DispatchQueue.main.asyncAfter(deadline: .now() + ExpressWalkthroughMotion.s4ToastDelay) {
      [weak self] in
      self?.showToast()
    }
  }

  /// "All set", top centre: in over 300 ms from 6 pt up, 2 s, out over 400 ms.
  private func showToast() {
    UIAccessibility.post(notification: .announcement, argument: Copy.allSet)
    let reduced = ExpressWalkthroughMotion.reduced
    withAnimation(reduced ? nil : ExpressWalkthroughMotion.easeOut.animation(ExpressWalkthroughMotion.s4ToastIn)) {
      showsToast = true
    }
    let hold = ExpressWalkthroughMotion.s4ToastIn + ExpressWalkthroughMotion.s4ToastHold
    DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
      withAnimation(
        reduced ? nil : ExpressWalkthroughMotion.easeInOut.animation(ExpressWalkthroughMotion.s4ToastOut)
      ) {
        self?.showsToast = false
      }
    }
  }

  // MARK: The bonus tip

  private func scheduleBonusTip() {
    guard !ExpressWalkthroughState.isBonusTipShown, ExpressWalkthroughState.step == .done,
      tip == nil
    else { return }
    var delay = ExpressWalkthroughMotion.tipDelayAfterTake
    if let finishedAt = ExpressWalkthroughState.finishedAt {
      let sinceFinish = Date().timeIntervalSince(finishedAt)
      delay = max(delay, ExpressWalkthroughMotion.tipMinAfterFinish - sinceFinish)
    }
    tipGeneration += 1
    let generation = tipGeneration
    tipScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self, self.tipGeneration == generation else { return }
      self.tipScheduled = false
      self.showBonusTip()
    }
  }

  private func showBonusTip() {
    guard context.isActive, tip == nil, !ExpressWalkthroughState.isBonusTipShown,
      !context.isCovered, !isScrolling, context.reelAnchor != nil
    else { return }
    tipGeneration += 1
    let generation = tipGeneration
    holdTouches()
    ExpressWalkthroughState.setBonusTipShown()
    ExpressAnalytics.shared.capture(ExpressWalkthroughEvents.bonusTipShown)
    Logger.module.info("UGC walkthrough: bonus tip shown")
    let reduced = ExpressWalkthroughMotion.reduced
    let frames = context.reelAnchor.flatMap { anchors.byTake[$0] }
    withAnimation(reduced ? nil : ExpressWalkthroughMotion.easeOut.animation(ExpressWalkthroughMotion.tipIn)) {
      tip = Tip(
        chips: frames?.chips?.insetBy(dx: -6, dy: -6),
        reply: frames?.reply?.insetBy(dx: -6, dy: -6)
      )
    }
    UIAccessibility.post(
      notification: .announcement,
      argument: [Copy.tipEmojiTitle, Copy.tipEmojiLine, Copy.tipReplyTitle, Copy.tipReplyLine]
        .joined(separator: ". ")
    )
    DispatchQueue.main.asyncAfter(deadline: .now() + ExpressWalkthroughMotion.tipAutoDismiss) {
      [weak self] in
      guard let self, self.tipGeneration == generation else { return }
      self.dismissTip("timeout")
    }
  }

  private func dismissTip(_ how: String) {
    guard tip != nil else { return }
    tipGeneration += 1
    releaseTouches()
    ExpressAnalytics.shared.capture(ExpressWalkthroughEvents.bonusTipDismissed, ["dismissed_by": how])
    Logger.module.info("UGC walkthrough: bonus tip dismissed (\(how, privacy: .public))")
    let animated = how != "covered" && !ExpressWalkthroughMotion.reduced
    withAnimation(animated ? ExpressWalkthroughMotion.easeInOut.animation(ExpressWalkthroughMotion.tipOut) : nil) {
      tip = nil
    }
  }

  // MARK: Touches

  /// Holds every touch in the stream for the step's first moments (Android's
  /// `WalkthroughTouchLock`); a hold already on ends at whichever time is later.
  private func holdTouches() {
    lockGeneration += 1
    let lock = lockGeneration
    touchLocked = true
    DispatchQueue.main.asyncAfter(deadline: .now() + ExpressWalkthroughMotion.stepTouchLock) {
      [weak self] in
      guard let self, self.lockGeneration == lock else { return }
      self.touchLocked = false
    }
  }

  private func releaseTouches() {
    lockGeneration += 1
    if touchLocked { touchLocked = false }
  }

  /// Android's strings, word for word.
  enum Copy {
    static func title(_ hashtag: String) -> String { "Every Take On \(hashtag)" }
    static let titleFallback = "Every Take On This Topic"
    static let line = "Swipe as long as you like"
    static let allSet = "All set"
    static let tipEyebrow = "YOU'RE ON A ROLL"
    static let tipEmoji = "🔥"
    static let tipEmojiTitle = "Drop An Emoji"
    static let tipEmojiLine = "Tap one on the right, any time"
    static let tipReplyTitle = "Join The Conversation"
    static let tipReplyLine = "See replies to this take"
    static let tipDismiss = "Got it"
  }
}

// MARK: - Anchors

/// Where a video page's pieces are, in global coordinates, reported by the current page while
/// the walkthrough may need them. Kept by take, so the page swiped away reporting once more
/// can't overwrite the new one's. Only the walkthrough's layer watches these, so a page moving
/// under a finger redraws nothing else.
@MainActor
final class ExpressWalkthroughReelAnchors: ObservableObject {
  enum Kind {
    case title
    case progress
    case chips
    case reply
  }

  struct Frames: Equatable {
    var title: CGRect?
    var progress: CGRect?
    /// The visible emoji chips together (up to three).
    var chips: CGRect?
    var reply: CGRect?
  }

  @Published private(set) var byTake: [String: Frames] = [:]

  func set(_ frame: CGRect, kind: Kind, take: String) {
    let frame: CGRect? = frame.width > 0 && frame.height > 0 ? frame : nil
    var frames = byTake[take] ?? Frames()
    switch kind {
    case .title: frames.title = frame
    case .progress: frames.progress = frame
    case .chips: frames.chips = frame
    case .reply: frames.reply = frame
    }
    if byTake[take] != frames { byTake[take] = frames }
  }

  /// Forgets every page but `take`'s.
  func keep(only take: String?) {
    let kept = take.flatMap { id in byTake[id].map { [id: $0] } } ?? [:]
    if kept.count != byTake.count { byTake = kept }
  }
}

extension View {
  /// Reports this piece of a video page to the walkthrough while `reporting` (the current page,
  /// while the walkthrough may need it). The modifier stays on either way, so turning it on
  /// doesn't rebuild the piece (the stream position would start its showing over).
  func expressWalkthroughReelAnchor(
    _ kind: ExpressWalkthroughReelAnchors.Kind,
    take: String,
    to anchors: ExpressWalkthroughReelAnchors,
    reporting: Bool
  ) -> some View {
    modifier(
      ExpressWalkthroughReelAnchorMarker(kind: kind, take: take, anchors: anchors, reporting: reporting)
    )
  }
}

private struct ExpressWalkthroughReelAnchorMarker: ViewModifier {
  let kind: ExpressWalkthroughReelAnchors.Kind
  let take: String
  let anchors: ExpressWalkthroughReelAnchors
  let reporting: Bool

  func body(content: Content) -> some View {
    let reporting = self.reporting
    return content.onGeometryChange(for: CGRect?.self) { proxy -> CGRect? in
      reporting ? proxy.frame(in: .global) : nil
    } action: { (frame: CGRect?) in
      if let frame { anchors.set(frame, kind: kind, take: take) }
    }
  }
}

// MARK: - Hooking into the stream

/// Feeds the stream's state to the walkthrough and draws its layer over the stream, in one
/// modifier so the stream's own body keeps its modifier chain short (the type checker).
struct ExpressWalkthroughReelHooks: ViewModifier {
  let walkthrough: ExpressWalkthroughReel
  let context: ExpressWalkthroughReel.Context

  func body(content: Content) -> some View {
    content
      .overlay {
        ExpressWalkthroughReelOverlay(walkthrough: walkthrough, anchors: walkthrough.anchors)
          .ignoresSafeArea()
      }
      .onChange(of: context, initial: true) {
        (_: ExpressWalkthroughReel.Context, new: ExpressWalkthroughReel.Context) in
        walkthrough.update(new)
      }
  }
}

/// Holds the pager still while a step's touch lock is on.
struct ExpressWalkthroughReelScrollLock: ViewModifier {
  @ObservedObject var walkthrough: ExpressWalkthroughReel

  func body(content: Content) -> some View {
    content.scrollDisabled(walkthrough.touchLocked)
  }
}

// MARK: - The layer

/// Step 4's ring, label and ghost finger, the "All set" toast and the bonus tip, over the
/// stream. It takes no touch except on the tip's "Got it", and the whole stream's while a touch
/// lock is on.
private struct ExpressWalkthroughReelOverlay: View {
  @ObservedObject var walkthrough: ExpressWalkthroughReel
  @ObservedObject var anchors: ExpressWalkthroughReelAnchors

  var body: some View {
    GeometryReader { proxy in
      let origin = proxy.frame(in: .global).origin
      let size = proxy.size
      ZStack(alignment: .topLeading) {
        if walkthrough.showsStep, let target = stepTarget(origin: origin) {
          stepPieces(target: target, size: size)
            .transition(.opacity)
        }
        if walkthrough.isNudging {
          ExpressWalkthroughSwipeFinger(
            nudge: walkthrough.nudge,
            width: size.width,
            fingerBottom: size.height - 150
          )
        }
        if let tip = walkthrough.tip {
          tipLayer(tip, origin: origin, size: size)
            .transition(.opacity)
        }
        if walkthrough.showsToast {
          toast
            .frame(maxWidth: .infinity)
            .padding(.top, 92)
            .transition(
              .asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity)
            )
        }
        if walkthrough.touchLocked {
          Color.clear
            .contentShape(Rectangle())
            .onTapGesture {}
            .gesture(DragGesture(minimumDistance: 0))
            .accessibilityHidden(true)
        }
      }
      .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
  }

  /// The hashtag and its stream position, which stay put while the nudge lifts the video.
  private func stepTarget(origin: CGPoint) -> CGRect? {
    guard let take = walkthrough.currentTake, let frames = anchors.byTake[take],
      var target = frames.title
    else { return nil }
    if let progress = frames.progress { target = target.union(progress) }
    return target.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -10, dy: -8)
  }

  private func stepPieces(target: CGRect, size: CGSize) -> some View {
    ZStack(alignment: .topLeading) {
      ExpressWalkthroughPulseRing(target: target, radius: 12)
      // The label may grow to 12 pt short of the right edge, where a long hashtag ellipsizes.
      label
        .frame(maxWidth: max(120, size.width - 12 - target.minX), alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .offset(x: target.minX, y: target.maxY + 11)
        .allowsHitTesting(false)
    }
  }

  private var label: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(walkthrough.labelTitle)
        .font(.system(size: 15, weight: .medium))
        .foregroundColor(ExpressWalkthroughColors.warmWhite)
        .lineLimit(1)
        .truncationMode(.tail)
      Text(ExpressWalkthroughReel.Copy.line)
        .font(.system(size: 13))
        .foregroundColor(ExpressWalkthroughColors.text70)
        .lineLimit(1)
    }
    .padding(.leading, 16)
    .padding(.vertical, 12)
    .padding(.trailing, 14)
    .expressWalkthroughCard(shadow: .light, caretX: 27)
    .accessibilityElement(children: .combine)
  }

  private var toast: some View {
    HStack(spacing: 8) {
      Text(ExpressWalkthroughReel.Copy.allSet)
        .font(.system(size: 14, weight: .medium))
        .foregroundColor(ExpressWalkthroughColors.warmWhite)
      ExpressWalkthroughIcon.Tick()
        .stroke(
          ExpressWalkthroughColors.wasabi,
          style: StrokeStyle(lineWidth: 3 * 16 / 24, lineCap: .round, lineJoin: .round)
        )
        .frame(width: 16, height: 16)
    }
    .padding(.horizontal, 16)
    .frame(height: 36)
    .background(
      Capsule()
        .fill(ExpressWalkthroughColors.toastBackground)
        .overlay(Capsule().strokeBorder(ExpressWalkthroughColors.toastEdge, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 12, x: 0, y: 8)
    )
    .allowsHitTesting(false)
    .accessibilityElement(children: .combine)
  }

  private func tipLayer(
    _ tip: ExpressWalkthroughReel.Tip,
    origin: CGPoint,
    size: CGSize
  ) -> some View {
    let chips = tip.chips?.offsetBy(dx: -origin.x, dy: -origin.y)
    let reply = tip.reply?.offsetBy(dx: -origin.x, dy: -origin.y)
    let railLeft = min(chips?.minX ?? size.width, reply?.minX ?? size.width)
    let width = max(220, min(316, railLeft - 12 - 12))
    return ZStack(alignment: .topLeading) {
      tipRings(chips: chips, reply: reply)
      ExpressWalkthroughBonusTipCard(onDismiss: walkthrough.dismissTipByButton)
        .frame(width: width)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, 12)
        .padding(.bottom, 150)
    }
  }

  @ViewBuilder private func tipRings(chips: CGRect?, reply: CGRect?) -> some View {
    if let chips {
      ExpressWalkthroughPulseRing(target: chips, radius: 12)
        .expressWalkthroughFadeIn(delay: 0, duration: ExpressWalkthroughMotion.tipIn)
    }
    if let reply {
      // The second ring pulses .4 s behind the first, as in the reference.
      ExpressWalkthroughPulseRing(target: reply, radius: 12, startDelay: 0.4)
        .expressWalkthroughFadeIn(delay: 0, duration: ExpressWalkthroughMotion.tipIn)
    }
  }
}

/// "You're on a roll": the emoji chips and the replies, named. It slides in 10 pt from the left
/// as it fades in; its two rows follow 150 ms apart.
private struct ExpressWalkthroughBonusTipCard: View {
  let onDismiss: () -> Void

  @State private var shown = ExpressWalkthroughMotion.reduced

  private typealias Copy = ExpressWalkthroughReel.Copy

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ExpressWalkthroughEyebrow(text: Copy.tipEyebrow)
      row(
        icon: AnyView(Text(Copy.tipEmoji).font(.system(size: 17))),
        title: Copy.tipEmojiTitle,
        line: Copy.tipEmojiLine
      )
      .padding(.top, 10)
      .expressWalkthroughFadeIn(delay: 0.2, duration: 0.3)
      row(
        icon: AnyView(
          ExpressWalkthroughIcon.Comment()
            .stroke(
              ExpressWalkthroughColors.wasabi,
              style: StrokeStyle(lineWidth: 2 * 18 / 24, lineJoin: .round)
            )
            .frame(width: 18, height: 18)
        ),
        title: Copy.tipReplyTitle,
        line: Copy.tipReplyLine
      )
      .padding(.top, 10)
      .expressWalkthroughFadeIn(delay: 0.2 + ExpressWalkthroughMotion.tipRowStagger, duration: 0.3)
      HStack {
        Spacer(minLength: 0)
        ExpressWalkthroughTextButton(
          title: Copy.tipDismiss,
          color: ExpressWalkthroughColors.wasabi,
          action: onDismiss
        )
      }
      .padding(.top, 4)
    }
    .padding(.leading, 14)
    .padding(.top, 14)
    .padding(.trailing, 12)
    .padding(.bottom, 2)
    .frame(maxWidth: .infinity, alignment: .leading)
    .expressWalkthroughCard()
    .opacity(shown ? 1 : 0)
    .offset(x: shown ? 0 : -ExpressWalkthroughMotion.tipSlide)
    .onAppear {
      withAnimation(ExpressWalkthroughMotion.easeOut.animation(ExpressWalkthroughMotion.tipIn)) {
        shown = true
      }
    }
    .accessibilityElement(children: .contain)
  }

  private func row(icon: AnyView, title: String, line: String) -> some View {
    HStack(spacing: 12) {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(ExpressWalkthroughColors.tile)
        .frame(width: 34, height: 34)
        .overlay(icon)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
          .font(.system(size: 14, weight: .medium))
          .foregroundColor(ExpressWalkthroughColors.warmWhite)
        Text(line)
          .font(.system(size: 12.5))
          .foregroundColor(ExpressWalkthroughColors.text66)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }
}
