// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import QuartzCore
import UIKit

/// The sign-up screen's hero, ported from Android's `UgcSignupHeroView` (ugc-signup-handoff,
/// src/components/Hero.tsx): twelve topic tiles on a two-row conveyor that bounce on a beat, a
/// sound wave behind them that surges on the beat and on every keystroke, and emoji floating up
/// at the edges.
///
/// One frame clock drives all of it. The screen tells the hero where it may draw (`region`, read
/// every frame); when the keyboard opens that region shrinks and so does everything in it, tiles
/// down to 40 pt. Coordinates follow the handoff's 390 pt-wide design, with x scaled to this
/// view's width. Android draws on a canvas each frame; here the same numbers move layers, with
/// each tile's shadow rasterized once. Decorative: hidden from VoiceOver. With Reduce Motion on
/// it is a still picture. (Android's optional "N reacting" pill is never turned on there, so it
/// isn't ported.)
final class UgcSignupHeroView: UIView {
  private static let designWidth: CGFloat = 390

  // Conveyor (src/logic/conveyor.ts), in points; x in design units.
  private static let tileNames = [
    "cricket", "gossip", "politics", "movies", "music-headphones", "news-and-chai",
    "sports-trophy", "bollywood", "gaming-controller", "popcorn-entertainment",
    "music-microphone", "gaming-arcade",
  ]
  private static let tileCount = tileNames.count
  private static let lapSeconds: CGFloat = 64
  private static let tileMax: CGFloat = 104
  private static let tileMin: CGFloat = 40
  private static let enterX: CGFloat = 400
  private static let dropDwell: CGFloat = 36
  private static let tileTilt: [CGFloat] = [-4, 3, -2, 4, -3, 2]
  private static let edgeFade: CGFloat = 0.12
  /// Tile shadow: 0 14 22 rgba(0,0,0,.5). Android blurs with `BlurMaskFilter(11)`, a Gaussian
  /// sigma of about 6.85, which is what `shadowRadius` measures.
  private static let shadowDY: CGFloat = 14
  private static let shadowRadius: CGFloat = 11 * 0.57735 + 0.5

  // Bounce ("thump").
  private static let thumpPeriod: CGFloat = 1.3
  private static let thumpStagger: CGFloat = 0.17
  private static let thumpLift: CGFloat = 4
  private static let thumpScale: CGFloat = 0.04

  // Sound wave.
  private static let bars = 26
  private static let barWidth: CGFloat = 8
  private static let waveSide: CGFloat = 22
  private static let waveOpacity: CGFloat = 0.4
  private static let eqT: [CGFloat] = [0, 0.3, 0.55, 0.8, 1]
  private static let eqV: [CGFloat] = [0.22, 1, 0.5, 0.85, 0.35]

  // Beat and surge, in milliseconds.
  private static let beatMs: Double = 1300
  private static let surgeEaseMs: Double = 300
  private static let surgeHoldBeatMs: Double = 220
  private static let surgeHoldKeyMs: Double = 160
  private static let surgeScale: CGFloat = 1.32
  private static let reactThrottleMs: Double = 110
  private static let surgeEase = UgcCubicBezier(0.2, 0.9, 0.3, 1)

  // Emoji: Gen Z picks first, the usual ones last; 💀 and 😭 twice on purpose.
  private static let emojiChoices = [
    "💀", "🥀", "🐬", "🗿", "🫠",
    "🫡", "💅", "🤡", "🧢", "🫶",
    "🤌", "💀", "😭", "🔥", "😭",
    "😂", "❤️", "👀",
  ]
  private static let maxEmoji = 14
  private static let emojiRise: CGFloat = 150
  /// Emoji are drawn once at this size and scaled to theirs (20–28 pt).
  private static let emojiBaseSize: CGFloat = 28

  private static let barHeight: [CGFloat] = (0..<bars).map { i in
    let env = pow(sin(Double.pi * (Double(i) + 0.5) / Double(bars)), 1.3)
    return CGFloat((26 + env * 150).rounded())
  }
  private static let barDuration: [CGFloat] = (0..<bars).map { CGFloat(420 + ($0 * 173) % 380) / 1000 }
  private static let barDelay: [CGFloat] = (0..<bars).map { CGFloat(($0 * 211) % 800) / 1000 }
  private static let barHot: [Bool] = (0..<bars).map { i in
    pow(sin(Double.pi * (Double(i) + 0.5) / Double(bars)), 1.3) > 0.78
  }

  /// Where the tiles sit for one region; y in points, x in design units.
  private struct Geometry {
    var tile: CGFloat = 0
    var k: CGFloat = 0
    var y1: CGFloat = 0
    var y2: CGFloat = 0
    var seam: CGFloat = 0
    var row: CGFloat = 0
    var exitX: CGFloat = 0
    var loop: CGFloat = 0
  }

  private final class Emoji {
    let layer = CALayer()
    var x: CGFloat = 0
    var size: CGFloat = 0
    var bornMs: Double = 0
    var durationMs: Double = 0
    var opacity: CGFloat = 0
    var lift: CGFloat = 0
    var dx: CGFloat = 0
    var r0: CGFloat = 0
    var r1: CGFloat = 0
  }

  /// Where the hero may draw, top and bottom in this view's points, or nil for nowhere yet.
  /// Read every frame, so the hero follows the panel as the keyboard moves it.
  var region: (() -> (top: CGFloat, bottom: CGFloat)?)?

  private let waveLayer = CALayer()
  private var barLayers: [CALayer] = []
  private var barShowsHot: [Bool] = []
  private let tilesLayer = CALayer()
  private let fadeMask = CAGradientLayer()
  private var tileLayers: [CALayer] = []
  private let emojiLayer = CALayer()
  private var emoji: [Emoji] = []
  private var emojiImages: [String: (image: CGImage, size: CGSize)] = [:]

  private lazy var displayLink = UgcDisplayLink { [weak self] _ in self?.renderFrame() }
  private var animate = true
  private var startMs: Double = 0
  private var lastBeat = 0
  private var surgeStartMs: Double = 0
  private var surgeHoldMs: Double = 0
  private var surgeFrom: CGFloat = 0
  private var lastReactMs: Double = 0
  private var pendingSpawns: [Double] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    accessibilityElementsHidden = true

    layer.addSublayer(waveLayer)
    let barColor = UgcSignupColors.accent.withAlphaComponent(Self.waveOpacity).cgColor
    for _ in 0..<Self.bars {
      let bar = CALayer()
      bar.backgroundColor = barColor
      waveLayer.addSublayer(bar)
      barLayers.append(bar)
      barShowsHot.append(false)
    }

    // The tiles fade out over 12% of the width at each side.
    fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
    fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
    fadeMask.colors = [UIColor.clear, .black, .black, .clear].map(\.cgColor)
    fadeMask.locations = [0, Self.edgeFade, 1 - Self.edgeFade, 1].map { NSNumber(value: Double($0)) }
    tilesLayer.mask = fadeMask
    layer.addSublayer(tilesLayer)
    for name in Self.tileNames {
      guard let image = UIImage(named: "ugc-signup-tile-\(name)", in: .module, compatibleWith: nil)
      else { continue }
      let tile = CALayer()
      tile.bounds = CGRect(x: 0, y: 0, width: Self.tileMax, height: Self.tileMax)
      tile.contents = image.cgImage
      tile.contentsScale = image.scale
      tile.contentsGravity = .resizeAspect
      tile.minificationFilter = .trilinear
      tile.shadowColor = UIColor.black.cgColor
      tile.shadowOpacity = 0.5
      tile.shadowOffset = CGSize(width: 0, height: Self.shadowDY)
      tile.shadowRadius = Self.shadowRadius
      // The tile and its shadow are drawn once; each frame only moves, turns and scales them.
      tile.shouldRasterize = true
      tilesLayer.addSublayer(tile)
      tileLayers.append(tile)
    }

    layer.addSublayer(emojiLayer)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// A keystroke: the room reacts with a small surge and, usually, one emoji.
  func react() {
    guard animate else { return }
    let now = Self.nowMs
    if now - lastReactMs < Self.reactThrottleMs { return }
    lastReactMs = now
    startSurge(now, hold: Self.surgeHoldKeyMs)
    if CGFloat.random(in: 0..<1) < 0.6 { spawnEmoji(now) }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard let window else {
      displayLink.stop()
      return
    }
    animate = !UIAccessibility.isReduceMotionEnabled
    startMs = Self.nowMs
    lastBeat = 0
    surgeStartMs = 0
    for item in emoji { item.layer.removeFromSuperlayer() }
    emoji.removeAll()
    pendingSpawns.removeAll()
    if animate {
      // The opening scatter, before the first beat.
      for i in 0..<5 { pendingSpawns.append(startMs + Double(i) * 300) }
    }
    let scale = window.screen.scale
    for tile in tileLayers { tile.rasterizationScale = scale }
    // Runs with Reduce Motion too (time stands still), so the still picture follows the keyboard.
    displayLink.start()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    waveLayer.frame = bounds
    tilesLayer.frame = bounds
    fadeMask.frame = tilesLayer.bounds
    emojiLayer.frame = bounds
    CATransaction.commit()
    renderFrame()
  }

  private static var nowMs: Double { CACurrentMediaTime() * 1000 }

  private func renderFrame() {
    guard bounds.width > 0, let region = region?() else { return }
    let now = Self.nowMs
    let t = animate ? CGFloat((now - startMs) / 1000) : 0
    if animate {
      runBeats(now)
      runPendingSpawns(now)
    }
    let g = Self.geometry(top: region.top, bottom: region.bottom)
    let scaleX = bounds.width / Self.designWidth

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    drawWave(g, t: t, now: now, scaleX: scaleX)
    drawTiles(g, t: t, scaleX: scaleX)
    drawEmoji(g, now: now, scaleX: scaleX)
    CATransaction.commit()
  }

  // MARK: Geometry

  private static func geometry(top: CGFloat, bottom: CGFloat) -> Geometry {
    var g = Geometry()
    let h = bottom - top
    g.tile = max(tileMin, min(tileMax, (h - 16) / 2.19))
    g.k = g.tile / tileMax
    let gap = 20 * g.k
    g.y1 = top + (h - (2 * g.tile + gap)) / 2
    g.y2 = g.y1 + g.tile + gap
    g.seam = g.y1 + g.tile + gap / 2
    g.row = 410 + g.tile
    g.exitX = -g.tile - 10
    let spacing = max(118 * g.k, (2 * g.row + dropDwell) / CGFloat(tileCount))
    g.loop = spacing * CGFloat(tileCount)
    return g
  }

  /// Top-left of tile `i` at `t` seconds: x in design units, y in points.
  private static func tilePosition(_ g: Geometry, _ i: Int, _ t: CGFloat) -> CGPoint {
    let frac = positiveFraction(CGFloat(i) / CGFloat(tileCount) + t / lapSeconds)
    let u = frac * g.loop
    if u < g.row { return CGPoint(x: enterX - u, y: g.y1) }
    if u < g.row + dropDwell { return CGPoint(x: g.exitX, y: g.y2) }
    if u < 2 * g.row + dropDwell { return CGPoint(x: g.exitX + (u - g.row - dropDwell), y: g.y2) }
    return CGPoint(x: enterX, y: g.y1)
  }

  /// The thump's lift, 0 to 1, of tile `i` at `t` seconds.
  private static func thump(_ i: Int, _ t: CGFloat) -> CGFloat {
    let delay = (CGFloat(i) * thumpStagger).truncatingRemainder(dividingBy: thumpPeriod)
    let p = positiveFraction((t + delay) / thumpPeriod)
    if p < 0.1 { return easeInOut(p / 0.1) }
    if p < 0.26 { return 1 - easeInOut((p - 0.1) / 0.16) }
    return 0
  }

  private static func easeInOut(_ x: CGFloat) -> CGFloat {
    x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
  }

  private static func positiveFraction(_ value: CGFloat) -> CGFloat {
    let f = value.truncatingRemainder(dividingBy: 1)
    return f < 0 ? f + 1 : f
  }

  // MARK: Tiles

  private func drawTiles(_ g: Geometry, t: CGFloat, scaleX: CGFloat) {
    for (i, tile) in tileLayers.enumerated() {
      let position = Self.tilePosition(g, i, t)
      let a = animate ? Self.thump(i, t) : 0
      let centerX = position.x * scaleX + g.tile / 2
      let centerY = position.y + g.tile / 2 - Self.thumpLift * a * g.k
      let scale = g.k * (1 + Self.thumpScale * a)
      let tilt = Self.tileTilt[i % Self.tileTilt.count] * .pi / 180
      tile.position = CGPoint(x: centerX, y: centerY)
      tile.transform = CATransform3DScale(CATransform3DMakeRotation(tilt, 0, 0, 1), scale, scale, 1)
    }
  }

  // MARK: Wave

  private func drawWave(_ g: Geometry, t: CGFloat, now: Double, scaleX: CGFloat) {
    let surge = surgeAt(now)
    let hot = surgeStartMs != 0 && now - surgeStartMs < surgeHoldMs
    let waveScale = g.k * (1 + (Self.surgeScale - 1) * surge)
    let left = Self.waveSide * scaleX
    let right = bounds.width - Self.waveSide * scaleX
    let step = (right - left - Self.barWidth) / CGFloat(Self.bars - 1)
    for (i, bar) in barLayers.enumerated() {
      let eq = animate ? Self.eqAt(t, Self.barDuration[i], Self.barDelay[i]) : Self.eqV[0]
      let half = Self.barHeight[i] * eq * waveScale / 2
      let x = left + CGFloat(i) * step
      bar.frame = CGRect(x: x, y: g.seam - half, width: Self.barWidth, height: half * 2)
      bar.cornerRadius = min(Self.barWidth / 2, half)
      let showsHot = hot && Self.barHot[i]
      if showsHot != barShowsHot[i] {
        barShowsHot[i] = showsHot
        bar.backgroundColor = (showsHot ? UgcSignupColors.pop : UgcSignupColors.accent)
          .withAlphaComponent(Self.waveOpacity).cgColor
      }
    }
  }

  /// One bar's level: the eq keyframes, played back and forth, eased per segment.
  private static func eqAt(_ t: CGFloat, _ duration: CGFloat, _ delay: CGFloat) -> CGFloat {
    let c = (t + delay) / duration
    let n = Int(floor(c))
    var p = c - CGFloat(n)
    if n % 2 == 1 { p = 1 - p }
    var s = 0
    while s < 3 && p > eqT[s + 1] { s += 1 }
    let lp = (p - eqT[s]) / (eqT[s + 1] - eqT[s])
    return eqV[s] + (eqV[s + 1] - eqV[s]) * easeInOut(lp)
  }

  // MARK: Beat and surge

  private func runBeats(_ now: Double) {
    let beat = Int((now - startMs) / Self.beatMs)
    guard beat > lastBeat else { return }
    lastBeat = beat
    startSurge(now, hold: Self.surgeHoldBeatMs)
    let burst = 2 + (Bool.random() ? 1 : 0)
    for i in 0..<burst { pendingSpawns.append(now + Double(i) * 260) }
  }

  /// Eases toward full over 300 ms, then back from wherever it got to once the hold ends.
  private func startSurge(_ now: Double, hold: Double) {
    surgeFrom = surgeAt(now)
    surgeStartMs = now
    surgeHoldMs = hold
  }

  private func surgeAt(_ now: Double) -> CGFloat {
    guard surgeStartMs != 0 else { return 0 }
    let elapsed = now - surgeStartMs
    if elapsed < surgeHoldMs {
      return rise(min(1, elapsed / Self.surgeEaseMs))
    }
    let atRelease = rise(min(1, surgeHoldMs / Self.surgeEaseMs))
    let f = min(1, (elapsed - surgeHoldMs) / Self.surgeEaseMs)
    return atRelease * (1 - CGFloat(Self.surgeEase(f)))
  }

  private func rise(_ f: Double) -> CGFloat {
    surgeFrom + (1 - surgeFrom) * CGFloat(Self.surgeEase(f))
  }

  // MARK: Emoji

  private func runPendingSpawns(_ now: Double) {
    let due = pendingSpawns.filter { $0 <= now }
    guard !due.isEmpty else { return }
    pendingSpawns.removeAll { $0 <= now }
    for _ in due { spawnEmoji(now) }
  }

  /// One emoji at the left or right edge, never over the tiles.
  private func spawnEmoji(_ now: Double) {
    let character = Self.emojiChoices.randomElement() ?? "🔥"
    guard let rendered = emojiImage(character) else { return }
    let e = Emoji()
    let left = Bool.random()
    e.x = left ? 6 + .random(in: 0..<1) * 44 : 318 + .random(in: 0..<1) * 44
    e.size = 20 + .random(in: 0..<1) * 8
    e.bornMs = now
    e.durationMs = 2600 + Double.random(in: 0..<1) * 1600
    e.opacity = 0.7 + .random(in: 0..<1) * 0.25
    e.lift = .random(in: 0..<1) * 30
    e.dx = (.random(in: 0..<1) - 0.5) * 40
    e.r0 = (.random(in: 0..<1) - 0.5) * 30
    e.r1 = (.random(in: 0..<1) - 0.5) * 30
    e.layer.contents = rendered.image
    e.layer.contentsScale = window?.screen.scale ?? 3
    e.layer.bounds = CGRect(origin: .zero, size: rendered.size)
    e.layer.opacity = 0
    if emoji.count >= Self.maxEmoji {
      emoji.removeFirst().layer.removeFromSuperlayer()
    }
    emojiLayer.addSublayer(e.layer)
    emoji.append(e)
  }

  private func drawEmoji(_ g: Geometry, now: Double, scaleX: CGFloat) {
    let k = 0.6 + 0.4 * g.k
    emoji.removeAll { e in
      let v = CGFloat((now - e.bornMs) / e.durationMs)
      if v >= 1 {
        e.layer.removeFromSuperlayer()
        return true
      }
      // Fades in over the first 12% of its life and out over the last 45%.
      let opacity =
        v < 0.12 ? v / 0.12 * e.opacity : v < 0.55 ? e.opacity : e.opacity * (1 - (v - 0.55) / 0.45)
      let baseY = 136 - e.lift - e.size
      let y = g.seam + (baseY - Self.emojiRise * v) * k
      let x = Self.designWidth / 2 + (e.x - Self.designWidth / 2) * k + e.dx * v * k
      let scale = e.size / Self.emojiBaseSize * k * (0.6 + 0.4 * v)
      let angle = (e.r0 + (e.r1 - e.r0) * v) * .pi / 180
      e.layer.opacity = Float(max(0, min(1, opacity)))
      e.layer.position = CGPoint(x: (x + e.size / 2) * scaleX, y: y + e.size / 2)
      e.layer.transform = CATransform3DScale(CATransform3DMakeRotation(angle, 0, 0, 1), scale, scale, 1)
      return false
    }
  }

  /// The emoji drawn once at 28 pt, centred on its line box as Android centres the text.
  private func emojiImage(_ character: String) -> (image: CGImage, size: CGSize)? {
    if let cached = emojiImages[character] { return cached }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: UIFont.systemFont(ofSize: Self.emojiBaseSize)
    ]
    let text = character as NSString
    let measured = text.size(withAttributes: attributes)
    let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
    guard size.width > 0, size.height > 0 else { return nil }
    let format = UIGraphicsImageRendererFormat()
    format.scale = window?.screen.scale ?? 3
    format.opaque = false
    let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      text.draw(
        at: CGPoint(x: (size.width - measured.width) / 2, y: (size.height - measured.height) / 2),
        withAttributes: attributes
      )
    }
    guard let cgImage = image.cgImage else { return nil }
    let entry = (image: cgImage, size: size)
    emojiImages[character] = entry
    return entry
  }
}
