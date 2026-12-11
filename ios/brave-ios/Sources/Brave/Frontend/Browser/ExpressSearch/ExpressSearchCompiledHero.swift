// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Combine
import ExpressCore
import SwiftUI
import UIKit

/// Case 1, takes compiled from several posts (Android's `CompiledHero`; spec/03, reference
/// "Search Answer Phone v2"). On the ink: the wasabi "UGC RESULTS" eyebrow, the quoted search with
/// the "Play all N" pill ("Watch" for one take) counting up, and the media row (320 tall, 288 when
/// the title takes two lines): a 9:16 lead playing muted with its face, handle, caption and
/// progress, and beside it 1–2 tiles (the last "+N" when there are more than 3); one take sits
/// alone over a blurred copy of itself. Arriving, the lead flicks through the takes' stills (3+
/// takes), the tiles drop in, the count runs up, and a wasabi ring settles the lead, which then
/// plays. The lead, a tile or the pill open the stream of compiled takes at that take.
@MainActor
final class ExpressSearchCompiledModel: ObservableObject, ExpressSearchResultsCase {
  // Timeline in ms (Search Answer Phone v2): the flick runs R0–R1 every STEP; 1–2 takes settle
  // at 800.
  static let r0: Double = 250
  static let r1Many: Double = 1350
  static let r1Few: Double = 800
  static let step: Double = 150
  static let sheetAt: Double = 1800

  private(set) weak var page: ExpressSearchResultsModel?
  let answer: ExpressSearchUGC
  let query: String
  let takes: [ExpressComment]
  /// At least as many as the takes shown.
  let total: Int
  /// How many takes preview (1–3) and so the layout.
  let previews: Int
  let isSingle: Bool
  let r1: Double
  /// The first take with a picture or video (else the first).
  let leadIndex: Int
  /// Up to 8 visual takes the lead flicks through.
  let flickTakes: [ExpressComment]
  /// The takes beside the lead, in order.
  let tileIndices: [Int]
  /// The lead's muted, looping video, if it's a video take.
  let lead: ExpressSearchLeadPlayer?
  /// Read once, as Android reads it when building: reduced motion shows the settled hero.
  let motion = ExpressSearchPageMotion.isOn

  @Published private(set) var arrivedAt: Date?
  /// The arrival's clock is running.
  @Published private(set) var isAnimating = false

  private(set) var isStreamOpen = false
  private var released = false
  private var tasks: [Task<Void, Never>] = []
  private var watching: AnyCancellable?

  init(page: ExpressSearchResultsModel, answer: ExpressSearchUGC) {
    self.page = page
    self.answer = answer
    self.query = page.query
    let takes = answer.compiledTakes
    self.takes = takes
    total = max(answer.total, takes.count)
    previews = min(3, takes.count)
    isSingle = total <= 1
    r1 = previews >= 3 ? Self.r1Many : Self.r1Few
    let leadIndex = takes.firstIndex { !$0.searchPageIsText } ?? 0
    self.leadIndex = leadIndex
    flickTakes = Array(takes.filter { !$0.searchPageIsText }.prefix(8))
    tileIndices = Self.tileIndices(takes: takes, leadIndex: leadIndex)
    if takes.indices.contains(leadIndex), let video = takes[leadIndex].videoURL {
      lead = ExpressSearchLeadPlayer(url: video)
    } else {
      lead = nil
    }
    // Nothing plays while the stream covers the page or the page is out of sight.
    watching = page.$isCovered.combineLatest(page.$isVisible)
      .sink { [weak self] covered, visible in
        MainActor.assumeIsolated { self?.updateLead(covered: covered, visible: visible) }
      }
  }

  /// The tiles beside the lead: with 3+ takes a text take over a picture or video when the takes
  /// have both (the text tile is the only easily read text in the hero), else the next two in
  /// order; with 2 takes the other one, filling the column.
  private static func tileIndices(takes: [ExpressComment], leadIndex: Int) -> [Int] {
    let rest = takes.indices.filter { $0 != leadIndex }
    guard !rest.isEmpty else { return [] }
    if min(3, takes.count) == 2 { return [rest[0]] }
    let text = rest.first { takes[$0].searchPageIsText }
    let visual = rest.first { !takes[$0].searchPageIsText }
    if let text, let visual { return [text, visual] }
    return Array(rest.prefix(2))
  }

  var end: Double { r1 + 900 }

  /// Milliseconds into the arrival at `date`: 0 before it, the end once settled.
  func elapsed(at date: Date) -> Double {
    guard motion else { return end }
    guard let arrivedAt else { return 0 }
    return min(end, max(0, date.timeIntervalSince(arrivedAt) * 1000))
  }

  // MARK: ExpressSearchResultsCase

  func arrive() {
    guard !released, arrivedAt == nil, !isAnimating else { return }
    lead?.prepare()
    guard motion else {
      // Reduced motion: the final state at once; the lead plays; the sheet crossfades in.
      arrivedAt = Date()
      playLeadIfSettled()
      page?.sheetArrive(after: ExpressSearchPageMotion.reduced)
      return
    }
    loadFlickStills()
    page?.sheetArrive(after: Self.sheetAt / 1000)
    arrivedAt = Date()
    isAnimating = true
    tasks.append(
      Task { [weak self, r1] in
        try? await Task.sleep(nanoseconds: UInt64(r1 * 1_000_000))
        guard !Task.isCancelled else { return }
        self?.playLeadIfSettled()
      }
    )
    tasks.append(
      Task { [weak self, end] in
        try? await Task.sleep(nanoseconds: UInt64((end + 50) * 1_000_000))
        guard !Task.isCancelled else { return }
        self?.isAnimating = false
      }
    )
  }

  func release() {
    released = true
    tasks.forEach { $0.cancel() }
    tasks = []
    watching = nil
    isAnimating = false
    lead?.release()
  }

  // MARK: Lead

  /// The lead plays once it has settled and nothing covers it.
  private func playLeadIfSettled() {
    guard !released, !isStreamOpen, let arrivedAt else { return }
    let settled = !motion || Date().timeIntervalSince(arrivedAt) * 1000 >= r1 - 20
    if settled { lead?.play() }
  }

  private func updateLead(covered: Bool, visible: Bool) {
    lead?.canPlay = visible && !covered && !isStreamOpen
  }

  // MARK: Stream

  /// The compiled takes' stream at `index`: "#Topic", else the quoted search, as its title.
  func openStream(at index: Int) {
    guard let page, !page.isClosing, !takes.isEmpty, !isStreamOpen else { return }
    let hashtag = ExpressSearchPageFormat.hashtagTitle(answer.topicHashtag)
    let title = hashtag.isEmpty ? ExpressSearchStyle.quoted(query) : hashtag
    let at = max(0, min(index, takes.count - 1))
    let takes = answer.compiledTakes
    let opened = page.present { host, presenter in
      host.expressSearchOpenTakes(takes, title: title, at: at, from: presenter) { [weak self] _, _ in
        self?.streamClosed()
      }
    }
    if opened {
      isStreamOpen = true
      lead?.canPlay = false
    }
  }

  private func streamClosed() {
    isStreamOpen = false
    if let page { updateLead(covered: page.isCovered, visible: page.isVisible) }
    // Opened before the lead settled: its video starts now.
    playLeadIfSettled()
  }

  // MARK: Flick stills

  private func loadFlickStills() {
    guard previews >= 3, flickTakes.count >= 2 else { return }
    for take in flickTakes {
      Task { _ = await ExpressSearchPageStills.load(take) }
    }
  }
}

// MARK: - View

struct ExpressSearchCompiledHero: View {
  @ObservedObject var model: ExpressSearchCompiledModel
  let width: CGFloat

  @State private var titleLines = 1

  var body: some View {
    TimelineView(.animation(minimumInterval: nil, paused: !model.isAnimating)) { context in
      let e = model.elapsed(at: model.isAnimating ? context.date : Date())
      VStack(alignment: .leading, spacing: 0) {
        header(e)
        if model.previews > 0 {
          row(e)
            .padding(.top, 16)
        }
      }
      .padding(EdgeInsets(top: 18, leading: 12, bottom: 40, trailing: 12))
      .frame(width: width, alignment: .leading)
      .background(ExpressSearchStyle.ink)
    }
  }

  // MARK: Header

  private func header(_ e: Double) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      ExpressSearchPageEyebrow(
        text: model.isSingle ? "UGC result" : "UGC results",
        color: ExpressSearchStyle.wasabi
      )
      HStack(alignment: .center, spacing: 12) {
        ExpressSearchPageTitle(text: ExpressSearchStyle.quoted(model.query), isHeading: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            titleLines = height > ExpressSearchPageTitleLayout.lineHeight * 1.5 ? 2 : 1
          }
        pill(e)
      }
      .padding(.top, 9)
    }
    .padding(.horizontal, 6)
  }

  private func pill(_ e: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    let label: String
    let bump: Double
    if model.isSingle {
      label = "Watch"
      bump = 1
    } else {
      let shown = Int((Double(model.total) * m.eo((e - ExpressSearchCompiledModel.r0) / (model.r1 - ExpressSearchCompiledModel.r0))).rounded())
      label = "Play all \(ExpressSearchPageFormat.count(shown))"
      bump = 1 + 0.08 * sin(.pi * m.cl((e - model.r1) / 300))
    }
    return ExpressSearchPagePill(
      label: label,
      play: true,
      accessibilityText: model.isSingle
        ? "Watch" : "Play all \(ExpressSearchPageFormat.count(model.total)) reactions"
    ) {
      model.openStream(at: 0)
    }
    .scaleEffect(bump)
  }

  // MARK: Media row

  private var rowHeight: CGFloat { titleLines > 1 ? 288 : 320 }
  private var leadWidth: CGFloat { (rowHeight * 9 / 16).rounded() }

  @ViewBuilder
  private func row(_ e: Double) -> some View {
    let height = rowHeight
    if model.previews == 1 {
      // One take: the sharp 9:16 centred over a blurred, dimmed copy of itself.
      let take = model.takes[model.leadIndex]
      ZStack {
        ExpressSearchStyle.inkRaised
        if !take.searchPageIsText {
          ExpressSearchPageStill(take: take, blur: 18)
          Color(red: 12 / 255, green: 14 / 255, blue: 13 / 255).opacity(0.4)
        }
        lead(e)
          .frame(width: leadWidth, height: height)
          // box-shadow 0 0 40 rgba(0,0,0,.45)
          .shadow(color: .black.opacity(0.45), radius: 20)
      }
      .frame(maxWidth: .infinity)
      .frame(height: height)
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .overlay {
        ring(e).frame(width: leadWidth, height: height)
      }
    } else {
      HStack(spacing: 6) {
        lead(e)
          .frame(width: leadWidth, height: height)
          .overlay { ring(e) }
          .zIndex(1)
        VStack(spacing: 6) {
          ForEach(Array(model.tileIndices.enumerated()), id: \.offset) { j, index in
            tile(e, j: j, index: index)
          }
        }
        .frame(maxWidth: .infinity)
      }
      .frame(height: height)
    }
  }

  /// The lead, fading in from R0, and from R1 settling .97 → 1 with a bump.
  private func lead(_ e: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    let r1 = model.r1
    let alpha = m.cl((e - ExpressSearchCompiledModel.r0) / 160)
    let scale = e < r1 ? 0.97 : 0.97 + 0.03 * m.ob((e - r1) / 420)
    let take = model.takes[model.leadIndex]
    return Button {
      model.openStream(at: model.leadIndex)
    } label: {
      ExpressSearchCompiledLead(model: model, take: take, e: e)
        .contentShape(Rectangle())
    }
    .buttonStyle(ExpressSearchPagePressStyle())
    .scaleEffect(scale)
    .opacity(alpha)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(take.searchPageDescription)
    .accessibilityAddTraits(.isButton)
  }

  /// The settle: a wasabi ring spreading 2 → 12 just outside the lead and fading over 700 ms.
  @ViewBuilder
  private func ring(_ e: Double) -> some View {
    let m = ExpressSearchPageMotion.self
    let r1 = model.r1
    if model.motion, e >= r1 {
      let p = m.cl((e - r1) / 700)
      let width = 2 + 10 * m.eo(p)
      let alpha = 0.7 * (1 - p)
      if alpha > 0 {
        RoundedRectangle(cornerRadius: 12 + width / 2)
          .stroke(ExpressSearchStyle.wasabi.opacity(alpha), lineWidth: width)
          .padding(-width / 2)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
    }
  }

  /// Tile `j`: dropping in from .6 with a bump, 300 ms after the one before.
  private func tile(_ e: Double, j: Int, index: Int) -> some View {
    let m = ExpressSearchPageMotion.self
    let l = ExpressSearchCompiledModel.r0 + 250 + Double(j) * 300
    let scale = 0.6 + 0.4 * m.ob((e - l) / 420)
    let alpha = m.cl((e - l) / 150)
    let isLast = j == model.tileIndices.count - 1
    let plus = isLast && model.previews >= 3 && model.total > 3 ? model.total - 3 : 0
    return Button {
      model.openStream(at: index)
    } label: {
      ExpressSearchTakeTile(
        take: model.takes[index],
        style: .compiled,
        matchedWords: model.answer.matchedWords,
        textClamp: model.previews == 2 ? 12 : 4,
        plusCount: plus
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .buttonStyle(ExpressSearchPagePressStyle())
    .scaleEffect(scale)
    .opacity(alpha)
    .accessibilityAddTraits(.isButton)
  }
}

/// The lead: a 9:16 take with its face and handle, the muted mark, caption and progress; a
/// quote tile when no take has a picture or video.
private struct ExpressSearchCompiledLead: View {
  @ObservedObject var model: ExpressSearchCompiledModel
  let take: ExpressComment
  let e: Double

  var body: some View {
    ZStack {
      Color(expressHex: 0x232927)
      if take.searchPageIsText {
        ExpressSearchTakeTile(
          take: take,
          style: .compiled,
          matchedWords: model.answer.matchedWords,
          textClamp: 12
        )
      } else {
        if let lead = model.lead {
          ExpressSearchLeadVideo(lead: lead, take: take)
        } else {
          ExpressSearchPageStill(take: take)
        }
        flick
        // linear-gradient(180deg, rgba(0,0,0,.35) 0%, 0 18%, 0 40%, .88 100%)
        LinearGradient(
          stops: [
            .init(color: .black.opacity(0.35), location: 0),
            .init(color: .black.opacity(0), location: 0.18),
            .init(color: .black.opacity(0), location: 0.40),
            .init(color: .black.opacity(0.88), location: 1),
          ],
          startPoint: .top,
          endPoint: .bottom
        )
        chrome
          .opacity(ExpressSearchPageMotion.cl((e - model.r1 - 150) / 350))
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 12))
  }

  /// Every STEP the next take's still, until the lead settles on its own.
  @ViewBuilder
  private var flick: some View {
    let r0 = ExpressSearchCompiledModel.r0
    let flicking = model.previews >= 3 && e >= r0 && e < model.r1 && model.flickTakes.count > 1
    if flicking {
      let k = Int((e - r0) / ExpressSearchCompiledModel.step) % model.flickTakes.count
      if let still = ExpressSearchPageStills.cached(model.flickTakes[k]) {
        Color.clear
          .overlay {
            Image(uiImage: still)
              .resizable()
              .scaledToFill()
          }
          .clipped()
      }
    }
  }

  private var chrome: some View {
    let caption = ExpressSearchPageFormat.clip(take.content, max: model.previews == 1 ? 92 : 42)
    return ZStack {
      VStack(spacing: 0) {
        // Top row at 10, 10, 10, gap 6: face 22, handle 500 12/15 white, mute circle 26.
        HStack(spacing: 0) {
          ExpressSearchPageFace(url: take.avatarURL, size: 22, ring: true)
          Text(take.searchPageHandle)
            .font(ExpressSearchStyle.inter(12, 500))
            .foregroundColor(.white)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
          if take.searchPageIsVideo {
            Circle()
              .fill(Color.black.opacity(0.45))
              .frame(width: 26, height: 26)
              .overlay {
                ExpressSearchPageMutedIcon().frame(width: 13, height: 13)
              }
          }
        }
        .padding(EdgeInsets(top: 10, leading: 10, bottom: 0, trailing: 10))
        Spacer(minLength: 0)
        // Caption: Inter 500 12.5/17 at .72 white, two lines, cut at a word, matches soft wasabi.
        if !caption.isEmpty {
          Text(ExpressSearchMarks.marked(caption, words: model.answer.matchedWords, onDark: true))
            .font(ExpressSearchStyle.inter(12.5, 500))
            .lineSpacing(max(0, 17 - ExpressSearchStyle.uiInter(12.5, 500).lineHeight))
            .foregroundColor(ExpressSearchStyle.captionOnVideo)
            .lineLimit(2)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 0, leading: 11, bottom: 14, trailing: 11))
        }
      }
      if let lead = model.lead {
        VStack(spacing: 0) {
          Spacer(minLength: 0)
          ExpressSearchLeadProgress(lead: lead)
        }
      }
    }
  }
}

/// The lead's video under its still; the still gives way once the first frame plays.
private struct ExpressSearchLeadVideo: View {
  @ObservedObject var lead: ExpressSearchLeadPlayer
  let take: ExpressComment

  var body: some View {
    ZStack {
      ExpressSearchLeadPlayerView(lead: lead)
      ExpressSearchPageStill(take: take)
        .opacity(lead.showsVideo ? 0 : 1)
        .animation(.easeOut(duration: ExpressSearchPageMotion.reduced), value: lead.showsVideo)
    }
  }
}

/// 3 pt wasabi progress on a .25 white track along the bottom edge.
private struct ExpressSearchLeadProgress: View {
  @ObservedObject var lead: ExpressSearchLeadPlayer

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .leading) {
        Color.white.opacity(0.25)
        ExpressSearchStyle.wasabi
          .frame(width: proxy.size.width * CGFloat(lead.progress))
      }
    }
    .frame(height: 3)
    .accessibilityHidden(true)
  }
}

// MARK: - Lead player

/// Case 1's lead video (Android's `CompiledHero.LeadPlayer`): muted, looping, its own player so
/// it doesn't take the sheet's slot. It plays once asked and while `canPlay`.
@MainActor
final class ExpressSearchLeadPlayer: ObservableObject {
  let url: URL
  /// 0...1 through the current loop.
  @Published private(set) var progress: Double = 0
  /// The first frame is up: the still can go.
  @Published private(set) var showsVideo = false
  @Published private(set) var player: AVQueuePlayer?

  /// The page is visible and nothing covers it.
  var canPlay = false {
    didSet { if canPlay != oldValue { apply() } }
  }

  private var looper: AVPlayerLooper?
  private var timeObserver: Any?
  private var statusObservation: NSKeyValueObservation?
  private var isPlayRequested = false

  init(url: URL) {
    self.url = url
  }

  func prepare() {
    guard player == nil else { return }
    let queue = AVQueuePlayer()
    queue.isMuted = true
    queue.preventsDisplaySleepDuringVideoPlayback = false
    let item = AVPlayerItem(asset: ExpressMediaCache.shared.asset(for: url))
    looper = AVPlayerLooper(player: queue, templateItem: item)
    statusObservation = queue.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
      guard player.timeControlStatus == .playing else { return }
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.firstFramePlaying() }
      }
    }
    timeObserver = queue.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 20),
      queue: .main
    ) { [weak self] time in
      MainActor.assumeIsolated { self?.updateProgress(time) }
    }
    player = queue
    apply()
  }

  /// Starts the video (once asked, it plays whenever it can).
  func play() {
    isPlayRequested = true
    apply()
  }

  func release() {
    isPlayRequested = false
    statusObservation = nil
    if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
    timeObserver = nil
    player?.pause()
    looper?.disableLooping()
    looper = nil
    player = nil
  }

  private func apply() {
    guard let player else { return }
    if isPlayRequested, canPlay {
      // Muted, like the feed's quiet videos: alongside whatever else is playing.
      let session = AVAudioSession.sharedInstance()
      if session.category != .playback {
        try? session.setCategory(.playback, options: [.mixWithOthers])
      }
      player.play()
    } else {
      player.pause()
    }
  }

  private func firstFramePlaying() {
    guard !showsVideo, player != nil else { return }
    showsVideo = true
  }

  private func updateProgress(_ time: CMTime) {
    guard let duration = player?.currentItem?.duration.seconds, duration.isFinite, duration > 0
    else { return }
    let seconds = time.seconds
    guard seconds.isFinite else { return }
    progress = min(1, max(0, seconds.truncatingRemainder(dividingBy: duration) / duration))
  }
}

/// Shows the lead's player, filling its frame.
private struct ExpressSearchLeadPlayerView: UIViewRepresentable {
  @ObservedObject var lead: ExpressSearchLeadPlayer

  func makeUIView(context: Context) -> PlayerView {
    let view = PlayerView()
    view.playerLayer.videoGravity = .resizeAspectFill
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    return view
  }

  func updateUIView(_ view: PlayerView, context: Context) {
    if view.playerLayer.player !== lead.player {
      view.playerLayer.player = lead.player
    }
  }

  final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
  }
}
