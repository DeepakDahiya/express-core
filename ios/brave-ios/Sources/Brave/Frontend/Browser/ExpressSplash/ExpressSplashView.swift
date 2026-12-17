// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreText
import QuartzCore
import UIKit

/// The UGC splash over the whole screen (Android's `UgcSplashView` and `UgcSplashRenderer`): the
/// animation plays, the phrase holds, and it fades into the app.
///
/// Android draws every frame on a render thread of its own, because the browser starting up keeps
/// the UI thread busy for whole seconds. Here the whole timeline is handed to Core Animation up
/// front instead: each moving part is a layer whose properties are sampled from
/// `ExpressSplashLayout` at 120 Hz into keyframe animations, which the render server plays on its
/// own, however busy the main thread is. The layers' own values are the finished phrase, so
/// taking the animations off (a tap, the app going to the background) leaves the phrase.
///
/// The timeline starts with the first frame that reaches the screen: the animations are added
/// without a begin time, which Core Animation sets when the frame is committed (Android's clock
/// also waits for the surface's first frame).
@MainActor
final class ExpressSplashView: UIView {
  typealias T = ExpressSplashTimeline

  enum Style {
    /// The animation plays to the phrase, which holds.
    case animated
    /// Reduce Motion: the finished phrase, still (Android's animations-off path).
    case still
    /// The first frame only (background and grain), still: a launch that opens content, which on
    /// Android goes straight through with no splash; this only carries the dark launch screen
    /// into the browser.
    case cover
  }

  let style: Style
  /// The phrase is up: played through, skipped to, or the timeline taken off.
  var onPhraseUp: (() -> Void)?
  var onTap: (() -> Void)?

  /// Keyframes per second of timeline.
  private static let samplesPerSecond = 120.0
  private static let accessibilityText = "UGC, User Generated Content"

  /// Debug: the timeline plays this many times slower.
  private let slowMotion: Double
  /// The timeline's time space (slowed down for `slowMotion`).
  private let content = CALayer()
  private var builtSize = CGSize.zero

  private enum Timeline {
    case notStarted
    /// `start` is the timeline's begin time in `content`'s time space, once Core Animation has
    /// set it.
    case playing(start: CFTimeInterval?)
    case phrase
  }

  private var timeline = Timeline.notStarted
  /// Bumped whenever the layers or their animations are replaced, so a replaced clock's stop
  /// is ignored.
  private var generation = 0
  /// Layers carrying timeline animations (not the grain's).
  private var animatedLayers: [CALayer] = []
  private var grain: CALayer?
  private var fadeAnimator: UIViewPropertyAnimator?

  init(style: Style, slowMotion: Double) {
    self.style = style
    self.slowMotion = max(1, slowMotion)
    super.init(frame: .zero)
    backgroundColor = T.background
    isOpaque = true
    content.speed = Float(1 / self.slowMotion)
    layer.addSublayer(content)

    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    if style != .cover {
      isAccessibilityElement = true
      accessibilityLabel = Self.accessibilityText
      accessibilityTraits = .none
    }
    // Screen readers stay on the splash, not on the browser starting up under it.
    accessibilityViewIsModal = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  @objc private func tapped() {
    onTap?()
  }

  override func accessibilityActivate() -> Bool {
    onTap?()
    return true
  }

  // MARK: - Layout

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    content.frame = bounds
    CATransaction.commit()
    guard bounds.width > 0, bounds.height > 0, bounds.size != builtSize else { return }
    builtSize = bounds.size
    rebuild()
  }

  private var displayScale: CGFloat {
    let scale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
    return scale > 0 ? scale : 3
  }

  /// Lays the frame out for the current size (a rotation mid-play carries on where it was).
  private func rebuild() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    content.sublayers?.forEach { $0.removeFromSuperlayer() }
    animatedLayers = []
    generation += 1
    grain = nil

    let fontSize = T.wordSize * min(bounds.width / T.frameWidth, bounds.height / T.fitHeight)
    let font = ExpressSplashWords.font(size: fontSize)
    let layout = ExpressSplashLayout(size: bounds.size) { word, _ in
      ExpressSplashWords.width(of: ExpressSplashWords.line(word, font: font))
    }

    buildGrain(layout)
    var parts = Parts()
    if style != .cover {
      parts = buildPhrase(layout, font: font)
    }
    let clock = CALayer()
    clock.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    content.addSublayer(clock)

    guard style == .animated else {
      timeline = .phrase
      return
    }
    switch timeline {
    case .notStarted, .playing(start: .none):
      timeline = .playing(start: nil)
      addTimeline(layout, parts: parts, clock: clock, beginTime: 0)
    case .playing(let start?):
      addTimeline(layout, parts: parts, clock: clock, beginTime: start)
    case .phrase:
      break
    }
    addGrainJitter(layout, beginTime: timelineStart ?? 0)
  }

  private var timelineStart: CFTimeInterval? {
    if case .playing(let start) = timeline { return start }
    return nil
  }

  // MARK: - Layers

  private struct Parts {
    var letters: [CALayer] = []
    var words: [CALayer] = []
    var dot: CALayer?
    var particles: [CALayer] = []
  }

  /// The film grain over the whole screen: a 220-unit tile repeated (Android draws it with a
  /// repeating bitmap shader), at 7.5%. The layer spans past every edge by the jitter's reach.
  private func buildGrain(_ layout: ExpressSplashLayout) {
    guard let tileImage = UIImage(named: "ugc-splash-grain", in: .module, compatibleWith: nil)?
      .cgImage
    else { return }
    // Whole device pixels, so the tiles meet without seams.
    let tile = max(1, (layout.grainTile * displayScale).rounded() / displayScale)
    let reachX = 0.08 * 2 * T.frameWidth * layout.scale
    let reachY = 0.08 * 2 * T.frameHeight * layout.scale
    let phase = layout.grainPhase(T.grainOffsets[0])
    let left = phase.x - ceil((phase.x + reachX) / tile) * tile
    let top = phase.y - ceil((phase.y + reachY) / tile) * tile
    let columns = max(1, Int(ceil((layout.size.width + reachX - left) / tile)))
    let rows = max(1, Int(ceil((layout.size.height + reachY - top) / tile)))

    let tileLayer = CALayer()
    tileLayer.contents = tileImage
    tileLayer.contentsGravity = .resize
    tileLayer.magnificationFilter = .linear
    tileLayer.frame = CGRect(x: 0, y: 0, width: tile, height: tile)

    let row = CAReplicatorLayer()
    row.frame = CGRect(x: 0, y: 0, width: CGFloat(columns) * tile, height: tile)
    row.instanceCount = columns
    row.instanceTransform = CATransform3DMakeTranslation(tile, 0, 0)
    row.addSublayer(tileLayer)

    let grid = CAReplicatorLayer()
    grid.frame = CGRect(
      x: left,
      y: top,
      width: CGFloat(columns) * tile,
      height: CGFloat(rows) * tile
    )
    grid.instanceCount = rows
    grid.instanceTransform = CATransform3DMakeTranslation(0, tile, 0)
    grid.addSublayer(row)
    grid.opacity = T.grainAlpha
    content.addSublayer(grid)
    grain = grid
  }

  /// The letters, words, dot and burst, each holding its finished-phrase values.
  private func buildPhrase(_ layout: ExpressSplashLayout, font: UIFont) -> Parts {
    var parts = Parts()
    let end = T.tEnd
    let ink = T.ink.cgColor

    // The U, G and C: a box the row's size, scaled down into the stack.
    let box = T.rowSize * layout.scale
    let unit = box / T.glyphBox
    var toBox = CGAffineTransform(scaleX: unit, y: unit)
    for i in 0..<3 {
      let letter = CALayer()
      letter.anchorPoint = .zero
      letter.bounds = CGRect(x: 0, y: 0, width: box, height: box)
      let stroke = CAShapeLayer()
      stroke.frame = letter.bounds
      stroke.contentsScale = displayScale
      stroke.path = T.glyphPath(i).copy(using: &toBox)
      stroke.lineWidth = T.glyphStroke * unit
      stroke.lineCap = .butt
      stroke.fillColor = nil
      stroke.strokeColor = ink
      letter.addSublayer(stroke)
      if i == 1 {
        let bar = CAShapeLayer()
        bar.frame = letter.bounds
        bar.contentsScale = displayScale
        bar.path = CGPath(rect: T.glyphGBar.applying(toBox), transform: nil)
        bar.fillColor = ink
        letter.addSublayer(bar)
      }
      let state = layout.letter(i, at: end)
      letter.position = state.origin
      let scale = state.size / T.rowSize
      letter.transform = CATransform3DMakeScale(scale, scale, scale)
      letter.opacity = Float(state.alpha)
      content.addSublayer(letter)
      parts.letters.append(letter)
    }

    // The words: a wipe (a clipping box that grows from the word's left edge) over the text.
    for i in 0..<3 {
      let rendered = ExpressSplashWords.render(
        T.words[i],
        font: font,
        displayScale: displayScale
      )
      let wipe = CALayer()
      wipe.anchorPoint = .zero
      wipe.masksToBounds = true
      let text = CALayer()
      text.contents = rendered.image
      text.contentsScale = displayScale
      text.frame = CGRect(
        x: -rendered.padding,
        y: layout.wordBaseline(i) - rendered.baselineFromTop,
        width: rendered.size.width,
        height: rendered.size.height
      )
      wipe.addSublayer(text)
      let state = layout.word(i, at: end)
      wipe.position = CGPoint(x: state.left, y: 0)
      wipe.bounds = CGRect(x: 0, y: 0, width: state.visibleWidth, height: layout.size.height)
      wipe.opacity = Float(state.alpha)
      content.addSublayer(wipe)
      parts.words.append(wipe)
    }

    // The full stop.
    let dot = CALayer()
    dot.anchorPoint = .zero
    dot.backgroundColor = T.pop.cgColor
    let dotState = layout.dot(at: end)
    dot.position = dotState.frame.origin
    dot.bounds = CGRect(origin: .zero, size: dotState.frame.size)
    dot.opacity = Float(dotState.alpha)
    content.addSublayer(dot)
    parts.dot = dot

    // The burst's pixels, gone by the end.
    for (k, particle) in T.particles.enumerated() {
      let pixel = CALayer()
      let side = particle.size * layout.scale
      pixel.bounds = CGRect(x: 0, y: 0, width: side, height: side)
      pixel.backgroundColor = particle.color.cgColor
      pixel.position = layout.particle(k, at: end).center
      pixel.opacity = 0
      content.addSublayer(pixel)
      parts.particles.append(pixel)
    }
    return parts
  }

  // MARK: - Timeline

  private func addTimeline(
    _ layout: ExpressSplashLayout,
    parts: Parts,
    clock: CALayer,
    beginTime: CFTimeInterval
  ) {
    let end = T.tEnd
    var times = Array(stride(from: 0, to: end, by: 1000 / Self.samplesPerSecond))
    times.append(end)
    let keyTimes = times.map { NSNumber(value: $0 / end) }

    /// One keyframe animation over the whole timeline; a run of equal samples keeps only its
    /// ends, and a property that never moves gets none (its layer already holds the value).
    func animate<V: Equatable>(
      _ layer: CALayer,
      _ keyPath: String,
      _ values: [V],
      _ box: (V) -> Any
    ) {
      guard let first = values.first, values.contains(where: { $0 != first }) else { return }
      let last = values.count - 1
      let kept = values.indices.filter { i in
        i == 0 || i == last || values[i] != values[i - 1] || values[i] != values[i + 1]
      }
      let animation = CAKeyframeAnimation(keyPath: keyPath)
      animation.values = kept.map { box(values[$0]) }
      animation.keyTimes = kept.map { keyTimes[$0] }
      animation.calculationMode = .linear
      animation.duration = end / 1000
      animation.beginTime = beginTime
      layer.add(animation, forKey: "ugc.\(keyPath)")
      animatedLayers.append(layer)
    }
    func point(_ value: CGPoint) -> Any { NSValue(cgPoint: value) }
    func rect(_ value: CGRect) -> Any { NSValue(cgRect: value) }
    func number(_ value: CGFloat) -> Any { NSNumber(value: Double(value)) }
    func opacity(_ value: CGFloat) -> Any { NSNumber(value: Float(value)) }

    for (i, letter) in parts.letters.enumerated() {
      let states = times.map { layout.letter(i, at: $0) }
      animate(letter, "position", states.map(\.origin), point)
      animate(letter, "transform.scale", states.map { $0.size / T.rowSize }, number)
      animate(letter, "opacity", states.map(\.alpha), opacity)
    }
    for (i, wipe) in parts.words.enumerated() {
      let states = times.map { layout.word(i, at: $0) }
      animate(wipe, "position", states.map { CGPoint(x: $0.left, y: 0) }, point)
      animate(
        wipe,
        "bounds",
        states.map { CGRect(x: 0, y: 0, width: $0.visibleWidth, height: layout.size.height) },
        rect
      )
      animate(wipe, "opacity", states.map(\.alpha), opacity)
    }
    if let dot = parts.dot {
      let states = times.map { layout.dot(at: $0) }
      animate(dot, "position", states.map(\.frame.origin), point)
      animate(dot, "bounds", states.map { CGRect(origin: .zero, size: $0.frame.size) }, rect)
      animate(dot, "opacity", states.map(\.alpha), opacity)
    }
    for (k, pixel) in parts.particles.enumerated() {
      let states = times.map { layout.particle(k, at: $0) }
      animate(pixel, "position", states.map(\.center), point)
      animate(pixel, "transform.rotation.z", states.map { $0.rotation * .pi / 180 }, number)
      animate(pixel, "opacity", states.map(\.alpha), opacity)
    }

    // The clock: its end is the phrase (Android's `T_OUT`); its start is the timeline's.
    let generation = self.generation
    let delegate = ExpressSplashClock()
    delegate.didStart = { [weak self] animation in
      guard let self, self.generation == generation,
        case .playing(start: .none) = self.timeline
      else { return }
      let begin = animation.beginTime
      self.timeline = .playing(
        start: begin > 0 ? begin : self.content.convertTime(CACurrentMediaTime(), from: nil)
      )
    }
    delegate.didStop = { [weak self] finished in
      guard let self, finished, self.generation == generation, case .playing = self.timeline
      else { return }
      self.timeline = .phrase
      self.onPhraseUp?()
    }
    let tick = CABasicAnimation(keyPath: "opacity")
    tick.fromValue = 0
    tick.toValue = 1
    tick.duration = T.tOut / 1000
    tick.beginTime = beginTime
    tick.delegate = delegate
    clock.add(tick, forKey: "ugc.clock")
    animatedLayers.append(clock)
  }

  /// The grain jumps through its 25 offsets each 0.9 s, for as long as the splash shows.
  private func addGrainJitter(_ layout: ExpressSplashLayout, beginTime: CFTimeInterval) {
    guard let grain, style == .animated else { return }
    let offsets = T.grainOffsets
    let base = layout.grainPhase(offsets[0])
    let values = offsets.map { offset -> NSValue in
      let phase = layout.grainPhase(offset)
      return NSValue(
        cgPoint: CGPoint(
          x: grain.position.x + phase.x - base.x,
          y: grain.position.y + phase.y - base.y
        )
      )
    }
    let jitter = CAKeyframeAnimation(keyPath: "position")
    jitter.values = values
    // Discrete: one more key time than values.
    jitter.keyTimes = (0...offsets.count).map {
      NSNumber(value: Double($0) / Double(offsets.count))
    }
    jitter.calculationMode = .discrete
    jitter.duration = T.grainRoundMs / 1000
    jitter.repeatCount = .infinity
    jitter.beginTime = beginTime
    // Kept through a trip to the background.
    jitter.isRemovedOnCompletion = false
    grain.add(jitter, forKey: "ugc.grain")
  }

  /// A tap, or the app going to the background: straight to the finished phrase (Android's
  /// `skip`), which then fades once the app is ready.
  func skipToPhrase() {
    guard case .playing = timeline else { return }
    timeline = .phrase
    generation += 1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for layer in animatedLayers {
      layer.removeAllAnimations()
    }
    animatedLayers = []
    CATransaction.commit()
    onPhraseUp?()
  }

  /// Back from the background: the grain moves again if it stopped.
  func resumeGrainIfNeeded() {
    guard style == .animated, let grain, grain.animation(forKey: "ugc.grain") == nil,
      bounds.width > 0
    else { return }
    let fontSize = T.wordSize * min(bounds.width / T.frameWidth, bounds.height / T.fitHeight)
    let font = ExpressSplashWords.font(size: fontSize)
    let layout = ExpressSplashLayout(size: bounds.size) { word, _ in
      ExpressSplashWords.width(of: ExpressSplashWords.line(word, font: font))
    }
    addGrainJitter(layout, beginTime: 0)
  }

  // MARK: - The end

  /// Fades into the app (Android's 300 ms ease-in); what is left of the burst plays on under it.
  func fadeOut(duration: TimeInterval, completion: @escaping () -> Void) {
    guard fadeAnimator == nil else { return }
    let (c1, c2) = T.easeFade
    let animator = UIViewPropertyAnimator(
      duration: duration,
      controlPoint1: c1,
      controlPoint2: c2
    ) { [weak self] in
      self?.alpha = 0
    }
    animator.addCompletion { _ in completion() }
    fadeAnimator = animator
    animator.startAnimation()
  }
}

/// Reports the clock animation's start and stop (a `CAAnimation` holds its delegate strongly, so
/// this holds the view only weakly, through its closures).
@MainActor
private final class ExpressSplashClock: NSObject, CAAnimationDelegate {
  var didStart: ((CAAnimation) -> Void)?
  var didStop: ((Bool) -> Void)?

  nonisolated func animationDidStart(_ anim: CAAnimation) {
    MainActor.assumeIsolated { didStart?(anim) }
  }

  nonisolated func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
    MainActor.assumeIsolated { didStop?(flag) }
  }
}

/// The words in Inter at weight 800 (the variable font the app ships, as on Android), with the
/// handoff's -0.035em letter spacing.
@MainActor
enum ExpressSplashWords {
  struct Rendered {
    let image: CGImage?
    /// Points, padding included.
    let size: CGSize
    /// From the image's top to the baseline.
    let baselineFromTop: CGFloat
    /// Empty space left of the word's start.
    let padding: CGFloat
  }

  private static var interRegistered = false

  static func font(size: CGFloat) -> UIFont {
    registerInter()
    let wghtAxis = 0x7767_6874  // 'wght'
    let descriptor = UIFontDescriptor(fontAttributes: [
      .family: "Inter",
      UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [
        wghtAxis: ExpressSplashTimeline.wordWeight
      ],
    ])
    let font = UIFont(descriptor: descriptor, size: size)
    if font.familyName == "Inter" { return font }
    // Android falls back to sans-serif at 800 too.
    return .systemFont(ofSize: size, weight: .heavy)
  }

  private static func registerInter() {
    guard !interRegistered else { return }
    interRegistered = true
    guard !UIFont.familyNames.contains("Inter"),
      let url = Bundle.module.url(forResource: "Inter-Variable", withExtension: "ttf")
    else { return }
    CTFontManagerRegisterFontURLs([url] as CFArray, .process, true, nil)
  }

  private static func kern(_ font: UIFont) -> CGFloat {
    ExpressSplashTimeline.wordLetterSpacingEm * font.pointSize
  }

  static func line(_ word: String, font: UIFont) -> CTLine {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .kern: kern(font),
      NSAttributedString.Key(kCTForegroundColorAttributeName as String):
        ExpressSplashTimeline.ink.cgColor,
    ]
    let text = NSAttributedString(string: word, attributes: attributes)
    return CTLineCreateWithAttributedString(text)
  }

  /// The advance width, letter spacing after every letter included (as Android measures it).
  static func width(of line: CTLine) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
  }

  static func render(_ word: String, font: UIFont, displayScale: CGFloat) -> Rendered {
    let textLine = Self.line(word, font: font)
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    let width = CGFloat(CTLineGetTypographicBounds(textLine, &ascent, &descent, &leading))
    let padding = ceil(font.pointSize * 0.3)
    let size = CGSize(
      width: ceil(width) + padding * 2,
      height: ceil(ascent + descent) + padding * 2
    )
    let format = UIGraphicsImageRendererFormat()
    format.scale = displayScale
    format.opaque = false
    let baselineFromBottom = padding + descent
    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
      let cg = context.cgContext
      cg.translateBy(x: 0, y: size.height)
      cg.scaleBy(x: 1, y: -1)
      // Android spaces half before and half after each letter; Core Text puts it all after.
      cg.textPosition = CGPoint(x: padding + kern(font) / 2, y: baselineFromBottom)
      CTLineDraw(textLine, cg)
    }
    return Rendered(
      image: image.cgImage,
      size: size,
      baselineFromTop: size.height - baselineFromBottom,
      padding: padding
    )
  }
}
