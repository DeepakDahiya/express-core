// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Network
import QuartzCore
import UIKit

/// Who is asking, for the per-reader feed (browser-express-node docs/feed-events.md), after
/// Android's `FeedSession`: the install's device id, the app session and the app version, sent as
/// headers on every API request (`ExpressAPIClient.makeRequest`), and the `session_start` /
/// `session_end` events that bracket each session.
///
/// A session is one stretch of the app in front: a new id each time it comes to the front, the
/// same id for as long as it stays there. The server caches each reader's ranked feed per
/// session, so the id must not change while they scroll. Android's "in front" is an activity
/// visible; here it is the app out of the background (`willEnterForeground` to
/// `didEnterBackground`), so Control Center or a call banner don't end a session.
///
/// `start()` (once the app is up) starts watching the app come and go. The session start is
/// recorded a moment after the app comes to the front, once whatever opened it has said whether
/// it was a notification or a share link (`noteEntryPoint`).
@MainActor
public final class ExpressFeedSession: ObservableObject {
  public static let shared = ExpressFeedSession()

  /// How the reader got into the app this session (`session_start.entryPoint`).
  public enum EntryPoint: String, Sendable {
    case push
    case shareLink = "share_link"
    case organic
  }

  /// How long after coming to the front the session start waits for what opened the app.
  private static let entryPointWait: TimeInterval = 5
  /// An entry point noted this long before the app came to the front still counts for it.
  private static let entryPointLead: TimeInterval = 3

  /// Whether the app is in front. Takes on screen stop being seen while it isn't.
  @Published public private(set) var isInFront = false

  private var isWatching = false
  /// Whether a session has been in front yet; the next one gets a new id.
  private var hadSession = false
  /// `CACurrentMediaTime` and wall time when the session came to the front.
  private var frontSince: CFTimeInterval?
  private var frontSinceWallMs: Int64 = 0
  /// Time in front before the current stretch, for `foregroundClockMs`.
  private var frontTotal: CFTimeInterval = 0
  /// The session start not yet recorded, waiting for its entry point.
  private var startPending = false
  private var startTask: Task<Void, Never>?
  private var entryPoint: EntryPoint?
  private var entryPointAt: CFTimeInterval?
  private var observers: [NSObjectProtocol] = []

  private init() {}

  // MARK: Lifecycle

  /// Starts the sessions. Later calls do nothing.
  public func start() {
    guard !isWatching else { return }
    isWatching = true
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: UIApplication.willEnterForegroundNotification,
        object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { ExpressFeedSession.shared.comeToFront() }
      }
    )
    observers.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { ExpressFeedSession.shared.goToBack() }
      }
    )
    // The app is already up by the time this runs.
    if UIApplication.shared.applicationState != .background { comeToFront() }
  }

  private func comeToFront() {
    guard !isInFront else { return }
    // The first session already has its id: requests made before `start` used it.
    if hadSession { Self.headers.newSession() }
    hadSession = true
    frontSince = CACurrentMediaTime()
    frontSinceWallMs = ExpressFeedEvents.now
    startPending = true
    startTask?.cancel()
    startTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(Self.entryPointWait * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.recordSessionStart()
    }
    isInFront = true
  }

  private func goToBack() {
    guard isInFront else { return }
    // A session too short to have learned its entry point still starts before it ends.
    startTask?.cancel()
    startTask = nil
    if startPending { recordSessionStart() }
    let now = CACurrentMediaTime()
    let durationMs = frontSince.map { Int64((now - $0) * 1000) }
    if let frontSince { frontTotal += now - frontSince }
    frontSince = nil
    isInFront = false
    // Whatever was on screen stops being seen: open take views end here.
    ExpressTakeViews.endAll(endedBy: .appClosed)
    ExpressFeedEvents.shared.recordSessionEnd(sessionID: Self.sessionID, durationMs: durationMs)
    ExpressFeedEvents.shared.flush(reason: ExpressFeedEvents.reasonBackground)
  }

  private func recordSessionStart() {
    guard startPending else { return }
    startPending = false
    var entry = EntryPoint.organic
    if let entryPoint, let entryPointAt, let frontSince,
      entryPointAt >= frontSince - Self.entryPointLead
    {
      entry = entryPoint
    }
    entryPoint = nil
    entryPointAt = nil
    ExpressFeedEvents.shared.recordSessionStart(
      sessionID: Self.sessionID,
      clientTimeMs: frontSinceWallMs,
      entryPoint: entry.rawValue
    )
  }

  /// The app was opened by a notification (`.push`) or a share link (`.shareLink`). Call where
  /// it is handled. Learned after the session start was recorded, it is too late for it.
  public func noteEntryPoint(_ entryPoint: EntryPoint) {
    self.entryPoint = entryPoint
    entryPointAt = CACurrentMediaTime()
  }

  /// Milliseconds the app has spent in front, on a clock that stands still while it is in the
  /// background. Time on screen is measured on it, so a sheet left open while the reader is in
  /// another app doesn't count.
  public var foregroundClockMs: Int64 {
    let running = frontSince.map { CACurrentMediaTime() - $0 } ?? 0
    return Int64((frontTotal + running) * 1000)
  }

  // MARK: Headers (any thread)

  /// The values every Express API request carries, readable from any thread.
  private final class Headers: @unchecked Sendable {
    private let lock = NSLock()
    private var sessionID = UUID().uuidString.lowercased()
    private var deviceID: String?

    var session: String { lock.withLock { sessionID } }

    func newSession() {
      lock.withLock { sessionID = UUID().uuidString.lowercased() }
    }

    /// `ExpressAccount.deviceID`, read once (it's in the Keychain) without the main actor.
    var device: String {
      lock.withLock {
        if let deviceID { return deviceID }
        let id: String
        if let existing = ExpressKeychain.string(for: .deviceID) {
          id = existing
        } else {
          id = UUID().uuidString.lowercased()
          ExpressKeychain.set(id, for: .deviceID)
        }
        deviceID = id
        return id
      }
    }
  }

  private nonisolated static let headers = Headers()

  /// The current session's id: the `X-Session-Id` header and each event's `sessionId`.
  public nonisolated static var sessionID: String { headers.session }

  /// The install id the backend knows this device by (login, referral, push).
  public nonisolated static var deviceID: String { headers.device }

  /// The app's version, e.g. "0.0.304".
  public nonisolated static var appVersion: String? {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  }

  /// Adds `X-Device-Id`, `X-Session-Id` and `X-App-Version` to a request for the Express API
  /// (Android's `FeedSession.applyHeaders`). Requests to any other host are left alone.
  public nonisolated static func applyHeaders(to request: inout URLRequest) {
    guard request.url?.host?.lowercased() == ExpressAPIClient.baseURL.host?.lowercased() else {
      return
    }
    let device = deviceID
    if !device.isEmpty { request.setValue(device, forHTTPHeaderField: "X-Device-Id") }
    request.setValue(sessionID, forHTTPHeaderField: "X-Session-Id")
    if let version = appVersion, !version.isEmpty {
      request.setValue(version, forHTTPHeaderField: "X-App-Version")
    }
  }

  // MARK: Context (any thread)

  /// Watches the connection for `network`, from the first time it's asked.
  private nonisolated static let pathMonitor: NWPathMonitor = {
    let monitor = NWPathMonitor()
    monitor.start(queue: DispatchQueue(label: "express.feed-session.network"))
    return monitor
  }()

  /// The connection the app is on: "wifi", "cellular" or "none" (anything else: "other").
  public nonisolated static var network: String {
    let path = pathMonitor.currentPath
    guard path.status == .satisfied else { return "none" }
    if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) { return "wifi" }
    if path.usesInterfaceType(.cellular) { return "cellular" }
    return "other"
  }

  /// The language the app's interface is in, e.g. "en" or "hi".
  public nonisolated static var language: String {
    let identifier = Bundle.main.preferredLocalizations.first ?? Locale.current.identifier
    return Locale(identifier: identifier).language.languageCode?.identifier ?? "en"
  }
}
