// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import QuartzCore
import UIKit
import os.log

/// What the reader does with the feed and the stories in it, for the per-reader feed
/// (browser-express-node docs/feed-events.md), after Android's `FeedEvents`. Events queue on
/// disk and go to `POST /v1/events` a few seconds after they happen and once more when the app
/// goes to the background:
///
///     { network, language, events: [
///         { eventId, type, clientTime, sessionId, requestId?, position?, postId?, ...fields } ] }
///
/// - `story_impression`: a feed card was on screen for half a second, once per card per feed
///   page; `timeOnScreenMs`.
/// - `take_view`: a take left the screen; `takeId`, `watchMs`, `lengthMs` (videos), `replays`,
///   `soundOn`, `endedBy` (`ExpressTakeViews`).
/// - `comments_open`: a story's comments closed; `timeSpentMs`, `scrollDepth`.
/// - `share`: a share was started; `takeId`?, `channel` (`ExpressShareChannel`).
/// - `not_interested`: `takeId`?. The server hides the story for this reader for good, so the
///   feed card's undo holds it back while it shows (`holdNotInterested`).
/// - `session_start` (`entryPoint`) and `session_end` (`durationMs`): `ExpressFeedSession`.
///
/// Votes, reactions and new comments are not sent: the server records those itself.
///
/// Each event gets its id and time when it happens. A batch being sent waits on disk in an
/// in-flight slot: a 2xx removes it (rejected events included: they name an app bug), a 5xx or
/// no answer keeps it to send again unchanged, which the server dedupes by event id, a 400 or
/// 413 drops it, and a 429 waits a minute. Requests carry the `ExpressFeedSession` headers,
/// without which the server stores nothing. In a dry run nothing is sent: each batch is logged
/// and dropped.
@MainActor
public final class ExpressFeedEvents {
  public static let shared = ExpressFeedEvents()

  /// The flush when the app goes to the background, which also sends held events.
  public static let reasonBackground = "background"

  /// One event as it is sent. Fields an event type doesn't use stay nil and are left out.
  struct Event: Codable {
    var eventId = UUID().uuidString.lowercased()
    var type: String
    var clientTime: Int64 = ExpressFeedEvents.now
    /// The session it happened in, which may be over by the time it is sent.
    var sessionId: String = ExpressFeedSession.sessionID
    var requestId: String?
    var position: Int?
    var postId: String?
    var takeId: String?
    var timeOnScreenMs: Int64?
    var watchMs: Int64?
    var lengthMs: Int64?
    var replays: Int?
    var soundOn: Bool?
    var endedBy: String?
    var timeSpentMs: Int64?
    var scrollDepth: Double?
    var channel: String?
    var entryPoint: String?
    var durationMs: Int64?

    init(type: String, slot: ExpressFeedSlot?) {
      self.type = type
      requestId = slot?.requestID
      position = slot?.position
    }
  }

  private enum Kind {
    static let storyImpression = "story_impression"
    static let takeView = "take_view"
    static let commentsOpen = "comments_open"
    static let share = "share"
    static let notInterested = "not_interested"
    static let sessionStart = "session_start"
    static let sessionEnd = "session_end"
  }

  /// The server's cap on one batch.
  private static let maxBatchEvents = 100
  /// Events kept while nothing can be sent; the oldest go first past this.
  private static let maxPendingEvents = 1000
  /// "Every few seconds": how long an event waits for others to go with it.
  private static let flushDelay: TimeInterval = 5
  /// Pending events are written to disk this soon after one is added.
  private static let saveDelay: TimeInterval = 1
  private static let retryBase: TimeInterval = 5
  private static let retryMax: TimeInterval = 5 * 60
  /// After a 429. The server allows 60 batches a minute per device.
  private static let rateLimitedWait: TimeInterval = 60
  /// Batches one flush sends at most, so a long queue is spread over a few flushes.
  private static let maxBatchesPerFlush = 5
  private static let timeout: TimeInterval = 10
  private static let maxDurationMs: Int64 = 24 * 60 * 60 * 1000

  private enum Keys {
    /// Events not yet in a batch.
    static let pending = "express.feed_events_v2.pending"
    /// The batch being sent.
    static let inflight = "express.feed_events_v2.inflight"
    /// The old `post/feed/events` queue, never sent; cleared once.
    static let old = [
      "express.feed_events.pending", "express.feed_events.inflight",
      "express.feed_events.failures", "express.feed_events.next_retry",
    ]
  }

  private let defaults = UserDefaults.standard
  /// Events waiting for a batch, oldest first.
  private var pending: [Event] = []
  /// Not interested taps the reader can still undo, by key.
  private var held: [String: Event] = [:]
  private var isFlushing = false
  /// `CACurrentMediaTime` before which nothing is sent, after a failure.
  private var nextAttempt: CFTimeInterval = 0
  private var failures = 0
  private var flushTask: Task<Void, Never>?
  private var saveTask: Task<Void, Never>?
  private var backgroundTask = UIBackgroundTaskIdentifier.invalid

  private init() {
    // The queue of the old events endpoint, which never existed: nothing in it can be sent.
    for key in Keys.old { defaults.removeObject(forKey: key) }
    if let data = defaults.data(forKey: Keys.pending),
      let saved = try? JSONDecoder().decode([Event].self, from: data)
    {
      pending = saved
    }
  }

  public nonisolated static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  // MARK: Recording

  /// A feed card was on screen for at least half a second.
  public func recordStoryImpression(postID: String, slot: ExpressFeedSlot?, timeOnScreenMs: Int64) {
    var event = Event(type: Kind.storyImpression, slot: slot)
    guard Self.isObjectID(postID) else { return }
    event.postId = postID
    event.timeOnScreenMs = Self.duration(timeOnScreenMs)
    record(event)
  }

  /// A take left the screen. `watchMs` is time playing for a video, time on screen for anything
  /// else; `lengthMs` only for a video whose length is known (else 0). `replays` and `soundOn`
  /// (nil) only for a video.
  public func recordTakeView(
    postID: String,
    takeID: String,
    slot: ExpressFeedSlot?,
    watchMs: Int64,
    lengthMs: Int64,
    replays: Int,
    soundOn: Bool?,
    endedBy: String
  ) {
    guard Self.isObjectID(postID), Self.isObjectID(takeID) else { return }
    var event = Event(type: Kind.takeView, slot: slot)
    event.postId = postID
    event.takeId = takeID
    event.watchMs = Self.duration(watchMs)
    if lengthMs > 0 { event.lengthMs = Self.duration(lengthMs) }
    if let soundOn {
      event.replays = max(0, min(1000, replays))
      event.soundOn = soundOn
    }
    event.endedBy = endedBy
    record(event)
  }

  /// A story's comments closed after `timeSpentMs`, the reader having got `scrollDepth` of the
  /// way through them (0 to 1, or negative when unknown).
  public func recordCommentsOpen(
    postID: String,
    slot: ExpressFeedSlot?,
    timeSpentMs: Int64,
    scrollDepth: Double
  ) {
    guard Self.isObjectID(postID) else { return }
    var event = Event(type: Kind.commentsOpen, slot: slot)
    event.postId = postID
    event.timeSpentMs = Self.duration(timeSpentMs)
    if scrollDepth >= 0 { event.scrollDepth = min(1, scrollDepth) }
    record(event)
  }

  /// A share of the story, or of one of its takes, was started through `channel`.
  public func recordShare(postID: String, takeID: String?, slot: ExpressFeedSlot?, channel: String?) {
    guard Self.isObjectID(postID) else { return }
    var event = Event(type: Kind.share, slot: slot)
    event.postId = postID
    if Self.isObjectID(takeID) { event.takeId = takeID }
    event.channel = String((channel ?? "other").prefix(64))
    record(event)
  }

  /// Not interested in the story, from one of its takes' menu (`takeID`) or its card's.
  public func recordNotInterested(postID: String, takeID: String?, slot: ExpressFeedSlot?) {
    if let event = notInterested(postID: postID, takeID: takeID, slot: slot) { record(event) }
  }

  /// Not interested, from a feed card that can still undo it: the event waits under `key` until
  /// `releaseHeld` (the undo is gone) or `cancelHeld` (undone). Anything still held when the app
  /// goes to the background is sent.
  public func holdNotInterested(key: String, postID: String, slot: ExpressFeedSlot?) {
    if let event = notInterested(postID: postID, takeID: nil, slot: slot) { held[key] = event }
  }

  /// Sends the held event under `key`, if any.
  public func releaseHeld(_ key: String) {
    if let event = held.removeValue(forKey: key) { record(event) }
  }

  /// Drops the held event under `key`: the reader took it back.
  public func cancelHeld(_ key: String) {
    held.removeValue(forKey: key)
  }

  /// Sends every held event.
  public func releaseAllHeld() {
    guard !held.isEmpty else { return }
    let events = held.values
    held = [:]
    for event in events { record(event) }
  }

  private func notInterested(postID: String, takeID: String?, slot: ExpressFeedSlot?) -> Event? {
    guard Self.isObjectID(postID) else { return nil }
    var event = Event(type: Kind.notInterested, slot: slot)
    event.postId = postID
    if Self.isObjectID(takeID) { event.takeId = takeID }
    return event
  }

  /// The app came to the front at `clientTimeMs`, opened through `entryPoint`.
  func recordSessionStart(sessionID: String, clientTimeMs: Int64, entryPoint: String) {
    var event = Event(type: Kind.sessionStart, slot: nil)
    event.sessionId = sessionID
    event.clientTime = clientTimeMs
    event.entryPoint = entryPoint
    record(event)
  }

  /// The app went to the background after `durationMs` in front (nil: unknown).
  func recordSessionEnd(sessionID: String, durationMs: Int64?) {
    var event = Event(type: Kind.sessionEnd, slot: nil)
    event.sessionId = sessionID
    if let durationMs, durationMs >= 0 { event.durationMs = Self.duration(durationMs) }
    record(event)
  }

  /// Whether `id` is a stored item's id (24 hex digits) rather than a local one, such as an
  /// unsent comment's.
  public nonisolated static func isObjectID(_ id: String?) -> Bool {
    guard let id, id.utf8.count == 24 else { return false }
    return id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private static func duration(_ ms: Int64) -> Int64 { max(0, min(maxDurationMs, ms)) }

  private func record(_ event: Event) {
    pending.append(event)
    if pending.count > Self.maxPendingEvents {
      pending.removeFirst(pending.count - Self.maxPendingEvents)
    }
    saveTask?.cancel()
    saveTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(Self.saveDelay * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.savePending()
    }
    scheduleFlush(after: Self.flushDelay)
  }

  /// Sends what is waiting in `delay`, unless a send is already due sooner.
  private func scheduleFlush(after delay: TimeInterval) {
    guard flushTask == nil else { return }
    let wait = max(0, delay, nextAttempt - CACurrentMediaTime())
    flushTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
      guard !Task.isCancelled, let self else { return }
      self.flushTask = nil
      self.flush(reason: "batch")
    }
  }

  // MARK: Sending

  /// Saves what is waiting and sends it. Cheap to call often: with a send already under way or
  /// a wait after a failure, it only saves.
  public func flush(reason: String) {
    flushTask?.cancel()
    flushTask = nil
    // Going to the background: the undo is out of sight, so the tap stands, and goes in this
    // flush rather than the next.
    if reason == Self.reasonBackground { releaseAllHeld() }
    savePending()
    if CACurrentMediaTime() < nextAttempt {
      scheduleFlush(after: 0)
      return
    }
    guard !isFlushing else { return }
    isFlushing = true
    // The background flush gets the few seconds iOS gives an app that asks for them.
    beginBackgroundTask()
    Task { @MainActor in
      for _ in 0..<Self.maxBatchesPerFlush {
        guard let batch = takeBatch() else { break }
        guard await handleResult(send(batch), reason: reason) else { break }
      }
      isFlushing = false
      endBackgroundTask()
      // What came in while this flush ran goes in the next one.
      if !pending.isEmpty || defaults.data(forKey: Keys.inflight) != nil {
        scheduleFlush(after: Self.flushDelay)
      }
    }
  }

  private func beginBackgroundTask() {
    guard backgroundTask == .invalid else { return }
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Express feed events") {
      MainActor.assumeIsolated { ExpressFeedEvents.shared.endBackgroundTask() }
    }
  }

  private func endBackgroundTask() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  /// The batch to send: the one an earlier send left unanswered, else up to `maxBatchEvents`
  /// waiting events, moved to the in-flight slot before they are sent, so a send cut short by
  /// the app being killed loses nothing. Nil when there is nothing.
  private func takeBatch() -> [Event]? {
    if let data = defaults.data(forKey: Keys.inflight) {
      if let events = try? JSONDecoder().decode([Event].self, from: data), !events.isEmpty {
        return events
      }
      Logger.module.error("Express feed events: dropping an unreadable batch")
      defaults.removeObject(forKey: Keys.inflight)
    }
    guard !pending.isEmpty else { return nil }
    let count = min(Self.maxBatchEvents, pending.count)
    let batch = Array(pending.prefix(count))
    pending.removeFirst(count)
    if let data = try? JSONEncoder().encode(batch) {
      defaults.set(data, forKey: Keys.inflight)
    }
    savePending()
    return batch
  }

  /// Whether the flush may go on to the next batch.
  private func handleResult(_ status: Int, reason: String) -> Bool {
    if (200..<300).contains(status) || status == 400 || status == 413 {
      if status >= 300 {
        // The batch itself is wrong; sending it again would fail the same way.
        Logger.module.error(
          "Express feed events refused (HTTP \(status, privacy: .public)), dropping the batch"
        )
      }
      defaults.removeObject(forKey: Keys.inflight)
      failures = 0
      nextAttempt = 0
      return true
    }
    let delay: TimeInterval
    if status == 429 {
      delay = Self.rateLimitedWait
    } else {
      // No answer or a server failure: the batch stays in flight, to go again as it is.
      failures += 1
      delay = min(Self.retryMax, Self.retryBase * pow(2, Double(min(failures - 1, 10))))
    }
    nextAttempt = CACurrentMediaTime() + delay
    Logger.module.info(
      "Express feed events not sent (\(status, privacy: .public), \(reason, privacy: .public)), retry in \(Int(delay), privacy: .public)s"
    )
    scheduleFlush(after: 0)
    return false
  }

  /// The HTTP status, or -1 when there was no answer. A dry run answers 200 without sending.
  private func send(_ events: [Event]) async -> Int {
    if ExpressDebug.isDryRun {
      let types = Dictionary(grouping: events, by: \.type).mapValues(\.count)
      Logger.module.info(
        "Express dry run: skipped POST events (\(events.count, privacy: .public) events: \(types.description, privacy: .public))"
      )
      return 200
    }
    guard let eventsData = try? JSONEncoder().encode(events),
      let eventsJSON = try? JSONSerialization.jsonObject(with: eventsData)
    else { return 400 }
    let body: [String: Any] = [
      "network": ExpressFeedSession.network,
      "language": ExpressFeedSession.language,
      "events": eventsJSON,
    ]
    // Signed in, the server also records the account; the device id alone is enough.
    let token = ExpressAccount.shared.validAccessToken
    let client = ExpressAPIClient.shared
    let request = client.makeRequest(
      path: "events",
      method: "POST",
      authorization: token.map { .bearer($0) } ?? .none,
      body: try? JSONSerialization.data(withJSONObject: body),
      timeout: Self.timeout
    )
    do {
      let (data, response) = try await client.session.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? -1
      if (200..<300).contains(status) { Self.logRejected(data) }
      return status
    } catch {
      Logger.module.error(
        "Express feed events not sent: \(error.localizedDescription, privacy: .public)"
      )
      return -1
    }
  }

  /// Events the server turned down name an app bug; debug builds say which.
  private static func logRejected(_ data: Data) {
    #if DEBUG
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let rejected = object["rejected"] as? [Any], !rejected.isEmpty
    else { return }
    Logger.module.info("Express feed events rejected: \(String(describing: rejected), privacy: .public)")
    #endif
  }

  private func savePending() {
    saveTask?.cancel()
    saveTask = nil
    if pending.isEmpty {
      defaults.removeObject(forKey: Keys.pending)
    } else if let data = try? JSONEncoder().encode(pending) {
      defaults.set(data, forKey: Keys.pending)
    }
  }
}
