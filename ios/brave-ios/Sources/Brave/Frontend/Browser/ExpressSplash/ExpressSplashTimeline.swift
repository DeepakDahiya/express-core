// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation
import UIKit

/// A CSS `cubic-bezier` over the whole segment (Android's `PathInterpolator` with two control
/// points). The y control points may leave 0...1, for the overshooting curves.
struct ExpressSplashEasing {
  let x1: Double
  let y1: Double
  let x2: Double
  let y2: Double

  init(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) {
    self.x1 = x1
    self.y1 = y1
    self.x2 = x2
    self.y2 = y2
  }

  func callAsFunction(_ x: Double) -> Double {
    if x <= 0 { return 0 }
    if x >= 1 { return 1 }
    return Self.bezier(solve(x), y1, y2)
  }

  /// The curve's parameter where its x is `x` (Newton's method, then bisection).
  private func solve(_ x: Double) -> Double {
    var s = x
    for _ in 0..<8 {
      let error = Self.bezier(s, x1, x2) - x
      if abs(error) < 1e-7 { return s }
      let slope = Self.derivative(s, x1, x2)
      if abs(slope) < 1e-6 { break }
      s = min(1, max(0, s - error / slope))
    }
    var low = 0.0
    var high = 1.0
    s = x
    for _ in 0..<40 {
      let value = Self.bezier(s, x1, x2)
      if abs(value - x) < 1e-7 { break }
      if value < x { low = s } else { high = s }
      s = (low + high) / 2
    }
    return s
  }

  private static func bezier(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
    let u = 1 - s
    return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s
  }

  private static func derivative(_ s: Double, _ p1: Double, _ p2: Double) -> Double {
    let u = 1 - s
    return 3 * u * u * p1 + 6 * u * s * (p2 - p1) + 3 * s * s * (1 - p2)
  }
}

/// One frame of the UGC splash at a time on its timeline (Android's `UgcSplashRenderer`, from
/// ugc-splash-handoff): "UGC." comes in, the letters split into a stack, each grows into its word
/// (User / Generated / Content), the pink full stop rides to "Content." and bursts once, and the
/// phrase holds.
///
/// Every number is Android's (the handoff's spec/splash-spec.json), in design units of a
/// 390 x 844 frame and milliseconds. As on Android, the README's letter rise and dot drop are off
/// to match the reference video: the letters and the dot only fade in where they stand.
enum ExpressSplashTimeline {
  // MARK: Timeline, ms from the start (spec "timelineMs")

  static let tIn = 40.0
  static let tInStagger = 60.0
  static let tInDuration = 480.0
  static let tDotIn = 300.0
  static let tDotInDuration = 420.0
  static let tSplit = 780.0
  static let tSplitStagger = 40.0
  static let tSplitDuration = 520.0
  static let tWords = 1260.0
  static let tWordStagger = 55.0
  static let tWordDuration = 480.0
  static let tDim = 1650.0
  static let tDimDuration = 500.0
  static let tTravel = 1260.0
  static let tTravelDuration = 620.0
  static let tBurst = 1880.0
  /// The hold ends and the fade starts; the splash waits here until the app is ready.
  static let tOut = 2700.0
  static let tOutDuration = 300.0

  /// The last burst pixel is gone (it keeps going under the hold and the fade on Android too).
  static var tEnd: Double {
    max(tOut, tBurst + (particles.map(\.durationMs).max() ?? 0))
  }

  // MARK: Layout, design units of a 390 x 844 frame (spec "design")

  static let frameWidth: CGFloat = 390
  static let frameHeight: CGFloat = 844
  static let frameCenterY: CGFloat = 422
  /// Not in the handoff (Android's `FIT_H`): the height that must fit, so a landscape screen
  /// scales by height instead of width.
  static let fitHeight: CGFloat = 600

  static let rowSize: CGFloat = 60
  static let rowCenterY: CGFloat = 438
  static let rowX: [CGFloat] = [87.6, 156.0, 224.4]
  static let stackSize: CGFloat = 46
  static let stackX: CGFloat = 30
  static let stackCenterY: [CGFloat] = [362, 438, 514]

  static let words = ["ser", "enerated", "ontent"]
  static let wordSize: CGFloat = 63
  /// CSS letter-spacing -0.035em, i.e. -2.2 at 63.
  static let wordLetterSpacingEm: CGFloat = -0.035
  /// Gap from the letter's box to its word; the C's open side takes a tighter one.
  static let wordGap: [CGFloat] = [3, 3, -2]
  /// The prototype's word boxes start 31 above the line's centre (331 / 407 / 483).
  static let wordTopAboveCenter: CGFloat = 31
  /// Inter's baseline below the top of a line-height:1 box, which lands on the letter's bottom.
  static let wordBaselineEm: CGFloat = 0.8637
  static let wordDimAlpha: CGFloat = 0.54
  static let wordSlideFrom: CGFloat = -16
  /// Inter's `wght` axis (CSS 800).
  static let wordWeight: CGFloat = 800

  static let dotRowSize: CGFloat = 13.2
  static let dotRowX: CGFloat = 289.2
  static let dotEndSize: CGFloat = 11.04
  static let dotEndGap: CGFloat = 5

  /// Each burst pixel falls this far after it peaks.
  static let particleFall: CGFloat = 18

  // MARK: Colours (spec "colors")

  static let background = color(0x0B0F09)
  static let ink = color(0xF4F8EA)
  static let pop = color(0xFF5FA2)
  static let wasabi = color(0xBFD957)
  static let grainAlpha: Float = 0.075

  // MARK: Burst (spec "particles"), precomputed so every launch looks the same

  struct Particle {
    let size: CGFloat
    let color: UIColor
    let dx: CGFloat
    let dy: CGFloat
    let rotation1: CGFloat
    let rotation2: CGFloat
    let durationMs: Double

    init(
      _ size: CGFloat,
      _ color: UIColor,
      _ dx: CGFloat,
      _ dy: CGFloat,
      _ rotation1: CGFloat,
      _ rotation2: CGFloat,
      _ durationMs: Double
    ) {
      self.size = size
      self.color = color
      self.dx = dx
      self.dy = dy
      self.rotation1 = rotation1
      self.rotation2 = rotation2
      self.durationMs = durationMs
    }
  }

  static let particles: [Particle] = [
    .init(4, pop, 35.93, -4.21, -52.1, 55.0, 759),
    .init(5, wasabi, 38.37, -32.3, 7.7, 44.3, 785),
    .init(7, ink, -30.13, -24.33, 37.4, 47.5, 634),
    .init(7, pop, -6.11, -54.83, 55.3, -90.5, 753),
    .init(8, pop, 28.38, -37.23, 13.9, 98.9, 856),
    .init(5, wasabi, -28.34, -44.33, -30.2, -83.4, 697),
    .init(6, ink, -36.21, -42.22, 10.3, 55.0, 848),
    .init(4, pop, -31.26, -31.42, 1.6, -18.9, 670),
    .init(8, pop, -38.44, -1.25, -28.1, 39.5, 860),
    .init(6, wasabi, -36.3, -15.99, -39.0, -32.5, 730),
    .init(5, ink, 5.01, -45.65, -48.0, 97.6, 739),
    .init(7, pop, 20.95, -41.55, 2.9, 1.2, 799),
    .init(8, pop, -17.03, -45.68, -44.8, 20.8, 711),
  ]

  // MARK: Grain

  /// The grain tile's jitter: the web prototype's keyframes (fractions of a layer twice the
  /// frame's size), 0.9 s round, steps(5) between each pair.
  static let grainKeys: [(x: CGFloat, y: CGFloat)] = [
    (0, 0), (-0.06, 0.04), (0.05, -0.07), (-0.03, 0.08), (0.07, 0.02), (0, 0),
  ]
  static let grainRoundMs = 900.0
  static let grainStepsPerPair = 5
  /// The tile is drawn at one pixel per design unit (Android's drawable-nodpi).
  static let grainTileUnits: CGFloat = 220

  /// The 25 grain offsets of one round, each held for `grainRoundMs / 25`.
  static var grainOffsets: [(x: CGFloat, y: CGFloat)] {
    var offsets: [(x: CGFloat, y: CGFloat)] = []
    for pair in 0..<(grainKeys.count - 1) {
      for step in 0..<grainStepsPerPair {
        let f = CGFloat(step) / CGFloat(grainStepsPerPair)
        offsets.append(
          (
            lerp(grainKeys[pair].x, grainKeys[pair + 1].x, f),
            lerp(grainKeys[pair].y, grainKeys[pair + 1].y, f)
          )
        )
      }
    }
    return offsets
  }

  // MARK: Easings (spec "easingsCubicBezier")

  static let easeLetterIn = ExpressSplashEasing(0.2, 1.2, 0.35, 1)
  static let easeSplit = ExpressSplashEasing(0.65, 0, 0.25, 1)
  static let easeWord = ExpressSplashEasing(0.2, 0.9, 0.25, 1)
  static let easeDim = ExpressSplashEasing(0, 0, 0.58, 1)
  static let easeDotIn = ExpressSplashEasing(0.3, 1.4, 0.5, 1)
  static let easeTravel = ExpressSplashEasing(0.5, 0, 0.2, 1)
  static let easeParticle = ExpressSplashEasing(0.2, 0.7, 0.3, 1)
  /// The fade into the app (Android's `EASE_FADE`).
  static let easeFade = (CGPoint(x: 0.42, y: 0), CGPoint(x: 1, y: 1))

  // MARK: Glyphs

  /// The U, G and C (custom letterforms, not a font) in a 100 x 100 box, stroked 26 wide with
  /// butt caps; the G's bar is `glyphGBar`, filled.
  static let glyphBox: CGFloat = 100
  static let glyphStroke: CGFloat = 26
  static let glyphGBar = CGRect(x: 48.5, y: 37, width: 51.5, height: 26)

  static func glyphPath(_ index: Int) -> CGPath {
    let path = CGMutablePath()
    let center = CGPoint(x: 50, y: 50)
    switch index {
    case 0:
      // "M13 0 V50 A37 37 0 0 0 87 50 V0"
      path.move(to: CGPoint(x: 13, y: 0))
      path.addLine(to: CGPoint(x: 13, y: 50))
      path.addRelativeArc(center: center, radius: 37, startAngle: .pi, delta: -.pi)
      path.addLine(to: CGPoint(x: 87, y: 0))
    case 1:
      // "M78.34 26.22 A37 37 0 1 0 87.00 50.00"
      let start = angleFromCenter(78.34, 26.22)
      path.move(to: pointOnCircle(start))
      path.addRelativeArc(center: center, radius: 37, startAngle: start, delta: -320 * .pi / 180)
    default:
      // "M77.50 25.24 A37 37 0 1 0 77.50 74.76"
      let start = angleFromCenter(77.5, 25.24)
      path.move(to: pointOnCircle(start))
      path.addRelativeArc(
        center: center,
        radius: 37,
        startAngle: start,
        delta: -(2 * .pi + 2 * start)
      )
    }
    return path
  }

  /// The angle of a point on the glyphs' circle (centre 50,50), with y down as on Android.
  private static func angleFromCenter(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
    atan2(y - 50, x - 50)
  }

  private static func pointOnCircle(_ angle: CGFloat) -> CGPoint {
    CGPoint(x: 50 + 37 * cos(angle), y: 50 + 37 * sin(angle))
  }

  // MARK: Helpers

  /// Linear progress through [start, start + duration] at `t`, clamped to 0...1.
  static func seg(_ t: Double, _ start: Double, _ duration: Double) -> Double {
    clamp01((t - start) / duration)
  }

  static func clamp01(_ value: Double) -> Double { max(0, min(1, value)) }

  private static func color(_ rgb: UInt32) -> UIColor {
    UIColor(
      red: CGFloat((rgb >> 16) & 0xFF) / 255,
      green: CGFloat((rgb >> 8) & 0xFF) / 255,
      blue: CGFloat(rgb & 0xFF) / 255,
      alpha: 1
    )
  }

  static func lerp(_ from: CGFloat, _ to: CGFloat, _ fraction: CGFloat) -> CGFloat {
    from + (to - from) * fraction
  }
}

/// The design frame fitted to a screen, with the words measured at that size (Android's
/// `UgcSplashRenderer.layout`), and where everything is at a time on the timeline.
struct ExpressSplashLayout {
  typealias T = ExpressSplashTimeline

  let size: CGSize
  /// Points per design unit.
  let scale: CGFloat
  let originX: CGFloat
  let originY: CGFloat
  /// The words' advance widths in points, letter spacing included.
  let wordWidths: [CGFloat]

  /// Scales the design frame to the screen's width (its height in landscape), centred so the
  /// G's line sits at the centre.
  init(size: CGSize, measureWord: (String, CGFloat) -> CGFloat) {
    self.size = size
    let scale = min(size.width / T.frameWidth, size.height / T.fitHeight)
    self.scale = scale
    originX = (size.width - T.frameWidth * scale) / 2
    originY = size.height / 2 - T.frameCenterY * scale
    wordWidths = T.words.map { measureWord($0, T.wordSize * scale) }
  }

  func x(_ designX: CGFloat) -> CGFloat { originX + designX * scale }
  func y(_ designY: CGFloat) -> CGFloat { originY + designY * scale }

  // MARK: Letters

  struct Letter {
    var alpha: CGFloat
    /// Top-left, in points.
    var origin: CGPoint
    /// Box size in design units (60 in the row, 46 in the stack).
    var size: CGFloat
  }

  func letter(_ i: Int, at t: Double) -> Letter {
    let appear = T.easeLetterIn(T.seg(t, T.tIn + Double(i) * T.tInStagger, T.tInDuration))
    let split = CGFloat(
      T.easeSplit(T.seg(t, T.tSplit + Double(i) * T.tSplitStagger, T.tSplitDuration))
    )
    let size = T.lerp(T.rowSize, T.stackSize, split)
    let left = T.lerp(T.rowX[i], T.stackX, split)
    let top = T.lerp(T.rowCenterY - T.rowSize / 2, T.stackCenterY[i] - T.stackSize / 2, split)
    return Letter(
      alpha: CGFloat(T.clamp01(appear)),
      origin: CGPoint(x: x(left), y: y(top)),
      size: size
    )
  }

  // MARK: Words

  struct Word {
    var alpha: CGFloat
    /// The word's left edge (it slides in from 16 to the left), in points.
    var left: CGFloat
    /// How much of it the left-to-right wipe shows, in points.
    var visibleWidth: CGFloat
  }

  func word(_ i: Int, at t: Double) -> Word {
    let p = CGFloat(T.easeWord(T.seg(t, T.tWords + Double(i) * T.tWordStagger, T.tWordDuration)))
    let dim = CGFloat(T.easeDim(T.seg(t, T.tDim + Double(i) * T.tWordStagger, T.tDimDuration)))
    let left = wordLeft(i) + (1 - p) * T.wordSlideFrom * scale
    return Word(
      alpha: p <= 0 ? 0 : 1 - (1 - T.wordDimAlpha) * dim,
      left: left,
      visibleWidth: p <= 0 ? 0 : wordWidths[i] * min(1, p)
    )
  }

  /// Where a word starts once it has slid in.
  func wordLeft(_ i: Int) -> CGFloat {
    x(T.stackX + T.stackSize + T.wordGap[i])
  }

  func wordBaseline(_ i: Int) -> CGFloat {
    y(T.stackCenterY[i] - T.wordTopAboveCenter + T.wordBaselineEm * T.wordSize)
  }

  // MARK: The full stop and its burst

  struct Dot {
    var alpha: CGFloat
    var frame: CGRect
  }

  /// In the row it sits on the row's baseline after the C; at the end, 5 after "Content", bottom
  /// on the C's line.
  private var dotEnd: CGRect {
    let size = T.dotEndSize * scale
    return CGRect(
      x: wordLeft(2) + wordWidths[2] + T.dotEndGap * scale,
      y: y(T.stackCenterY[2] + T.stackSize / 2 - T.dotEndSize),
      width: size,
      height: size
    )
  }

  func dot(at t: Double) -> Dot {
    let appear = T.easeDotIn(T.seg(t, T.tDotIn, T.tDotInDuration))
    let travel = CGFloat(T.easeTravel(T.seg(t, T.tTravel, T.tTravelDuration)))
    let rowX = x(T.dotRowX)
    let rowY = y(T.rowCenterY + T.rowSize / 2 - T.dotRowSize)
    let end = dotEnd
    let size = T.lerp(T.dotRowSize, T.dotEndSize, travel) * scale
    return Dot(
      alpha: CGFloat(T.clamp01(appear / 0.5)),
      frame: CGRect(
        x: T.lerp(rowX, end.minX, travel),
        y: T.lerp(rowY, end.minY, travel),
        width: size,
        height: size
      )
    )
  }

  struct Pixel {
    var alpha: CGFloat
    var center: CGPoint
    /// Degrees, clockwise.
    var rotation: CGFloat
  }

  /// Each pixel starts with its corner on the landed dot's centre, as in the prototype; keyframes
  /// at 0, .01, .6 and 1 of the eased progress.
  func particle(_ k: Int, at t: Double) -> Pixel {
    let particle = T.particles[k]
    let end = dotEnd
    let originX = end.midX
    let originY = end.midY
    let raw = (t - T.tBurst) / particle.durationMs
    let side = particle.size * scale
    func pixel(_ alpha: CGFloat, _ dx: CGFloat, _ dy: CGFloat, _ rotation: CGFloat) -> Pixel {
      Pixel(
        alpha: alpha,
        center: CGPoint(x: originX + dx * scale + side / 2, y: originY + dy * scale + side / 2),
        rotation: rotation
      )
    }
    guard t > T.tBurst else { return pixel(0, 0, 0, 0) }
    // Gone, where it ended (so its keyframes don't slide it back to the start).
    guard raw < 1 else {
      return pixel(0, particle.dx * 1.15, particle.dy + T.particleFall, particle.rotation2)
    }
    let q = CGFloat(T.easeParticle(raw))
    if q <= 0.01 {
      return pixel(q / 0.01, 0, 0, 0)
    } else if q <= 0.6 {
      let f = (q - 0.01) / 0.59
      return pixel(1, particle.dx * f, particle.dy * f, particle.rotation1 * f)
    } else {
      let f = (q - 0.6) / 0.4
      return pixel(
        max(0, 1 - f),
        T.lerp(particle.dx, particle.dx * 1.15, f),
        T.lerp(particle.dy, particle.dy + T.particleFall, f),
        T.lerp(particle.rotation1, particle.rotation2, f)
      )
    }
  }

  // MARK: Grain

  /// The tile's side in points.
  var grainTile: CGFloat { T.grainTileUnits * scale }

  /// Where a tile's corner is for a jitter offset (fractions of a layer twice the frame, which
  /// starts half a frame up and left).
  func grainPhase(_ offset: (x: CGFloat, y: CGFloat)) -> CGPoint {
    CGPoint(
      x: x(-T.frameWidth / 2 + offset.x * 2 * T.frameWidth),
      y: y(-T.frameHeight / 2 + offset.y * 2 * T.frameHeight)
    )
  }
}
