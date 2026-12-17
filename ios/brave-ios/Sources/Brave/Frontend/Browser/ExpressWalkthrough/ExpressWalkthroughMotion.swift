// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Combine
import QuartzCore
import SwiftUI
import UIKit

/// The walkthrough's timings and curves (Android's `WalkthroughMotion`, from the design
/// reference). Times are seconds here, Android's milliseconds / 1000.
enum ExpressWalkthroughMotion {
  // MARK: Curves

  /// A cubic Bézier timing curve, evaluated directly for values driven frame by frame (the
  /// nudge, the feed's scroll); the same curves go to SwiftUI as `timingCurve` animations.
  struct Curve {
    let x1: Double
    let y1: Double
    let x2: Double
    let y2: Double

    func callAsFunction(_ t: Double) -> Double {
      let t = min(max(t, 0), 1)
      if t == 0 || t == 1 { return t }
      // Solve x(u) = t for u (Newton, then bisection when the slope is flat), then y(u).
      var u = t
      for _ in 0..<8 {
        let x = sample(u, x1, x2) - t
        let slope = derivative(u, x1, x2)
        if abs(x) < 1e-5 { return sample(u, y1, y2) }
        if abs(slope) < 1e-6 { break }
        u -= x / slope
      }
      var low = 0.0
      var high = 1.0
      u = t
      while high - low > 1e-5 {
        let x = sample(u, x1, x2)
        if x < t { low = u } else { high = u }
        u = (low + high) / 2
      }
      return sample(u, y1, y2)
    }

    func animation(_ duration: Double) -> Animation {
      .timingCurve(x1, y1, x2, y2, duration: duration)
    }

    private func sample(_ u: Double, _ p1: Double, _ p2: Double) -> Double {
      let v = 1 - u
      return 3 * v * v * u * p1 + 3 * v * u * u * p2 + u * u * u
    }

    private func derivative(_ u: Double, _ p1: Double, _ p2: Double) -> Double {
      let v = 1 - u
      return 3 * v * v * p1 + 6 * v * u * (p2 - p1) + 3 * u * u * (1 - p2)
    }
  }

  /// The reference's ease-out, for things arriving.
  static let easeOut = Curve(x1: 0.33, y1: 1, x2: 0.68, y2: 1)
  /// The reference's ease-in-out, for moves and leaving.
  static let easeInOut = Curve(x1: 0.65, y1: 0, x2: 0.35, y2: 1)
  /// CSS `ease-out` and `ease-in-out`, which some keyframes use.
  static let cssEaseOut = Curve(x1: 0, y1: 0, x2: 0.58, y2: 1)
  static let cssEaseInOut = Curve(x1: 0.42, y1: 0, x2: 0.58, y2: 1)

  // MARK: Step 1, the search bar

  static let s1SweepStart = 0.1
  static let s1SweepEnd = 1.0
  static let s1CardInStart = 0.0
  static let s1CardIn = 0.35
  static let s1TitleStart = 0.3
  static let s1SubStart = 0.65
  static let s1HeroStart = 0.9
  static let s1ButtonsStart = 1.2
  /// The ring's one wider pulse before step 2.
  static let s1AckPulse = 0.45
  static let s1DimOut = 0.25

  // MARK: Step 2, the feed scrolls

  static let s2ScrollStart = 0.25
  static let s2Scroll = 1.5
  static let s2Total = 1.75
  static let s2DotFade = 0.25
  static let s2DotOut = 0.3

  // MARK: Step 3, the featured post

  static let s3SweepStart = 0.1
  static let s3SweepEnd = 1.0
  static let s3CardInStart = 0.0
  static let s3TitleStart = 0.3
  static let s3SubStart = 0.8
  static let s3ButtonsStart = 1.0
  static let s3DotInStart = 0.0
  /// One dim-and-shrink of the tap dot and back.
  static let s3TapDot = 1.3
  static let s3RingIn = 0.35

  // MARK: Step 4, the stream

  static let s4LabelIn = 0.35
  /// A swipe before the label has been up this long doesn't count as seeing it.
  static let s4MinSeen = 0.5
  static let s4Nudge = 2.6
  static let s4Lift: CGFloat = 90
  static let s4Overshoot: CGFloat = 7
  static let s4FingerTravel: CGFloat = 110
  static let s4FingerDrift: CGFloat = 10
  static let s4EndFade = 0.3
  static let s4ToastDelay = 0.55
  static let s4ToastIn = 0.3
  static let s4ToastHold = 2.0
  static let s4ToastOut = 0.4

  // MARK: The bonus tip

  static let tipDelayAfterTake = 0.3
  static let tipMinAfterFinish = 3.3
  static let tipIn = 0.35
  static let tipSlide: CGFloat = 10
  static let tipRowStagger = 0.15
  static let tipAutoDismiss = 7.0
  static let tipOut = 0.3

  // MARK: Shared

  /// Every step holds touches this long, so the reader reads it before tapping it away.
  static let stepTouchLock = 2.0
  static let fade = 0.35
  static let wordStagger = 0.09
  static let word = 0.35
  static let rise: CGFloat = 8
  static let cardStartScale: CGFloat = 0.96

  /// Android plays the reduced path when animations are off; here, with Reduce Motion: fades are
  /// immediate and repeating effects stand still.
  static var reduced: Bool { UIAccessibility.isReduceMotionEnabled }

  // MARK: The swipe nudge

  /// CSS ease-in-out across one keyframe segment of a 0–1 timeline.
  static func segment(_ t: Double, _ from: Double, _ to: Double) -> Double {
    cssEaseInOut(min(1, max(0, (t - from) / (to - from))))
  }

  /// The swipe nudge's lift `t` of the way through one cycle: up `lift` by 22%, `overshoot` past
  /// rest by 34%, settled by 42%. Negative is up.
  static func nudgeLift(_ t: Double, lift: CGFloat, overshoot: CGFloat) -> CGFloat {
    if t < 0.22 { return -lift * segment(t, 0, 0.22) }
    if t < 0.34 { return -lift + (lift + overshoot) * segment(t, 0.22, 0.34) }
    if t < 0.42 { return overshoot * (1 - segment(t, 0.34, 0.42)) }
    return 0
  }

  /// The ghost finger and its trail at one moment of the nudge.
  struct Finger: Equatable {
    var alpha: Double
    var dy: CGFloat
    var scale: CGFloat
    var trailScale: CGFloat
    var trailAlpha: Double

    static let hidden = Finger(alpha: 0, dy: 0, scale: 0.9, trailScale: 0, trailAlpha: 0)

    /// Reduce Motion's still hint: the finger part-way up its swipe, its trail drawn below it.
    static func still(travel: CGFloat) -> Finger {
      Finger(alpha: 0.95, dy: -travel / 2, scale: 1, trailScale: 0.5, trailAlpha: 1)
    }
  }

  /// The finger `t` of the way through one cycle: it swipes `travel` up with the lift, then
  /// drifts `drift` further as it fades; the trail grows up behind it.
  static func nudgeFinger(_ t: Double, travel: CGFloat, drift: CGFloat) -> Finger {
    var finger = Finger.hidden
    if t < 0.05 {
      let k = segment(t, 0, 0.05)
      finger.alpha = 0.95 * k
      finger.dy = 0
      finger.scale = 0.9 + 0.1 * k
    } else if t < 0.22 {
      finger.alpha = 0.95
      finger.dy = -travel * segment(t, 0.05, 0.22)
      finger.scale = 1
    } else if t < 0.32 {
      let k = segment(t, 0.22, 0.32)
      finger.alpha = 0.95 * (1 - k)
      finger.dy = -travel - drift * k
      finger.scale = 1 - 0.1 * k
    } else {
      finger.alpha = 0
      finger.dy = -travel - drift
      finger.scale = 0.9
    }
    finger.trailScale = t <= 0.05 ? 0 : (t < 0.22 ? segment(t, 0.05, 0.22) : 1)
    finger.trailAlpha = t < 0.22 ? 1 : (t < 0.34 ? 1 - segment(t, 0.22, 0.34) : 0)
    return finger
  }
}

/// Calls back every screen frame while running, with the seconds since `start`. Drives what
/// Android runs on `ValueAnimator`s: the nudge and the feed's scroll.
@MainActor
final class ExpressWalkthroughTicker {
  private var link: CADisplayLink?
  private var startedAt: CFTimeInterval = 0
  private var onFrame: ((Double) -> Void)?

  var isRunning: Bool { link != nil }

  func start(_ onFrame: @escaping (Double) -> Void) {
    stop()
    self.onFrame = onFrame
    startedAt = CACurrentMediaTime()
    let link = CADisplayLink(target: Proxy(self), selector: #selector(Proxy.tick))
    link.add(to: .main, forMode: .common)
    self.link = link
    onFrame(0)
  }

  func stop() {
    link?.invalidate()
    link = nil
    onFrame = nil
  }

  fileprivate func tick() {
    onFrame?(CACurrentMediaTime() - startedAt)
  }

  /// A display link keeps its target; this keeps the ticker from being kept.
  private final class Proxy: NSObject {
    weak var owner: ExpressWalkthroughTicker?

    init(_ owner: ExpressWalkthroughTicker) {
      self.owner = owner
    }

    @objc func tick() {
      MainActor.assumeIsolated { owner?.tick() }
    }
  }
}

/// The swipe nudge's state for whatever draws it, published every frame while it runs. Kept
/// apart from the screens' models so only the few views that move redraw.
@MainActor
final class ExpressWalkthroughNudge: ObservableObject {
  /// How far the lifted content is moved; negative is up.
  @Published private(set) var lift: CGFloat = 0
  @Published private(set) var finger: ExpressWalkthroughMotion.Finger = .hidden

  private let ticker = ExpressWalkthroughTicker()

  var isRunning: Bool { ticker.isRunning }

  /// Plays the nudge every `s4Nudge`, `cycles` times (nil repeats until stopped), after `delay`.
  func run(cycles: Int? = nil, delay: Double = 0, onEnd: (() -> Void)? = nil) {
    let cycle = ExpressWalkthroughMotion.s4Nudge
    ticker.start { [weak self] elapsed in
      guard let self else { return }
      let time = elapsed - delay
      guard time >= 0 else { return }
      if let cycles, time >= cycle * Double(cycles) {
        self.ticker.stop()
        self.set(lift: 0, finger: .hidden)
        onEnd?()
        return
      }
      let t = time.truncatingRemainder(dividingBy: cycle) / cycle
      self.set(
        lift: ExpressWalkthroughMotion.nudgeLift(
          t,
          lift: ExpressWalkthroughMotion.s4Lift,
          overshoot: ExpressWalkthroughMotion.s4Overshoot
        ),
        finger: ExpressWalkthroughMotion.nudgeFinger(
          t,
          travel: ExpressWalkthroughMotion.s4FingerTravel,
          drift: ExpressWalkthroughMotion.s4FingerDrift
        )
      )
    }
  }

  /// Reduce Motion: a still finger, nothing lifted.
  func showStill() {
    ticker.stop()
    set(lift: 0, finger: .still(travel: ExpressWalkthroughMotion.s4FingerTravel))
  }

  /// Lets go at once: nothing lifted, no finger.
  func stop() {
    ticker.stop()
    set(lift: 0, finger: .hidden)
  }

  private func set(lift: CGFloat, finger: ExpressWalkthroughMotion.Finger) {
    if self.lift != lift { self.lift = lift }
    if self.finger != finger { self.finger = finger }
  }
}

/// Moves content by the nudge's lift. Only this modifier observes the nudge, so the page it sits
/// in doesn't redraw every frame.
struct ExpressWalkthroughLift: ViewModifier {
  @ObservedObject var nudge: ExpressWalkthroughNudge
  /// Whether this content moves (the current page); others stay where they are.
  var isActive = true
  /// -1 moves it the other way, to keep it still on screen inside lifted content.
  var direction: CGFloat = 1

  func body(content: Content) -> some View {
    content.offset(y: isActive ? nudge.lift * direction : 0)
  }
}
