// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import BraveUI
import ExpressCore
import SwiftUI
import UIKit
import Web

// The Comments button on a web search's results page (Android's `SearchButtonController`,
// handoff spec/02). While the default engine's results page is on screen (AI search on, not a
// private tab) the pill takes the search geometry: Home, the divider, and the Comments icon with
// a number centred in the rest (190 pt, 222 pt with a number). What it shows comes from UGC's
// answer for the search (`ExpressSearchClient`):
//
// - "add comment" (the app's own look) while loading, for case 4, and when nothing loads;
// - the 3a fan (`ExpressSearchFan`) on one of the first two searches with five takes to show,
//   settling into 6a counting from 0;
// - 6a, the count-up from what the reader last saw, with takes, faces and emoji flying in;
// - quiet (fewer than 3 takes, or nothing new): the wasabi icon and the number, still;
// - case 3: the plain icon and the number, still;
// - after Start conversation on this search: the static count until the server answers `exact`.
//
// Animations start only once the page has painted and the answer is in; an answer later than
// ~3 s after the paint shows the final state without animating. Tapping opens the results page
// as a circle growing out of the button (`BVC+ExpressSearchButton.swift`); after a new
// conversation is started there the button plays "your reaction lives here"
// (`ExpressSearchLivesHere`).

// MARK: - Motion

/// The reference's easings and timings, shared by the settle, the fan and lives-here (Android's
/// `SearchButtonController.Overlays` and `SearchStyle`).
enum ExpressSearchMotion {
  /// The page reveal and the fan's fly-up (`SearchStyle.REVEAL_MS`).
  static let revealMs: Double = 450
  /// Reduced motion's crossfades (`SearchStyle.REDUCED_MS`).
  static let reducedMs: Double = 200

  /// Whether to animate: Reduce Motion skips the spiral, the fly-ins and the fly-in card
  /// (spec/08) and crossfades instead.
  static var isOn: Bool { !UIAccessibility.isReduceMotionEnabled }

  static func cl(_ x: Double) -> Double { max(0, min(1, x)) }

  /// Cubic ease-out.
  static func eo(_ x: Double) -> Double { 1 - pow(1 - cl(x), 3) }

  /// Cubic ease-in-out.
  static func io(_ x: Double) -> Double {
    let x = cl(x)
    return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
  }

  /// Back-out (overshoots ~10% and settles), 0 before it starts.
  static func ob(_ x: Double) -> Double {
    let x = cl(x)
    if x <= 0 { return 0 }
    let c1 = 1.70158
    let c3 = c1 + 1
    return 1 + c3 * pow(x - 1, 3) + c1 * pow(x - 1, 2)
  }

  /// Steep ease-in (the lives-here card's dive).
  static func ei(_ x: Double) -> Double { pow(cl(x), 2.4) }

  /// Progress of `now` through [`a`, `b`].
  static func r(_ now: Double, _ a: Double, _ b: Double) -> Double { cl((now - a) / (b - a)) }

  /// `cubic-bezier(.2,.9,.3,1)` over `ms` (`SearchStyle.EASE_OUT`).
  static func easeOut(_ ms: Double) -> Animation {
    .timingCurve(0.2, 0.9, 0.3, 1, duration: ms / 1000)
  }

  private static let decimal: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.numberStyle = .decimal
    return formatter
  }()

  /// Counts on the button: "2,431", compact ("123K") past 99,999 (`SearchStyle.count`).
  static func count(_ n: Int) -> String {
    if n < 100_000 { return decimal.string(from: NSNumber(value: n)) ?? "\(n)" }
    return ExpressNumberFormat.compact(n)
  }

  /// SwiftUI line spacing that brings Inter at `size` to a CSS `lineHeight`.
  static func lineSpacing(_ size: CGFloat, _ lineHeight: CGFloat) -> CGFloat {
    max(0, lineHeight - size * 1.21)
  }
}

// MARK: - Frame clock

/// A frame clock in milliseconds (Android's long `ValueAnimator` read in animation time): calls
/// `onFrame` every display frame from `start(afterMs:)` until `stop()`.
@MainActor
final class ExpressSearchTicker {
  private var link: CADisplayLink?
  private var startTime: CFTimeInterval = 0
  private let onFrame: @MainActor (Double) -> Void

  init(onFrame: @escaping @MainActor (Double) -> Void) {
    self.onFrame = onFrame
  }

  var isRunning: Bool { link != nil }

  func start(afterMs delay: Double = 0) {
    stop()
    startTime = CACurrentMediaTime() + delay / 1000
    let proxy = ExpressSearchTickerProxy(owner: self)
    let link = CADisplayLink(target: proxy, selector: #selector(ExpressSearchTickerProxy.tick(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  func stop() {
    link?.invalidate()
    link = nil
  }

  fileprivate func tick(_ link: CADisplayLink) {
    let ms = (link.timestamp - startTime) * 1000
    guard ms >= 0 else { return }
    onFrame(ms)
  }
}

/// The display link's target, so the link (which retains its target) doesn't keep the ticker.
private final class ExpressSearchTickerProxy: NSObject {
  weak var owner: ExpressSearchTicker?

  init(owner: ExpressSearchTicker) {
    self.owner = owner
  }

  @MainActor @objc func tick(_ link: CADisplayLink) {
    guard let owner else {
      link.invalidate()
      return
    }
    owner.tick(link)
  }
}

// MARK: - Overlay layers

/// A layer over the browser that lets touches through except on the views in it that take them
/// (Android's pass-through `FrameLayout`s).
final class ExpressSearchOverlayLayer: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    clipsToBounds = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return hit === self ? nil : hit
  }
}

/// SwiftUI content in a plain view that the overlays move, scale and fade frame by frame. Takes
/// no touches unless `interactive`.
final class ExpressSearchHostedView: UIView {
  private let host: UIHostingController<AnyView>

  init<Content: View>(_ content: Content, interactive: Bool = false) {
    host = UIHostingController(rootView: AnyView(content))
    super.init(frame: .zero)
    backgroundColor = .clear
    clipsToBounds = false
    host.view.backgroundColor = .clear
    host.safeAreaRegions = []
    host.view.frame = bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(host.view)
    isUserInteractionEnabled = interactive
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  /// The content's own size, at most `width` wide when given.
  func fittingSize(width: CGFloat? = nil) -> CGSize {
    host.sizeThatFits(
      in: CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    )
  }

  /// Sizes the view and puts its centre at `center` (transform-safe).
  func place(size: CGSize, center: CGPoint) {
    bounds = CGRect(origin: .zero, size: size)
    self.center = center
  }

  /// Android's elevation, as a shadow along a rounded rect of the view's bounds.
  func setShadow(cornerRadius: CGFloat, radius: CGFloat, opacity: Float, y: CGFloat) {
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = opacity
    layer.shadowRadius = radius
    layer.shadowOffset = CGSize(width: 0, height: y)
    layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
  }
}

/// Layers over the page, and what the settle, the fan and lives-here show of the takes.
@MainActor
enum ExpressSearchOverlays {
  /// A pass-through layer over the whole window, above the bar (and a results page presented
  /// before it was made).
  static func topLayer(over view: UIView) -> ExpressSearchOverlayLayer? {
    guard let window = view.window else { return nil }
    let layer = ExpressSearchOverlayLayer(frame: window.bounds)
    layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    window.addSubview(layer)
    return layer
  }

  /// A layer over the page but under the floating bar: just below `anchor` in its superview.
  static func underLayer(below anchor: UIView) -> ExpressSearchOverlayLayer? {
    guard let parent = anchor.superview else { return nil }
    let layer = ExpressSearchOverlayLayer(frame: parent.bounds)
    layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    parent.insertSubview(layer, belowSubview: anchor)
    return layer
  }

  /// A take with a picture or a video (`Comment.hasVisualMedia`).
  static func hasVisualMedia(_ take: ExpressComment) -> Bool {
    take.imageURL != nil || take.videoURL != nil
  }

  /// The faces of people active around the search: the button's avatars, then the fan takes'
  /// authors, without repeats.
  static func faces(of answer: ExpressSearchUGC) -> [URL] {
    var faces: [URL] = []
    for url in answer.buttonAvatars.compactMap(\.faceURL) + answer.fanTakes.compactMap(\.avatarURL)
    where !faces.contains(url) {
      faces.append(url)
    }
    return faces
  }

  /// The emoji people reacted to these takes with, most used first; the reference's if none
  /// (`Overlays.emojiOf`).
  static func emoji(of takes: [ExpressComment]) -> [String] {
    var totals: [String: Int] = [:]
    for take in takes {
      for reaction in take.reactions where !reaction.emoji.isEmpty {
        totals[reaction.emoji, default: 0] += max(1, reaction.count)
      }
    }
    var out = totals.keys.sorted { totals[$0, default: 0] > totals[$1, default: 0] }
    for fallback in ["🔥", "😂", "😍"] where out.count < 2 && !out.contains(fallback) {
      out.append(fallback)
    }
    return out
  }

  static func remove(_ view: UIView?) {
    view?.layer.removeAllAnimations()
    view?.removeFromSuperview()
  }
}

// MARK: - Take visuals

/// A round face on the raised-ink placeholder (Android's `Overlays.face` without the ring).
struct ExpressSearchFace: View {
  let url: URL?
  let size: CGFloat

  var body: some View {
    Circle()
      .fill(ExpressSearchStyle.inkRaised)
      .overlay {
        if let url {
          WebImageReader(url: url) { image in
            if let image {
              Image(uiImage: image).resizable().scaledToFill()
            } else {
              Color.clear
            }
          }
        }
      }
      .clipShape(Circle())
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

/// A take's picture, or its video's first frame, filling its frame; the ink frame stays when
/// neither loads (08 · media fails: keep the frame).
struct ExpressSearchTakeStill: View {
  let take: ExpressComment
  var maxPixels: CGFloat = 360

  var body: some View {
    ExpressSearchStyle.ink
      .overlay {
        if let url = take.imageURL {
          WebImageReader(url: url) { image in
            if let image {
              Image(uiImage: image).resizable().scaledToFill()
            } else {
              Color.clear
            }
          }
        } else if let video = take.videoURL {
          ExpressVideoFirstFrame(url: video, contentMode: .fill, maxPixels: maxPixels)
        }
      }
      .clipped()
      .accessibilityHidden(true)
  }
}

/// The reference's play triangle, "M7 4.5v15l12.5-7.5z" in a 24 box (`SearchStyle.PlayTriangle`).
struct ExpressSearchPlayTriangle: Shape {
  func path(in rect: CGRect) -> Path {
    let s = rect.width / 24
    var path = Path()
    path.move(to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 4.5 * s))
    path.addLine(to: CGPoint(x: rect.minX + 7 * s, y: rect.minY + 19.5 * s))
    path.addLine(to: CGPoint(x: rect.minX + 19.5 * s, y: rect.minY + 12 * s))
    path.closeSubpath()
    return path
  }
}

/// A 6a fly-in: a small rounded still with a 1.5 pt white ring (`Overlays.thumb`).
private struct ExpressSearchThumbParticle: View {
  let take: ExpressComment

  var body: some View {
    ExpressSearchTakeStill(take: take, maxPixels: 120)
      .clipShape(RoundedRectangle(cornerRadius: 4))
      .padding(1.5)
      .background(RoundedRectangle(cornerRadius: 5.5).fill(Color.white))
  }
}

/// A 6a fly-in: a face with a 1.5 pt white ring (`Overlays.face(…, ring: true)`).
private struct ExpressSearchFaceParticle: View {
  let url: URL?

  var body: some View {
    GeometryReader { proxy in
      ExpressSearchFace(url: url, size: proxy.size.width - 3)
        .padding(1.5)
        .background(Circle().fill(Color.white))
    }
  }
}

/// A 6a fly-in: an emoji on a white disc (`Overlays.emoji`).
private struct ExpressSearchEmojiParticle: View {
  let emoji: String
  let size: CGFloat

  var body: some View {
    Circle()
      .fill(Color.white)
      .overlay(Text(emoji).font(.system(size: size * 12 / 22)))
      .frame(width: size, height: size)
  }
}

// MARK: - What the pill draws in search mode

/// The pill's search state, set by `ExpressSearchButtonController` (statically, or frame by
/// frame while the settle, the fan or lives-here plays) and drawn by `ExpressSearchPillBar`.
@MainActor
final class ExpressSearchPillState: ObservableObject {
  /// What the pill is showing (Android's `Look`, less `NORMAL`, which is the ordinary pill).
  enum Look {
    /// The app's "add comment": the white tile and its "+".
    case add
    /// The plain icon before the fan: no badge, no number.
    case plain
    /// The icon and a number.
    case number
  }

  /// The pill's own coordinate space, for the tile's frame.
  nonisolated static let space = "expressSearchPill"

  @Published var look: Look = .add
  /// The icon tile filled wasabi with ink line work; otherwise the app's white tile.
  @Published var isLive = false
  @Published var showsCount = false
  @Published var countText = "0"
  @Published var showsDot = false
  @Published var width: CGFloat = ExpressSearchButtonController.baseWidth
  /// The number group's crossfade (a static number arriving).
  @Published var countGroupAlpha: Double = 1
  /// How much of the number group's width the bar gives it, 0–1: the icon slides aside as the
  /// number arrives instead of jumping.
  @Published var countReveal: CGFloat = 1
  @Published var countAlpha: Double = 1
  @Published var countOffset: CGSize = .zero
  @Published var dotAlpha: Double = 1
  @Published var dotScale: CGFloat = 1
  /// The icon's scale (squash, pop, gulp, bumps).
  @Published var bob: CGFloat = 1
  /// The whole bar's scale (lives-here's bump).
  @Published var barScale: CGFloat = 1
  @Published var homeAlpha: Double = 1
  /// Each change runs one glint pass over the icon.
  @Published var glintTick = 0
  /// VoiceOver: "Comments, N takes, M new".
  @Published var label = "Start the conversation"

  /// The icon's 48 pt target in `space`, for the overlays (not published: nothing redraws).
  var tileFrame: CGRect = .zero

  /// Everything the frames move, back at rest.
  func resetMotion() {
    countGroupAlpha = 1
    countReveal = 1
    countAlpha = 1
    countOffset = .zero
    dotAlpha = 1
    dotScale = 1
    bob = 1
    barScale = 1
    homeAlpha = 1
  }
}

/// The pill on a web search's results page (Android's search geometry in `Pill`): Home centred
/// 47 pt in, the divider at 95 pt, and the Comments icon with its number centred in the rest.
/// The icon and the number are one button.
struct ExpressSearchPillBar: View {
  @ObservedObject var state: ExpressSearchPillState
  var onHome: () -> Void
  var onComments: () -> Void

  private static let accent = Color(red: 0x57 / 255, green: 0x7D / 255, blue: 0xFF / 255)

  var body: some View {
    HStack(spacing: 0) {
      Button(action: onHome) {
        Image(systemName: "house.fill")
          .font(.system(size: 22, weight: .semibold))
          .foregroundColor(.white)
          .frame(width: 48, height: 48)
          .contentShape(Rectangle())
      }
      .opacity(state.homeAlpha)
      .accessibilityLabel("Home")

      Rectangle()
        .fill(Color.white.opacity(0.2))
        .frame(width: 1, height: 32)
        .padding(.leading, 24)

      Button(action: onComments) {
        group
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(Rectangle())
      }
      .accessibilityLabel(state.label)
    }
    .padding(.leading, 23)
    .frame(width: state.width, height: 60)
    .background(RoundedRectangle(cornerRadius: 20).fill(Color(white: 0.4, opacity: 0.8)))
    .scaleEffect(state.barScale)
    .coordinateSpace(.named(ExpressSearchPillState.space))
  }

  /// The icon and the number group; the group's end padding balances the 8 pt of air the
  /// icon's 48 pt target leaves left of the tile, so the visible icon + number is centred.
  private var group: some View {
    HStack(spacing: 0) {
      tile
      if state.showsCount {
        ExpressSearchRevealLayout(fraction: state.countReveal) {
          countGroup
        }
        // Clipped while it reveals; the number's shadow shows once it's all there.
        .mask {
          Rectangle()
            .padding(.vertical, -8)
            .padding(.horizontal, state.countReveal >= 1 ? -4 : 0)
        }
        .padding(.leading, -2)
        .opacity(state.countGroupAlpha)
        .transition(.opacity)
      }
    }
    .padding(.trailing, state.showsCount ? 8 : 0)
  }

  private var tile: some View {
    ZStack(alignment: .topTrailing) {
      RoundedRectangle(cornerRadius: 8)
        .fill(state.isLive ? ExpressSearchStyle.wasabi : Color.white)
        .frame(width: 32, height: 32)
        .overlay(
          Image(systemName: "play.rectangle.on.rectangle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(state.isLive ? ExpressSearchStyle.ink : Self.accent)
        )
        .overlay(
          ExpressSearchGlint(tick: state.glintTick)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        )
        .scaleEffect(state.bob)
      if state.look == .add {
        addBadge.offset(x: 8, y: -8)
      }
    }
    .frame(width: 48, height: 48)
    .onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named(ExpressSearchPillState.space))
    } action: { frame in
      state.tileFrame = frame
    }
  }

  /// The app's "+" (the ordinary pill's badge for no comments).
  private var addBadge: some View {
    Image(systemName: "plus")
      .font(.system(size: 9, weight: .bold))
      .foregroundColor(Self.accent)
      .frame(width: 16, height: 16)
      .background(Circle().fill(Color.white))
      .overlay(Circle().stroke(Color(white: 0x79 / 255), lineWidth: 1))
  }

  /// The number (Inter 700 14/20, −.01em, white, tabular, a soft shadow) and the unseen dot
  /// (8 pt wasabi with a 1.5 pt ink ring), 4 pt apart.
  private var countGroup: some View {
    HStack(spacing: 4) {
      Text(state.countText)
        .font(ExpressSearchStyle.inter(14, 700).monospacedDigit())
        .tracking(-0.14)
        .foregroundColor(.white)
        .shadow(color: .black.opacity(0.45), radius: 1.5, x: 0, y: 1)
        .lineLimit(1)
        .fixedSize()
        .frame(height: 20)
        .opacity(state.countAlpha)
        .offset(state.countOffset)
      if state.showsDot {
        Circle()
          .fill(ExpressSearchStyle.wasabi)
          .overlay(Circle().strokeBorder(ExpressSearchStyle.ink, lineWidth: 1.5))
          .frame(width: 8, height: 8)
          .scaleEffect(state.dotScale)
          .opacity(state.dotAlpha)
      }
    }
  }
}

/// Gives its content `fraction` of its own width, leading-aligned (the number group's reveal).
private struct ExpressSearchRevealLayout: Layout {
  var fraction: CGFloat

  var animatableData: CGFloat {
    get { fraction }
    set { fraction = newValue }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let child = subviews.first else { return .zero }
    let size = child.sizeThatFits(.unspecified)
    return CGSize(width: size.width * min(1, max(0, fraction)), height: size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for child in subviews {
      child.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }
  }
}

/// One soft glint over the icon per `tick`: a white sheen 14 × 44 at 10°, from 1.2 × 18 pt left
/// of the tile to 2.2 × 18 pt right, 700 ms ease-in-out. Outside the tile at rest.
private struct ExpressSearchGlint: View {
  let tick: Int

  var body: some View {
    Color.clear
      .overlay(alignment: .leading) {
        LinearGradient(
          colors: [Color.white.opacity(0), Color.white.opacity(0.75), Color.white.opacity(0)],
          startPoint: .leading,
          endPoint: .trailing
        )
        .frame(width: 14, height: 44)
        .rotationEffect(.degrees(10))
        .keyframeAnimator(initialValue: CGFloat(-1.2 * 18), trigger: tick) { content, x in
          content.offset(x: x)
        } keyframes: { _ in
          KeyframeTrack(\CGFloat.self) {
            MoveKeyframe(CGFloat(-1.2 * 18))
            LinearKeyframe(
              CGFloat(2.2 * 18),
              duration: 0.7,
              timingCurve: .bezier(
                startControlPoint: UnitPoint(x: 0.65, y: 0),
                endControlPoint: UnitPoint(x: 0.35, y: 1)
              )
            )
          }
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

// MARK: - The controller

/// The Comments button's search mode (Android's `SearchButtonController`). One per browser
/// (`BrowserViewController.expressSearchButton`); the pill model draws what it sets on
/// `ExpressCommentsPillModel.search`.
@MainActor
final class ExpressSearchButtonController: ExpressSearchButtonFeedback {
  /// An answer later than this after the first paint shows the final state, unanimated.
  static let paintWaitMs: Double = 3000
  /// No paint signal at all (a restored page, say): treat this long after entering as the paint.
  static let paintFallbackMs: Double = 3000
  /// Fewer takes than this is a small topic: quiet, never the fan.
  static let smallTopic = 3
  static let maxQueryChars = 200
  static let baseWidth: CGFloat = 190
  static let grownWidth: CGFloat = 222
  static let glintEverySeconds: Double = 5

  /// What the pill is showing; `normal` is the ordinary pill (not in search mode).
  enum Look {
    case normal, add, plain, number
  }

  /// What the button showed, to put back after a failed send.
  private struct LookState {
    var look: Look
    var count: Int
    var unseen: Int
    var wasabi: Bool
    var dot: Bool
    var glint: Bool
  }

  private weak var browser: BrowserViewController?
  let pill: ExpressSearchPillState
  private let tabWatcher = ExpressSearchTabWatcher()
  private weak var watchedTab: (any TabState)?

  // The search on screen.
  private(set) var query: String?
  private var result: ExpressSearchUGC?
  private var painted = false
  private var paintedAt: CFTimeInterval = 0
  private var decided = false
  private var fanStarted = false
  private var engagedReported = false
  private var paintFallbackTask: Task<Void, Never>?
  private var loadTask: Task<Void, Never>?

  // What the pill shows.
  private(set) var look: Look = .normal
  private var shownCount = 0
  private var shownNew = 0
  private var shownWasabi = false
  private var shownDot = false
  private var glintOn = false
  private var glintTask: Task<Void, Never>?

  private var fan: ExpressSearchFan?
  private var settle: ExpressSearchSettle?
  private var lives: ExpressSearchLivesHere?

  /// Conversations started here (search key → takes), shown until the server answers exact.
  private var started: [String: Int] = [:]
  private var conversationQuery: String?
  private var beforeLives: LookState?

  /// The results page while it's open (`BVC+ExpressSearchButton.swift`).
  weak var results: UIViewController?

  init(browser: BrowserViewController) {
    self.browser = browser
    pill = browser.expressCommentsPillModel.search
    tabWatcher.onPaint = { [weak self] tab in
      MainActor.assumeIsolated { self?.tabMayHavePainted(tab) }
    }
  }

  // MARK: From the browser

  /// Search mode is on: the pill must not put the page's own count on the button.
  var isActive: Bool { query != nil }

  /// The selected tab or its URL changed (`updateExpressCommentsPill`). `query`: the web
  /// search on screen (`expressSearchQuery(for:)`), nil off a results page. `painted`: the page
  /// is already on screen (not loading), so nothing waits for a paint.
  func urlChanged(query newQuery: String?, tab: (any TabState)?, painted isPainted: Bool) {
    guard let newQuery else {
      watch(nil)
      leaveSearch()
      return
    }
    watch(tab)
    if let query, ExpressSearchClient.key(query) == ExpressSearchClient.key(newQuery) {
      // The same search (another results tab, a same-document update): nothing replays.
      return
    }
    enterSearch(newQuery)
    if isPainted { onPaint() }
  }

  /// The pill went away while on a search (editing the address, landscape): what's moving jumps
  /// to where it would have ended, so nothing floats over the page without its button.
  func pillDidHide() {
    guard isActive else { return }
    if let fan {
      fan.cancel()
      self.fan = nil
      if let result {
        showNumber(
          result.total,
          unseen: result.newSinceLastVisit,
          wasabi: true,
          dot: result.newSinceLastVisit > 0,
          glint: true
        )
      }
    }
    settle?.finish()
  }

  /// The Comments button was tapped (`expressPillDidTapComments`). Returns whether it opened the
  /// search results.
  func handleTap() -> Bool {
    guard let query, let browser else { return false }
    if !ExpressSearchClient.isEnabled {
      // Switched off since this search opened: the page's own comments, as anywhere else.
      switchOff()
      return false
    }
    if fanStarted && !engagedReported {
      engagedReported = true
      ExpressSearchClient.shared.reportEngaged()
    }
    let cutFan = fan
    if let fan {
      fan.cutForOpen()
      self.fan = nil
      // The fan's hand-over never comes: show where it would have settled, minus the dot.
      if let result { showNumber(result.total, unseen: 0, wasabi: true, dot: false, glint: true) }
    }
    settle?.finish()
    if look == .number && shownDot {
      // The dot is "takes you haven't seen yet": opening the results sees them.
      showNumber(shownCount, unseen: 0, wasabi: shownWasabi, dot: false, glint: glintOn)
    }
    var answer = result
    if started[ExpressSearchClient.key(query)] != nil {
      // A conversation started here: ask again, it may be the post's page by now.
      ExpressSearchClient.shared.invalidate(query)
      answer = nil
    }
    results = browser.presentExpressSearchResults(query: query, answer: answer) {
      // The cards fly up over the opening page.
      cutFan?.raiseAboveResults()
    }
    return true
  }

  /// AI search is switched off (the server said so, or found off on a tap): the button becomes
  /// the page's own comments with its own count.
  func switchOff() {
    guard isActive else { return }
    leaveSearch()
    browser?.expressSearchRefreshPill()
  }

  // MARK: Geometry for the overlays and the page

  var pillView: UIView? {
    guard let view = browser?.expressCommentsPill.view, view.window != nil else { return nil }
    return view
  }

  /// The icon's centre in `target`'s coordinates.
  func tileCenter(in target: UIView) -> CGPoint? {
    guard let pillView else { return nil }
    let frame = pill.tileFrame
    let local =
      frame.isEmpty
      ? CGPoint(x: pillView.bounds.maxX - 47, y: pillView.bounds.midY)
      : CGPoint(x: frame.midX, y: frame.midY)
    return pillView.convert(local, to: target)
  }

  /// The icon's centre in window coordinates: where the results page opens from and closes to.
  func tileCenterInWindow() -> CGPoint? {
    guard let pillView, let window = pillView.window else { return nil }
    return tileCenter(in: window)
  }

  /// The bar's frame in `target`'s coordinates.
  func barFrame(in target: UIView) -> CGRect? {
    guard let pillView else { return nil }
    return pillView.convert(pillView.bounds, to: target)
  }

  /// Whether the pill is on screen to be animated: shown, at least half on screen, and nothing
  /// (the results page, a sheet) over the browser.
  var isPillOnScreen: Bool {
    guard let browser, browser.expressCommentsPillModel.isVisible, browser.presentedViewController == nil,
      let pillView, let window = pillView.window, !pillView.isHidden, pillView.alpha > 0.01
    else { return false }
    let frame = pillView.convert(pillView.bounds, to: window)
    return frame.intersection(window.bounds).height > frame.height / 2
  }

  private var isResultsOpen: Bool {
    guard let results else { return false }
    return results.presentingViewController != nil && !results.isBeingDismissed
  }

  // MARK: ExpressSearchButtonFeedback

  func conversationSending(query: String, take: ExpressSearchSentTake) {
    conversationQuery = query
    started[ExpressSearchClient.key(query)] = 1
    beforeLives = snapshot()
    stopAnimations()
    lives?.cancel()
    lives = nil
    // 07 §2: the page closes back into the button as the take lifts off.
    browser?.expressSearchCloseResults(animated: true, completion: nil)
    let lives = ExpressSearchLivesHere(button: self, take: take)
    self.lives = lives
    lives.start()
  }

  func conversationPosted(query: String, postID: String) {
    // The button keeps its static count; the next answer for the search may be the post's.
    ExpressSearchClient.shared.invalidate(query)
  }

  func conversationFailed(query: String, retry: @escaping () -> Void) {
    let key = ExpressSearchClient.key(query)
    started[key] = nil
    lives?.cancel()
    lives = nil
    if !ExpressSearchClient.isEnabled {
      // Switched off on the server mid-post: Retry would only fail again.
      browser?.expressSearchToast("Couldn't post your reaction")
      switchOff()
      return
    }
    // The button goes back to what it showed before the send.
    if let before = beforeLives, isCurrentQuery(query) { restore(before) }
    guard let browser else { return }
    let barTop =
      browser.expressCommentsPillModel.isVisible ? barFrame(in: browser.view)?.minY : nil
    ExpressSearchFailureBanner.show(in: browser.view, barTop: barTop) { [weak self] in
      if let self {
        self.started[key] = 1
        if self.isCurrentQuery(query) {
          self.showNumber(1, unseen: 0, wasabi: true, dot: false, glint: false)
        }
      }
      retry()
    }
  }

  // MARK: Lives-here's hooks

  /// Lives-here reached the button: it now shows "1" with the dot (the frames bring them in).
  func livesHereLanded() {
    stopAnimations()
    look = .number
    shownCount = 1
    shownNew = 1
    shownWasabi = true
    shownDot = true
    pill.look = .number
    pill.isLive = true
    applyDescription()
  }

  func livesHereDone(_ done: ExpressSearchLivesHere) {
    if lives === done { lives = nil }
  }

  // MARK: The settle's and the fan's hooks

  /// The settle has taken the pill: 6a's final number and dot are what it shows.
  fileprivate func settleBegan(total: Int, unseen: Int) {
    glintTask?.cancel()
    look = .number
    shownCount = total
    shownNew = unseen
    shownWasabi = true
    shownDot = unseen > 0
    pill.look = .number
    pill.isLive = true
    applyDescription()
  }

  fileprivate func settleEnded(_ ended: ExpressSearchSettle) {
    if settle === ended { settle = nil }
  }

  /// Widens the bar to its number width; used by lives-here.
  func growBar(ms: Double) {
    withAnimation(ExpressSearchMotion.easeOut(ms)) {
      pill.width = Self.grownWidth
    }
  }

  /// A soft glint over the icon after `delayMs` and every 5 s after; skipped while the bar is
  /// hidden or covered, the beat kept.
  func startGlint(afterMs delayMs: Double = 0) {
    glintOn = true
    glintTask?.cancel()
    glintTask = nil
    guard ExpressSearchMotion.isOn else { return }
    glintTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(max(0, delayMs) * 1_000_000))
      while !Task.isCancelled {
        guard let self, self.glintOn else { return }
        if self.isPillOnScreen { self.pill.glintTick &+= 1 }
        try? await Task.sleep(nanoseconds: UInt64(Self.glintEverySeconds * 1_000_000_000))
      }
    }
  }

  // MARK: The search's state

  private func isCurrentQuery(_ other: String?) -> Bool {
    guard let other, let query else { return false }
    return ExpressSearchClient.key(other) == ExpressSearchClient.key(query)
  }

  private func enterSearch(_ newQuery: String) {
    stopAnimations()
    ExpressSearchFailureBanner.hide()
    // Lives-here belongs to the search it was sent from (Android lets it run on).
    lives?.cancel()
    lives = nil
    loadTask?.cancel()
    query = newQuery
    result = nil
    painted = false
    decided = false
    fanStarted = false
    engagedReported = false
    paintFallbackTask?.cancel()
    paintFallbackTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(Self.paintFallbackMs * 1_000_000))
      guard !Task.isCancelled else { return }
      self?.onPaint()
    }
    pill.resetMotion()
    pill.width = Self.baseWidth
    // Until the answer is in (and if it never comes) the button is "add comment".
    showAdd()
    loadTask = Task { [weak self] in
      let loaded = await ExpressSearchClient.shared.load(newQuery)
      guard !Task.isCancelled, let self, self.isCurrentQuery(newQuery) else { return }
      switch loaded {
      case .loaded(let answer):
        self.result = answer
        self.maybeDecide()
      case .failed:
        // Stays "add comment"; a tap opens the page, which retries.
        break
      case .disabled:
        self.switchOff()
      }
    }
  }

  private func leaveSearch() {
    guard isActive else { return }
    stopAnimations()
    ExpressSearchFailureBanner.hide()
    lives?.cancel()
    lives = nil
    paintFallbackTask?.cancel()
    paintFallbackTask = nil
    loadTask?.cancel()
    loadTask = nil
    query = nil
    result = nil
    pill.showsCount = false
    pill.showsDot = false
    pill.isLive = false
    pill.look = .add
    pill.resetMotion()
    look = .normal
    // The ordinary pill, "add comment" until the fetch for the page reports its count.
    browser?.expressCommentsPillModel.endSearch()
  }

  private func onPaint() {
    guard isActive, !painted else { return }
    painted = true
    paintedAt = CACurrentMediaTime()
    paintFallbackTask?.cancel()
    paintFallbackTask = nil
    maybeDecide()
  }

  /// A paint signal from the selected tab: its top colour sampled (the page has drawn), or its
  /// load finished. Only for this search's page.
  private func tabMayHavePainted(_ tab: any TabState) {
    guard let query, !painted, let browser, tab === browser.tabManager.selectedTab,
      let pageQuery = browser.expressSearchQuery(for: tab.lastCommittedURL),
      ExpressSearchClient.key(pageQuery) == ExpressSearchClient.key(query)
    else { return }
    onPaint()
  }

  private func watch(_ tab: (any TabState)?) {
    if let watchedTab, watchedTab !== tab {
      watchedTab.removeObserver(tabWatcher)
    }
    guard watchedTab !== tab else { return }
    watchedTab = tab
    tab?.addObserver(tabWatcher)
  }

  /// Paint and answer both in: animate, or show the final state if the answer came late.
  private func maybeDecide() {
    guard !decided, let result, painted else { return }
    decided = true
    let late = sincePaintMs() > Self.paintWaitMs
    apply(result, animate: !late && ExpressSearchMotion.isOn && isPillOnScreen)
  }

  private func sincePaintMs() -> Double {
    (CACurrentMediaTime() - paintedAt) * 1000
  }

  private func apply(_ r: ExpressSearchUGC, animate: Bool) {
    let key = ExpressSearchClient.key(r.query.isEmpty ? (query ?? "") : r.query)
    let queryKey = query.map(ExpressSearchClient.key)
    if let started = started[key] ?? queryKey.flatMap({ self.started[$0] }) {
      if r.searchCase == .exact && r.total >= started {
        self.started[key] = nil
        if let queryKey { self.started[queryKey] = nil }
      } else {
        // A small new conversation: its count, static.
        showNumber(started, unseen: 0, wasabi: true, dot: false, glint: false)
        return
      }
    }
    switch r.searchCase {
    case .none:
      showAdd()
      return
    case .partial:
      if r.total > 0 {
        showNumber(r.total, unseen: 0, wasabi: false, dot: false, glint: false)
      } else {
        showAdd()
      }
      return
    case .exact, .compiled:
      break
    }
    guard r.total > 0 else {
      showAdd()
      return
    }
    let small = r.total < Self.smallTopic
    let hasNew = r.newSinceLastVisit > 0
    if small || !hasNew {
      // Quiet: static icon and number, no dot, no glint.
      showNumber(r.total, unseen: 0, wasabi: true, dot: false, glint: false)
      return
    }
    if !animate {
      // Late or reduced motion: the final number and the dot, nothing moving.
      showNumber(r.total, unseen: r.newSinceLastVisit, wasabi: true, dot: true, glint: false)
      return
    }
    if r.firstSearchEngagements < 2 && r.fanTakes.count >= 3 {
      playFan(r)
    } else {
      // The reference's 6a goes live 300 ms after R (the results shown + 800 ms).
      playSettle(r, from: r.lastSeenTotal, delayMs: max(0, 800 - sincePaintMs()) + 300)
    }
  }

  private func playFan(_ r: ExpressSearchUGC) {
    fanStarted = true
    showPlain()
    let fan = ExpressSearchFan(button: self, answer: r)
    fan.listener = ExpressSearchFan.Listener(
      onOpenTapped: { [weak self] in
        self?.browser?.expressPillDidTapComments()
      },
      onLive: { [weak self] in
        // The cards are gulped: settle into 6a, counting from 0.
        self?.playSettle(r, from: 0, delayMs: 0)
      },
      onDone: { [weak self, weak fan] in
        guard let self, let fan, self.fan === fan else { return }
        self.fan = nil
      }
    )
    self.fan = fan
    if !fan.start(sinceShownMs: sincePaintMs()) {
      self.fan = nil
      showNumber(r.total, unseen: r.newSinceLastVisit, wasabi: true, dot: true, glint: true)
    }
  }

  private func playSettle(_ r: ExpressSearchUGC, from: Int, delayMs: Double) {
    guard ExpressSearchMotion.isOn, pillView != nil else {
      showNumber(r.total, unseen: r.newSinceLastVisit, wasabi: true, dot: true, glint: false)
      return
    }
    settle?.cancel()
    let settle = ExpressSearchSettle(
      button: self,
      answer: r,
      from: from,
      unseen: max(0, r.newSinceLastVisit)
    )
    self.settle = settle
    settle.start(delayMs: delayMs)
  }

  private func stopAnimations() {
    fan?.cancel()
    fan = nil
    settle?.cancel()
    settle = nil
    stopGlint()
    pill.bob = 1
    pill.homeAlpha = 1
  }

  // MARK: What the pill shows

  /// The app's "add comment" state, in the search geometry (190 pt).
  private func showAdd() {
    stopGlint()
    look = .add
    shownCount = 0
    shownDot = false
    shownWasabi = false
    pill.look = .add
    pill.showsCount = false
    pill.showsDot = false
    pill.isLive = false
    pill.label = "Start the conversation"
    animateWidth(to: Self.baseWidth, ms: ExpressSearchMotion.reducedMs)
  }

  /// The plain icon before the fan: no badge, no number.
  private func showPlain() {
    stopGlint()
    look = .plain
    pill.look = .plain
    pill.showsCount = false
    pill.showsDot = false
    pill.isLive = false
    pill.label = "Comments"
    animateWidth(to: Self.baseWidth, ms: ExpressSearchMotion.reducedMs)
  }

  /// The icon and `count`: wasabi-filled when `wasabi` (a hit), with the unseen dot and the 5 s
  /// glint when asked. Static: no count-up; a number arriving crossfades in (200 ms).
  private func showNumber(_ count: Int, unseen: Int, wasabi: Bool, dot: Bool, glint: Bool) {
    look = .number
    shownCount = count
    shownNew = dot ? unseen : 0
    shownWasabi = wasabi
    shownDot = dot
    pill.look = .number
    pill.isLive = wasabi
    pill.countText = ExpressSearchMotion.count(count)
    pill.countAlpha = 1
    pill.countOffset = .zero
    pill.showsDot = dot
    pill.dotScale = 1
    pill.dotAlpha = 1
    pill.countReveal = 1
    pill.countGroupAlpha = 1
    if pill.showsCount {
      pill.showsCount = true
    } else {
      withAnimation(.easeInOut(duration: ExpressSearchMotion.reducedMs / 1000)) {
        pill.showsCount = true
      }
    }
    animateWidth(to: Self.grownWidth, ms: ExpressSearchMotion.reducedMs)
    applyDescription()
    if glint {
      startGlint()
    } else {
      stopGlint()
    }
  }

  private func applyDescription() {
    let takes = ExpressSearchMotion.count(shownCount)
    pill.label =
      shownDot && shownNew > 0
      ? "Comments, \(takes) takes, \(ExpressSearchMotion.count(shownNew)) new"
      : "Comments, \(takes) takes"
  }

  private func animateWidth(to target: CGFloat, ms: Double) {
    guard ExpressSearchMotion.isOn, abs(pill.width - target) >= 0.5, isPillOnScreen else {
      pill.width = target
      return
    }
    withAnimation(ExpressSearchMotion.easeOut(ms)) {
      pill.width = target
    }
  }

  private func stopGlint() {
    glintOn = false
    glintTask?.cancel()
    glintTask = nil
  }

  private func snapshot() -> LookState {
    LookState(
      look: look,
      count: shownCount,
      unseen: shownNew,
      wasabi: shownWasabi,
      dot: shownDot,
      glint: glintOn
    )
  }

  private func restore(_ state: LookState) {
    pill.bob = 1
    pill.barScale = 1
    switch state.look {
    case .number:
      showNumber(state.count, unseen: state.unseen, wasabi: state.wasabi, dot: state.dot, glint: state.glint)
    case .plain:
      showPlain()
    case .add:
      showAdd()
    case .normal:
      break
    }
  }
}

/// Paint signals from the selected search tab, passed on to the controller. Tabs hold their
/// observers weakly; the controller keeps it.
private final class ExpressSearchTabWatcher: NSObject, TabObserver {
  var onPaint: ((any TabState) -> Void)?

  func tabDidChangeSampledPageTopColor(_ tab: some TabState) {
    onPaint?(tab)
  }

  func tabDidFinishNavigation(_ tab: some TabState) {
    onPaint?(tab)
  }

  func tabDidStopLoading(_ tab: some TabState) {
    onPaint?(tab)
  }
}

// MARK: - 6a · the settle

/// The reference's 6a (Android's `SearchButtonController.Settle`): from "live" the bar widens
/// 190 → 222 over 900 ms while the number fades in from 8 pt right; the number counts from
/// `from` to the total between 300 and 1390 ms; six real takes, faces and emoji fly in from the
/// screen edges (one every 150 ms, 560 ms each, arcing up 34 pt and shrinking), each bumping the
/// icon (8%, the last 15% with a haptic tick); the glint starts when the last has landed and
/// repeats every 5 s.
@MainActor
final class ExpressSearchSettle {
  private static let liveToCountMs: Double = 300
  private static let countMs: Double = 1090
  private static let growMs: Double = 900
  private static let flyFirstMs: Double = 80
  private static let flyEveryMs: Double = 150
  private static let flyMs: Double = 560
  /// The reference's heights above the button for its six: thumb, emoji, face, thumb, emoji,
  /// face, on alternating edges.
  private static let rise: [CGFloat] = [157, 197, 77, 107, 217, 47]

  private weak var button: ExpressSearchButtonController?
  private let pill: ExpressSearchPillState
  private let answer: ExpressSearchUGC
  private let from: Int
  private let unseen: Int
  private let startWidth: CGFloat
  private var layer: ExpressSearchOverlayLayer?
  private var particles: [UIView] = []
  private var starts: [CGPoint] = []
  private var ticker: ExpressSearchTicker?
  private var hapticDone = false
  private var bumping = false
  private var shownValue = -1

  fileprivate init(button: ExpressSearchButtonController, answer: ExpressSearchUGC, from: Int, unseen: Int) {
    self.button = button
    pill = button.pill
    self.answer = answer
    self.from = max(0, min(from, answer.total))
    self.unseen = unseen
    startWidth = button.pill.width
  }

  fileprivate func start(delayMs: Double) {
    button?.settleBegan(total: answer.total, unseen: unseen)
    pill.countText = ExpressSearchMotion.count(from)
    pill.countAlpha = 0
    pill.countOffset = CGSize(width: 8, height: 0)
    pill.showsDot = unseen > 0
    pill.dotAlpha = 0
    pill.dotScale = 1
    pill.countGroupAlpha = 1
    pill.countReveal = 0
    pill.showsCount = true
    if let pillView = button?.pillView {
      layer = ExpressSearchOverlays.topLayer(over: pillView)
      layer?.accessibilityElementsHidden = true
      buildParticles()
    }
    let total = Self.flyFirstMs + 5 * Self.flyEveryMs + Self.flyMs + 260
    let ticker = ExpressSearchTicker { [weak self] t in
      self?.frame(t, total: total)
    }
    self.ticker = ticker
    ticker.start(afterMs: delayMs)
  }

  private func buildParticles() {
    guard let layer, let button, let center = button.tileCenter(in: layer) else { return }
    let width = layer.bounds.width
    let edge: CGFloat = 14
    var media = answer.fanTakes.filter(ExpressSearchOverlays.hasVisualMedia)
    for take in answer.streamTakes where media.count < 2 {
      if ExpressSearchOverlays.hasVisualMedia(take) && !media.contains(where: { $0.id == take.id }) {
        media.append(take)
      }
    }
    let faces = ExpressSearchOverlays.faces(of: answer)
    let emoji = ExpressSearchOverlays.emoji(of: answer.fanTakes.isEmpty ? answer.streamTakes : answer.fanTakes)
    for i in 0..<6 {
      let kind = i % 3  // 0 thumb, 1 emoji, 2 face
      let particle: ExpressSearchHostedView
      let size: CGSize
      let corner: CGFloat
      if kind == 0 && i / 3 < media.count {
        particle = ExpressSearchHostedView(ExpressSearchThumbParticle(take: media[i / 3]))
        size = CGSize(width: 18, height: 24)
        corner = 5.5
      } else if kind == 2 && i / 3 < faces.count {
        particle = ExpressSearchHostedView(ExpressSearchFaceParticle(url: faces[i / 3]))
        size = CGSize(width: 20, height: 20)
        corner = 10
      } else {
        particle = ExpressSearchHostedView(
          ExpressSearchEmojiParticle(emoji: emoji[i % emoji.count], size: 22)
        )
        size = CGSize(width: 22, height: 22)
        corner = 11
      }
      let left = i % 2 == 0
      let start = CGPoint(x: left ? -edge : width + edge, y: center.y - Self.rise[i])
      particle.place(size: size, center: start)
      particle.setShadow(cornerRadius: corner, radius: 2, opacity: 0.22, y: 1)
      particle.alpha = 0
      layer.addSubview(particle)
      particles.append(particle)
      starts.append(start)
    }
  }

  private func frame(_ t: Double, total: Double) {
    typealias M = ExpressSearchMotion
    // Grow and number.
    let sh = M.io(t / Self.growMs)
    pill.width = startWidth + (ExpressSearchButtonController.grownWidth - startWidth) * CGFloat(sh)
    pill.countReveal = CGFloat(sh)
    pill.countAlpha = M.cl(sh * 1.5)
    pill.dotAlpha = M.cl(sh * 1.5)
    pill.countOffset = CGSize(width: CGFloat(8 * (1 - sh)), height: 0)
    let c = M.eo((t - Self.liveToCountMs) / Self.countMs)
    let value = Int((Double(from) + Double(answer.total - from) * c).rounded())
    if value != shownValue {
      shownValue = value
      pill.countText = M.count(value)
    }
    // Fly-ins.
    var bump = 0.0
    if let layer, let center = button?.tileCenter(in: layer) {
      for (i, view) in particles.enumerated() {
        let st = Self.flyFirstMs + Double(i) * Self.flyEveryMs
        let p = M.cl((t - st) / Self.flyMs)
        let since = t - (st + Self.flyMs)
        let big = i == particles.count - 1
        let bumpMs = big ? 260.0 : 180.0
        if since > 0 && since < bumpMs {
          bump = max(bump, (big ? 0.15 : 0.08) * (1 - since / bumpMs))
        }
        if big && since >= 0 && !hapticDone {
          hapticDone = true
          UISelectionFeedbackGenerator().selectionChanged()
        }
        if p <= 0 || p >= 1 {
          view.alpha = 0
          continue
        }
        let s = starts[i]
        let x = Double(s.x) + Double(center.x - s.x) * M.eo(p)
        let y = Double(s.y) + Double(center.y - s.y) * M.io(p) - 34 * sin(Double.pi * p)
        let scale = CGFloat(1 - 0.65 * M.io(p))
        view.center = CGPoint(x: x, y: y)
        view.transform = CGAffineTransform(scaleX: scale, y: scale)
        view.alpha = CGFloat(M.cl(p * 6) * (1 - M.cl((p - 0.86) / 0.14)))
      }
    }
    // Only the arrivals move the icon; between them it rests (and the fan's gulp, which
    // overlaps the settle's start, keeps its own scale).
    if bump > 0 {
      pill.bob = CGFloat(1 + bump)
      bumping = true
    } else if bumping {
      pill.bob = 1
      bumping = false
    }
    if t >= total { finish() }
  }

  /// Jumps to the end: final number, glint running.
  func finish() {
    ticker?.stop()
    ticker = nil
    removeLayer()
    pill.bob = 1
    pill.width = ExpressSearchButtonController.grownWidth
    pill.countReveal = 1
    pill.countAlpha = 1
    pill.dotAlpha = 1
    pill.countOffset = .zero
    pill.countText = ExpressSearchMotion.count(answer.total)
    button?.settleEnded(self)
    button?.startGlint()
  }

  func cancel() {
    ticker?.stop()
    ticker = nil
    removeLayer()
    pill.bob = 1
    pill.countReveal = 1
    pill.countAlpha = 1
    pill.dotAlpha = 1
    pill.countOffset = .zero
  }

  private func removeLayer() {
    ExpressSearchOverlays.remove(layer)
    layer = nil
    particles.removeAll()
    starts.removeAll()
  }
}
