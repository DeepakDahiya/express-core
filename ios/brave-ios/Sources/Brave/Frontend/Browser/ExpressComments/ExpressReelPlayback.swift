// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Combine
import ExpressCore
import SwiftUI
import UIKit

/// Video playback for the comments reel, after Android's `GlobalVideoPlaybackManager`: one video
/// plays at a time, with sound and looping; the pages either side stay prepared (paused, keeping
/// their position); everything else is released.
///
/// One sound at a time: the video starting pauses a voice note, and a voice note starting (or a
/// recording) pauses the video, which then shows paused until it's played again or the page
/// changes. It also holds while the app isn't active and while a document is open over the
/// comments (`ExpressCommentsMediaFocus`), and picks up again after.
///
/// The page the reader is on loads ahead of the pages beside it (Android's
/// `GlobalVideoPlaybackManager.requestReelLoad`): their players are only made once it can play,
/// or after 2.5 s, instead of downloading alongside it on the way to its first frame. Every
/// player starts as soon as half a second is in (`ExpressVideoFastStart`).
@MainActor
final class ExpressReelPlayback: ObservableObject {
  @MainActor
  private final class Entry {
    let player: AVQueuePlayer
    let looper: AVPlayerLooper
    let fastStart: ExpressVideoFastStart

    init(url: URL) {
      let item = AVPlayerItem(asset: ExpressMediaCache.shared.asset(for: url))
      player = AVQueuePlayer()
      player.isMuted = false
      looper = AVPlayerLooper(player: player, templateItem: item)
      fastStart = ExpressVideoFastStart(player: player)
    }

    /// Playable, or never going to be: the pages waiting behind it may load (Android's
    /// `STATE_READY`, `STATE_ENDED` or an error).
    var isSettled: Bool {
      looper.status == .failed || player.currentItem?.status == .failed
        || ExpressVideoFastStart.canStart(player)
    }
  }

  /// Longest the page that opened, or was swiped to, keeps the connection to itself (Android's
  /// `REEL_HEAD_START_MAX_MS`). If it isn't playable by then, the pages beside it load anyway.
  private static let headStartMax: TimeInterval = 2.5

  /// The page loading ahead of the others: the one the reader is on, until it can play.
  private var loadingID: String?
  /// Pages bound while another loads, waiting for their players, in the order they came.
  private var waitingIDs: [String] = []
  /// Watches the head start: ends it once its page can play, or at `headStartMax`.
  private var headStartWatch: Task<Void, Never>?

  @Published private(set) var currentID: String?
  /// The current video shows paused, with its play button: the reader paused it, a voice note
  /// took over, or the system stopped it.
  @Published private(set) var isPaused = false
  @Published private(set) var isFastForwarding = false
  /// Playback position of the current video, 0...1.
  @Published private(set) var progress: Double = 0
  /// Bumped whenever players are created or dropped, so player views pick theirs up.
  @Published private(set) var generation = 0

  /// Something is open over the reel (a sheet, the replies screen), so nothing plays.
  var isBlocked = false {
    didSet { if isBlocked != oldValue { applyPlayState() } }
  }

  /// Mirrors of `ExpressCommentsMediaFocus`: the app is active, nothing covers the comments,
  /// no voice note is recording.
  private var isAppActive = true
  private var isCovered = false
  private var isRecording = false
  private var cancellables: Set<AnyCancellable> = []
  /// Notices the system pausing the current video (a call, headphones unplugged).
  private var rateObservation: NSKeyValueObservation?

  /// Nothing may play now, whatever the reader wants.
  private var isHeld: Bool {
    isBlocked || !isAppActive || isCovered || isRecording
  }

  init() {
    let focus = ExpressCommentsMediaFocus.shared
    isAppActive = focus.isAppActive
    isCovered = focus.isCovered
    isRecording = focus.isRecording
    // `@Published` sends before the value changes, so each sink keeps the value it's given.
    focus.$isAppActive.removeDuplicates().dropFirst()
      .sink { [weak self] active in
        MainActor.assumeIsolated {
          guard let self else { return }
          // Away: the video pauses. Back: the current page's video picks up again, unless the
          // reader had paused it or something still covers the reel.
          self.isAppActive = active
          self.applyPlayState()
        }
      }
      .store(in: &cancellables)
    focus.$isCovered.removeDuplicates().dropFirst()
      .sink { [weak self] covered in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.isCovered = covered
          self.applyPlayState()
        }
      }
      .store(in: &cancellables)
    focus.$isRecording.removeDuplicates().dropFirst()
      .sink { [weak self] recording in
        MainActor.assumeIsolated {
          guard let self else { return }
          if recording { self.yieldToOtherSound() }
          self.isRecording = recording
          self.applyPlayState()
        }
      }
      .store(in: &cancellables)
    ExpressAudioPlayback.shared.$isPlaying.removeDuplicates().dropFirst()
      .sink { [weak self] playing in
        MainActor.assumeIsolated {
          if playing { self?.yieldToOtherSound() }
        }
      }
      .store(in: &cancellables)
  }

  private var entries: [String: Entry] = [:]

  deinit {
    if let (player, token) = timeObserver {
      player.removeTimeObserver(token)
    }
  }
  private var urls: [String: URL] = [:]
  private var timeObserver: (player: AVPlayer, token: Any)?

  func player(for id: String) -> AVPlayer? {
    entries[id]?.player
  }

  /// Makes `id` the playing video and keeps `neighbours` prepared. Pass nil on a text page.
  ///
  /// The current page's player is made at once and, until it can play, has the connection to
  /// itself: a neighbour's player is only made once no other page is loading ahead (Android's
  /// `claimReelLoad` for the page the reader is on, `requestReelLoad` for those beside it).
  func activate(_ id: String?, url: URL?, neighbours: [(id: String, url: URL)]) {
    if let id, let url { urls[id] = url }
    for neighbour in neighbours { urls[neighbour.id] = neighbour.url }

    let keep = Set(([id].compactMap { $0 }) + neighbours.map(\.id))
    var changed = false
    for (key, entry) in entries where !keep.contains(key) {
      entry.player.pause()
      entries[key] = nil
      changed = true
    }
    // Pages gone from either side stop waiting. One that had the head start gives it up; the
    // pages kept are all placed below, around the page the reader is on now.
    waitingIDs.removeAll { !keep.contains($0) }
    if let loadingID, !keep.contains(loadingID) { endHeadStart() }
    // The reader is on this page now: it loads ahead of the pages beside it.
    if let id, let url = urls[id] {
      if entries[id] == nil {
        entries[id] = Entry(url: url)
        changed = true
        claimLoad(id)
      } else if loadingID != id, let entry = entries[id], !entry.isSettled {
        claimLoad(id)
      }
    }
    // The pages beside it load now if nothing else is loading ahead (the first takes the head
    // start), else once that page can play.
    for neighbour in neighbours where entries[neighbour.id] == nil {
      if loadingID == nil {
        waitingIDs.removeAll { $0 == neighbour.id }
        entries[neighbour.id] = Entry(url: neighbour.url)
        changed = true
        startHeadStart(neighbour.id)
      } else if !waitingIDs.contains(neighbour.id) {
        waitingIDs.append(neighbour.id)
      }
    }
    if changed { generation += 1 }

    if currentID != id {
      if let previous = currentID { entries[previous]?.player.pause() }
      currentID = id
      isPaused = false
      isFastForwarding = false
      progress = 0
      observeCurrent()
    }
    applyPlayState()
  }

  func togglePlayPause() {
    guard currentID != nil else { return }
    isPaused.toggle()
    applyPlayState()
  }

  /// Hold-to-fast-forward: 2× while held, on a playing video only. Returns whether it started.
  @discardableResult
  func beginFastForward() -> Bool {
    guard let player = currentPlayer, !isPaused, !isHeld else { return false }
    isFastForwarding = true
    player.rate = 2
    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
    return true
  }

  func endFastForward() {
    guard isFastForwarding else { return }
    isFastForwarding = false
    applyPlayState()
  }

  func seek(to fraction: Double) {
    guard let player = currentPlayer, let item = player.currentItem else { return }
    let duration = item.duration.seconds
    guard duration.isFinite, duration > 0 else { return }
    progress = fraction
    // Playing on from a new place needs only the first half second again.
    entries[currentID ?? ""]?.fastStart.restart()
    player.seek(
      to: CMTime(seconds: duration * min(max(fraction, 0), 1), preferredTimescale: 600),
      toleranceBefore: .zero,
      toleranceAfter: .zero
    )
  }

  /// Stops and releases every player (the comments closed).
  func releaseAll() {
    removeTimeObserver()
    rateObservation = nil
    for entry in entries.values { entry.player.pause() }
    entries.removeAll()
    loadingID = nil
    waitingIDs.removeAll()
    headStartWatch?.cancel()
    headStartWatch = nil
    currentID = nil
    generation += 1
  }

  // MARK: Head start

  /// The reader is on `id`: it loads now and has the head start over any other page.
  private func claimLoad(_ id: String) {
    waitingIDs.removeAll { $0 == id }
    startHeadStart(id)
  }

  /// `id` loads ahead of the others until it can play, at most `headStartMax`.
  private func startHeadStart(_ id: String) {
    loadingID = id
    headStartWatch?.cancel()
    let started = Date()
    headStartWatch = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 100_000_000)
        guard !Task.isCancelled, let self, self.loadingID == id else { return }
        let over = Date().timeIntervalSince(started) >= Self.headStartMax
        if over || self.entries[id]?.isSettled ?? true {
          self.finishLoad(id)
          return
        }
      }
    }
  }

  /// No page loads ahead any more.
  private func endHeadStart() {
    loadingID = nil
    headStartWatch?.cancel()
    headStartWatch = nil
  }

  /// `id` can play, or failed, or ran out its head start: the pages waiting behind it make their
  /// players now (Android's `finishReelLoad`).
  private func finishLoad(_ id: String) {
    guard id == loadingID else { return }
    endHeadStart()
    let waiting = waitingIDs
    waitingIDs.removeAll()
    var changed = false
    for key in waiting where entries[key] == nil {
      guard let url = urls[key] else { continue }
      entries[key] = Entry(url: url)
      changed = true
    }
    if changed { generation += 1 }
  }

  private var currentPlayer: AVQueuePlayer? {
    currentID.flatMap { entries[$0]?.player }
  }

  private func applyPlayState() {
    guard let player = currentPlayer else { return }
    if isPaused || isHeld {
      player.pause()
      isFastForwarding = false
    } else {
      // One sound at a time: the video takes over from a voice note (Android's `play` pauses
      // the audio), which keeps its place.
      let audio = ExpressAudioPlayback.shared
      if audio.isPlaying { audio.pause() }
      // Video pages play with sound, even with the ringer switch off.
      try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
      try? AVAudioSession.sharedInstance().setActive(true)
      player.rate = isFastForwarding ? 2 : 1
    }
  }

  /// A voice note started playing or recording: a playing video pauses and shows paused
  /// (Android's `playAudio` and `startRecording` stop the video). A held video is left alone;
  /// it plays again (and pauses the note) when the hold ends, as Android's autoplay does.
  private func yieldToOtherSound() {
    guard let player = currentPlayer, !isPaused, !isHeld else { return }
    isPaused = true
    isFastForwarding = false
    player.pause()
  }

  /// The current video stopped while it should be playing: the system paused it (a call,
  /// headphones unplugged). It shows paused, so the play button is there to start it again.
  private func rateChanged(_ player: AVPlayer) {
    guard player === currentPlayer, player.rate == 0, !isPaused, !isHeld,
      UIApplication.shared.applicationState == .active
    else { return }
    isPaused = true
    isFastForwarding = false
  }

  private func observeCurrent() {
    removeTimeObserver()
    rateObservation = nil
    guard let player = currentPlayer else { return }
    rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.rateChanged(player) }
      }
    }
    let token = player.addPeriodicTimeObserver(
      forInterval: CMTime(value: 1, timescale: 4),
      queue: .main
    ) { [weak self, weak player] time in
      guard let player, let duration = player.currentItem?.duration.seconds,
        duration.isFinite, duration > 0
      else { return }
      MainActor.assumeIsolated {
        self?.progress = min(max(time.seconds / duration, 0), 1)
      }
    }
    timeObserver = (player, token)
  }

  private func removeTimeObserver() {
    if let (player, token) = timeObserver {
      player.removeTimeObserver(token)
    }
    timeObserver = nil
  }
}

// MARK: - Fast start

/// Android's `CommentMediaCache.newFastStartLoadControl` for an `AVPlayer`: a comment video
/// starts the moment half a second of it is in, and after running dry it carries on once 1.5 s
/// is in again. Left to itself AVPlayer holds a video back until it expects to play it through
/// without stalling, which on a cold CDN edge is most of the wait after the comments arrive.
///
/// The player keeps waiting to minimise stalls (so a stall waits rather than stopping, and its
/// rate stays the one asked for); while it waits with a rate set, this checks what is buffered
/// every 0.1 s and plays it immediately once there is enough.
@MainActor
final class ExpressVideoFastStart {
  /// Buffered ahead before a video first starts (Android's `bufferForPlaybackMs`).
  static let startAfter: TimeInterval = 0.5
  /// Buffered ahead before it carries on after running dry (`bufferForPlaybackAfterRebufferMs`).
  static let resumeAfter: TimeInterval = 1.5

  private weak var player: AVPlayer?
  private var statusObservation: NSKeyValueObservation?
  private var watch: Task<Void, Never>?
  /// It has played since it started or was moved, so a wait now is a stall.
  private var hasPlayed = false

  init(player: AVPlayer) {
    self.player = player
    statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) {
      [weak self] _, _ in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self?.statusChanged() }
      }
    }
  }

  /// A seek: what follows starts like a first start.
  func restart() {
    hasPlayed = false
  }

  /// Whether `player` can start now: it's playing, or its item is ready with half a second (or
  /// the rest of the video) buffered ahead, or likely to keep up.
  static func canStart(_ player: AVPlayer) -> Bool {
    if player.timeControlStatus == .playing { return true }
    guard let item = player.currentItem, item.status == .readyToPlay else { return false }
    return item.isPlaybackLikelyToKeepUp || item.isPlaybackBufferFull
      || bufferedAhead(of: item) >= startAfter
  }

  /// Seconds buffered from the play position on; infinite once the rest of the video is in.
  static func bufferedAhead(of item: AVPlayerItem) -> TimeInterval {
    let now = item.currentTime()
    for value in item.loadedTimeRanges {
      let range = value.timeRangeValue
      guard range.start <= now, now <= range.end else { continue }
      let duration = item.duration
      if duration.isNumeric, (duration - range.end).seconds <= 0.05 { return .infinity }
      return (range.end - now).seconds
    }
    return 0
  }

  private func statusChanged() {
    guard let player else { return }
    switch player.timeControlStatus {
    case .playing:
      hasPlayed = true
      stopWatching()
    case .waitingToPlayAtSpecifiedRate:
      startWatching()
    default:
      stopWatching()
    }
  }

  private func startWatching() {
    guard watch == nil else { return }
    watch = Task { [weak self] in
      while !Task.isCancelled {
        if self?.startIfBuffered() ?? true { return }
        try? await Task.sleep(nanoseconds: 100_000_000)
      }
    }
  }

  private func stopWatching() {
    watch?.cancel()
    watch = nil
  }

  /// Plays the waiting video now if enough is in. Returns whether the wait is over.
  private func startIfBuffered() -> Bool {
    guard let player, player.timeControlStatus == .waitingToPlayAtSpecifiedRate, player.rate != 0
    else {
      watch = nil
      return true
    }
    guard player.reasonForWaitingToPlay != .noItemToPlay, let item = player.currentItem,
      item.status == .readyToPlay,
      Self.bufferedAhead(of: item) >= (hasPlayed ? Self.resumeAfter : Self.startAfter)
    else { return false }
    player.playImmediately(atRate: player.rate)
    watch = nil
    return true
  }
}

// MARK: - Player view

/// Shows one reel's player, and turns taps into play/pause and a held press into 2×.
struct ExpressReelPlayerView: UIViewRepresentable {
  @ObservedObject var playback: ExpressReelPlayback
  let commentID: String
  /// Fill the page for tall videos (width/height ≤ 0.62), otherwise fit with black bars.
  let fills: Bool

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> PlayerView {
    let view = PlayerView()
    view.backgroundColor = .clear
    let tap = UITapGestureRecognizer(
      target: context.coordinator,
      action: #selector(Coordinator.tapped)
    )
    let hold = UILongPressGestureRecognizer(
      target: context.coordinator,
      action: #selector(Coordinator.held(_:))
    )
    hold.minimumPressDuration = 0.3
    view.addGestureRecognizer(tap)
    view.addGestureRecognizer(hold)
    return view
  }

  func updateUIView(_ view: PlayerView, context: Context) {
    context.coordinator.playback = playback
    _ = playback.generation
    let player = playback.player(for: commentID)
    if view.playerLayer.player !== player {
      view.playerLayer.player = player
    }
    view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
  }

  final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
  }

  @MainActor
  final class Coordinator: NSObject {
    weak var playback: ExpressReelPlayback?
    private var heldThisTouch = false

    @objc func tapped() {
      // A press that fast-forwarded doesn't also toggle playback when it lifts.
      if heldThisTouch { return }
      playback?.togglePlayPause()
    }

    @objc func held(_ recognizer: UILongPressGestureRecognizer) {
      switch recognizer.state {
      case .began:
        heldThisTouch = playback?.beginFastForward() ?? false
      case .ended, .cancelled, .failed:
        playback?.endFastForward()
        DispatchQueue.main.async { self.heldThisTouch = false }
      default:
        break
      }
    }
  }
}
