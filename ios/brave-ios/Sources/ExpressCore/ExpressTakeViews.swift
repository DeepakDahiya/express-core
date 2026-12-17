// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import QuartzCore

/// The takes of a story on screen in its stream, each reported as a `take_view` when it leaves
/// the screen (`ExpressFeedEvents.recordTakeView`), after Android's `TakeViews`: how long its
/// video played, or for any other take how long it was on screen; the video's length, loops
/// past the end, whether it played with sound, and what ended the view.
///
/// The stream says which takes are on screen (`sync`), and the take players say when they play
/// (`playing`, `looped`); either may come first. A video that never played while it was on
/// screen (an inline card that wasn't the page's first) is counted by its time on screen like a
/// still, not as a zero-length watch.
@MainActor
public enum ExpressTakeViews {
  /// What ended a take's view (`take_view.endedBy`).
  public enum EndedBy: String, Sendable {
    case nextTake = "next_take"
    case nextStory = "next_story"
    case back
    case appClosed = "app_closed"
    case other
  }

  /// A take on screen, as the stream knows it.
  public struct Take: Hashable, Sendable {
    public let id: String
    public let slot: ExpressFeedSlot?
    public let isVideo: Bool

    public init(id: String, slot: ExpressFeedSlot?, isVideo: Bool) {
      self.id = id
      self.slot = slot
      self.isVideo = isVideo
    }
  }

  private final class View {
    let postID: String
    let takeID: String
    let slot: ExpressFeedSlot?
    let isVideo: Bool
    /// `ExpressFeedSession.foregroundClockMs` when it came on screen.
    let shownAtMs: Int64
    /// `CACurrentMediaTime` when the current stretch of play began; nil while not playing.
    var playingSince: CFTimeInterval?
    var playedMs: Int64 = 0
    var everPlayed = false
    var soundOn = false
    var lengthMs: Int64 = 0
    var replays = 0

    init(postID: String, take: Take, shownAtMs: Int64) {
      self.postID = postID
      takeID = take.id
      slot = take.slot
      isVideo = take.isVideo
      self.shownAtMs = shownAtMs
    }

    func startPlaying(_ now: CFTimeInterval, sound: Bool, length: Int64) {
      if playingSince == nil { playingSince = now }
      everPlayed = true
      soundOn = soundOn || sound
      if length > 0 { lengthMs = length }
    }

    func stopPlaying(_ now: CFTimeInterval) {
      guard let since = playingSince else { return }
      playedMs += Int64((now - since) * 1000)
      playingSince = nil
    }
  }

  private struct Playing {
    var sound: Bool
    var lengthMs: Int64
  }

  /// Takes on screen, by take id, in the order they came on.
  private static var open: [String: View] = [:]
  private static var openOrder: [String] = []
  /// Takes whose player is playing right now, on screen or not yet.
  private static var playingNow: [String: Playing] = [:]

  /// The takes of `postID`'s stream now on screen are `onScreen`: the others of that stream
  /// leave it (`endedBy`) and these come on if they weren't.
  public static func sync(postID: String, onScreen: [Take], endedBy: EndedBy) {
    guard ExpressFeedEvents.isObjectID(postID) else { return }
    let takes = onScreen.filter { ExpressFeedEvents.isObjectID($0.id) }
    let ids = Set(takes.map(\.id))
    for view in views() where view.postID == postID && !ids.contains(view.takeID) {
      end(view, endedBy: endedBy)
    }
    let now = CACurrentMediaTime()
    for take in takes where open[take.id] == nil {
      let view = View(
        postID: postID,
        take: take,
        shownAtMs: ExpressFeedSession.shared.foregroundClockMs
      )
      if let playing = playingNow[take.id] {
        view.startPlaying(now, sound: playing.sound, length: playing.lengthMs)
      }
      open[take.id] = view
      openOrder.append(take.id)
    }
  }

  /// Every take of `postID`'s stream leaves the screen.
  public static func endStream(postID: String?, endedBy: EndedBy) {
    guard let postID else { return }
    for view in views() where view.postID == postID { end(view, endedBy: endedBy) }
  }

  /// `takeID` leaves the screen, e.g. the reader took it off with "Not interested".
  public static func end(takeID: String?, endedBy: EndedBy) {
    guard let takeID, let view = open[takeID] else { return }
    end(view, endedBy: endedBy)
  }

  /// Every take on screen leaves it, e.g. the app went to the background.
  public static func endAll(endedBy: EndedBy) {
    for view in views() { end(view, endedBy: endedBy) }
  }

  /// Whether `takeID` is on screen now.
  public static func isOpen(_ takeID: String?) -> Bool {
    takeID.map { open[$0] != nil } ?? false
  }

  /// A take's video started or stopped playing, or its sound changed while it plays.
  /// `lengthMs` is the video's length when known, else 0 or less.
  public static func playing(takeID: String?, isPlaying: Bool, soundOn: Bool, lengthMs: Int64) {
    guard let takeID else { return }
    let now = CACurrentMediaTime()
    let view = open[takeID]
    if isPlaying {
      var playing = playingNow[takeID] ?? Playing(sound: soundOn, lengthMs: 0)
      playing.sound = soundOn
      if lengthMs > 0 { playing.lengthMs = lengthMs }
      playingNow[takeID] = playing
      view?.startPlaying(now, sound: soundOn, length: lengthMs)
    } else {
      playingNow.removeValue(forKey: takeID)
      view?.stopPlaying(now)
    }
  }

  /// A take's video ran past its end and started over.
  public static func looped(takeID: String?) {
    guard let takeID, let view = open[takeID] else { return }
    view.replays += 1
  }

  private static func views() -> [View] { openOrder.compactMap { open[$0] } }

  private static func end(_ view: View, endedBy: EndedBy) {
    open.removeValue(forKey: view.takeID)
    openOrder.removeAll { $0 == view.takeID }
    view.stopPlaying(CACurrentMediaTime())
    let watchedAsVideo = view.isVideo && view.everPlayed
    let watchMs =
      watchedAsVideo
      ? view.playedMs
      : max(0, ExpressFeedSession.shared.foregroundClockMs - view.shownAtMs)
    ExpressFeedEvents.shared.recordTakeView(
      postID: view.postID,
      takeID: view.takeID,
      slot: view.slot,
      watchMs: watchMs,
      lengthMs: watchedAsVideo ? view.lengthMs : 0,
      replays: watchedAsVideo ? view.replays : 0,
      soundOn: watchedAsVideo ? view.soundOn : nil,
      endedBy: endedBy.rawValue
    )
  }
}
