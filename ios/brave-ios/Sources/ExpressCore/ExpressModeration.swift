// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Combine
import Foundation
import os.log

// Reporting takes, blocking people and deleting the account, which the App Store asks of apps
// with user content (guidelines 1.2 and 5.1.1(v)).
//
// What the reader reports or blocks goes off their screens at once and stays off on this device,
// whether or not the server has heard: a write that fails (no account yet, no connection, a
// server that doesn't have the route yet) waits here and goes again on the next sync, for up to
// two weeks. Dry runs change the screens only and never queue anything.

/// The app's legal pages, in one place.
public enum ExpressLegalLinks {
  public static let termsOfUse = URL(string: "https://www.getugc.app/terms-and-conditions")!
  public static let privacyPolicy = URL(string: "https://www.getugc.app/privacy-policy")!
  /// Community guidelines and how to report a problem: part of the terms for now.
  public static let communityGuidelines = termsOfUse
}

/// Why a take is reported (`POST comment/{id}/report` `reason`).
public enum ExpressReportReason: String, CaseIterable, Identifiable, Sendable {
  case spam
  case harassment
  case hate
  case sexual
  case violence
  case selfHarm = "self_harm"
  case misinformation
  case other

  public var id: String { rawValue }

  /// The reason in plain words, for the report sheet.
  public var title: String {
    switch self {
    case .spam: return "Spam"
    case .harassment: return "Harassment or bullying"
    case .hate: return "Hate speech"
    case .sexual: return "Nudity or sexual content"
    case .violence: return "Violence or threats"
    case .selfHarm: return "Self-harm"
    case .misinformation: return "False information"
    case .other: return "Something else"
    }
  }

  /// The longest `details` the server takes.
  public static let maxDetailsLength = 500
}

/// Someone the reader blocked (`GET user/blocked` items).
public struct ExpressBlockedUser: Codable, Hashable, Identifiable, Sendable {
  public let id: String
  public var username: String?
  public var avatar: String?

  public init(id: String, username: String?, avatar: String?) {
    self.id = id
    self.username = username
    self.avatar = avatar
  }

  /// Their picture, or one of the default faces picked from their id.
  public var avatarURL: URL? { ExpressAvatar.resolve(avatar, seed: id) }
}

/// How a moderation write went.
public enum ExpressModerationOutcome: Equatable, Sendable {
  /// The server has it.
  case done
  /// Dry run: nothing was sent.
  case skipped
  /// 404: the server doesn't have the route (yet), or the thing is gone.
  case unavailable
  /// Any other answer, or none; the server's message when it sent one.
  case failed(String?)
}

// MARK: - API

extension ExpressAPIClient {
  /// `POST comment/{id}/report {reason, details}` (a write).
  public func reportComment(
    id: String,
    reason: ExpressReportReason,
    details: String?,
    accessToken: String
  ) async -> ExpressModerationOutcome {
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped POST comment/report")
      return .skipped
    }
    var body: [String: Any] = ["reason": reason.rawValue]
    if let details = details?.trimmingCharacters(in: .whitespacesAndNewlines), !details.isEmpty {
      body["details"] = String(details.prefix(ExpressReportReason.maxDetailsLength))
    }
    return await moderationWrite(
      path: "comment/\(id)/report",
      method: "POST",
      body: body,
      accessToken: accessToken
    )
  }

  /// `PUT user/blocked/{userId}` (a write).
  public func blockUser(id: String, accessToken: String) async -> ExpressModerationOutcome {
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped PUT user/blocked")
      return .skipped
    }
    return await moderationWrite(path: "user/blocked/\(id)", method: "PUT", accessToken: accessToken)
  }

  /// `DELETE user/blocked/{userId}` (a write).
  public func unblockUser(id: String, accessToken: String) async -> ExpressModerationOutcome {
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped DELETE user/blocked")
      return .skipped
    }
    return await moderationWrite(path: "user/blocked/\(id)", method: "DELETE", accessToken: accessToken)
  }

  /// `DELETE user/me` (a write): the account, its personal data and its comments, for good.
  public func deleteAccount(accessToken: String) async -> ExpressModerationOutcome {
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped DELETE user/me")
      return .skipped
    }
    return await moderationWrite(path: "user/me", method: "DELETE", accessToken: accessToken, timeout: 30)
  }

  /// `GET user/blocked` (a read, so it runs in dry runs too). Throws `.http(404, …)` while the
  /// server doesn't have the route.
  public func fetchBlockedUsers(accessToken: String) async throws -> [ExpressBlockedUser] {
    let request = makeRequest(path: "user/blocked", authorization: .bearer(accessToken), timeout: 15)
    let json = try await sendForJSON(request)
    guard json["success"] as? Bool == true else {
      throw ExpressAPIError.server((json["error"] as? String) ?? "Couldn't load blocked accounts")
    }
    let items = json["data"] as? [[String: Any]] ?? []
    return items.compactMap { item in
      guard let id = (item["_id"] as? String).nonEmptyValue else { return nil }
      return ExpressBlockedUser(
        id: id,
        username: (item["username"] as? String).nonEmptyValue,
        avatar: (item["avatar"] as? String).nonEmptyValue
      )
    }
  }

  private func moderationWrite(
    path: String,
    method: String,
    body: [String: Any]? = nil,
    accessToken: String,
    timeout: TimeInterval = 15
  ) async -> ExpressModerationOutcome {
    let request = makeRequest(
      path: path,
      method: method,
      authorization: .bearer(accessToken),
      body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) },
      timeout: timeout
    )
    do {
      let json = try await sendForJSON(request)
      if json["success"] as? Bool == true { return .done }
      return .failed((json["error"] as? String) ?? (json["message"] as? String))
    } catch ExpressAPIError.http(let code, let message) {
      Logger.module.error(
        "Express moderation \(method, privacy: .public) returned \(code): \(message ?? "", privacy: .public)"
      )
      return code == 404 ? .unavailable : .failed(message)
    } catch {
      Logger.module.error(
        "Express moderation \(method, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
      )
      return .failed(nil)
    }
  }
}

// MARK: - What's hidden

/// The hidden people and takes, readable from any thread: comments are decoded off the main
/// actor, and dropped there.
final class ExpressHiddenContent: @unchecked Sendable {
  private let lock = NSLock()
  private var blockedUserIDs: Set<String> = []
  private var reportedIDs: Set<String> = []
  private var ownUserID: String?

  func set(blockedUserIDs: Set<String>, reportedIDs: Set<String>) {
    lock.lock()
    defer { lock.unlock() }
    self.blockedUserIDs = blockedUserIDs
    self.reportedIDs = reportedIDs
  }

  func setOwnUserID(_ id: String?) {
    lock.lock()
    defer { lock.unlock() }
    ownUserID = id
  }

  /// The author is blocked, or the reader reported it (by its own id or, for a copy of a YouTube
  /// comment, YouTube's). The reader's own comments never are.
  func isHidden(_ comment: ExpressComment) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if blockedUserIDs.isEmpty && reportedIDs.isEmpty { return false }
    let author = comment.user?.id
    if let author, author == ownUserID { return false }
    if let author, blockedUserIDs.contains(author) { return true }
    if reportedIDs.contains(comment.id) { return true }
    if let youtubeID = comment.youtubeId, reportedIDs.contains(youtubeID) { return true }
    return false
  }

  func isBlocked(userID: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return blockedUserIDs.contains(userID)
  }
}

// MARK: - Store

/// The reader's blocks and reports on this device, kept in step with the server.
@MainActor
public final class ExpressModeration: ObservableObject {
  public static let shared = ExpressModeration()

  /// Newest first.
  @Published public private(set) var blockedUsers: [ExpressBlockedUser] = []
  /// Goes up with every change to what's hidden, so open screens drop what is hidden now.
  @Published public private(set) var revision = 0

  nonisolated private static let hidden = ExpressHiddenContent()

  /// Whether `comment` is hidden from the reader (its author blocked, or it reported). Safe on
  /// any thread.
  public nonisolated static func isHidden(_ comment: ExpressComment) -> Bool {
    hidden.isHidden(comment)
  }

  /// `comments` without the hidden ones. Safe on any thread.
  public nonisolated static func visible(_ comments: [ExpressComment]) -> [ExpressComment] {
    comments.filter { !hidden.isHidden($0) }
  }

  /// Whether the reader blocked this user. Safe on any thread.
  public nonisolated static func isBlocked(userID: String?) -> Bool {
    guard let userID else { return false }
    return hidden.isBlocked(userID: userID)
  }

  /// The same as the static `isHidden`, for views holding the store.
  public func isHidden(_ comment: ExpressComment) -> Bool { Self.isHidden(comment) }

  // MARK: State

  private struct PendingReport: Codable {
    let commentID: String
    let reason: String
    let details: String?
    let since: Date
  }

  private struct Stored: Codable {
    var blocked: [ExpressBlockedUser] = []
    /// Oldest first, capped at `maxReported`.
    var reported: [String] = []
    var pendingReports: [PendingReport] = []
    /// Blocks and unblocks the server hasn't confirmed, with when they were made.
    var pendingBlocks: [String: Date] = [:]
    var pendingUnblocks: [String: Date] = [:]
  }

  private static let storageKey = "express.moderation"
  private static let maxReported = 2000
  private static let maxPendingReports = 50
  /// A write still waiting after this long is dropped (the local effect stays).
  private static let pendingLifetime: TimeInterval = 14 * 24 * 60 * 60
  private static let syncInterval: TimeInterval = 30 * 60

  private var stored: Stored
  private let account: ExpressAccount
  private let client: ExpressAPIClient
  private var accountCancellable: AnyCancellable?
  private var syncTask: Task<Void, Never>?
  private var lastSync: Date?

  private init() {
    account = .shared
    client = .shared
    if let data = UserDefaults.standard.data(forKey: Self.storageKey),
      let decoded = try? JSONDecoder().decode(Stored.self, from: data)
    {
      stored = decoded
    } else {
      stored = Stored()
    }
    blockedUsers = stored.blocked
    Self.hidden.setOwnUserID(account.claims?.userID)
    publishHidden(bump: false)
    // A new account (a guest made, a sign-in) gets what waited without one, and its own list.
    accountCancellable = account.$accessToken
      .dropFirst()
      .removeDuplicates()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        Self.hidden.setOwnUserID(self.account.claims?.userID)
        self.lastSync = nil
        self.sync()
      }
  }

  // MARK: Reporting

  /// Reports a take: it goes off the reader's screens at once, then the report is sent (or
  /// waits for an account or the server). `sendingID` is the id the server knows it by; a copy
  /// of a YouTube comment is hidden under YouTube's id too.
  @discardableResult
  public func report(
    _ comment: ExpressComment,
    sendingID: String,
    reason: ExpressReportReason,
    details: String?
  ) async -> ExpressModerationOutcome {
    var ids = [comment.id, sendingID]
    if let youtubeID = comment.youtubeId { ids.append(youtubeID) }
    for id in ids where !stored.reported.contains(id) {
      stored.reported.append(id)
    }
    if stored.reported.count > Self.maxReported {
      stored.reported.removeFirst(stored.reported.count - Self.maxReported)
    }
    save()
    publishHidden(bump: true)

    // A dry run hides it here and never sends it, now or later.
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped POST comment/report")
      return .skipped
    }
    let trimmed = details?.trimmingCharacters(in: .whitespacesAndNewlines)
    let shownDetails =
      (trimmed?.isEmpty ?? true) ? nil : trimmed.map { String($0.prefix(ExpressReportReason.maxDetailsLength)) }
    guard let token = account.validAccessToken else {
      queue(PendingReport(commentID: sendingID, reason: reason.rawValue, details: shownDetails, since: Date()))
      return .failed(nil)
    }
    let outcome = await client.reportComment(
      id: sendingID,
      reason: reason,
      details: shownDetails,
      accessToken: token
    )
    if outcome != .done {
      queue(PendingReport(commentID: sendingID, reason: reason.rawValue, details: shownDetails, since: Date()))
    }
    return outcome
  }

  private func queue(_ report: PendingReport) {
    stored.pendingReports.removeAll { $0.commentID == report.commentID }
    stored.pendingReports.append(report)
    if stored.pendingReports.count > Self.maxPendingReports {
      stored.pendingReports.removeFirst(stored.pendingReports.count - Self.maxPendingReports)
    }
    save()
  }

  // MARK: Blocking

  /// Blocks a user: their takes and replies go off the reader's screens at once, then the block
  /// is sent (or waits for an account or the server).
  @discardableResult
  public func block(userID: String, username: String?, avatar: String?) async -> ExpressModerationOutcome {
    guard userID != account.claims?.userID else { return .failed(nil) }
    stored.blocked.removeAll { $0.id == userID }
    stored.blocked.insert(ExpressBlockedUser(id: userID, username: username, avatar: avatar), at: 0)
    stored.pendingUnblocks[userID] = nil
    // A dry run blocks here only, and never sends it, now or later.
    if !ExpressDebug.isDryRun { stored.pendingBlocks[userID] = Date() }
    save()
    blockedUsers = stored.blocked
    publishHidden(bump: true)
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped PUT user/blocked")
      return .skipped
    }
    return await sendBlock(userID)
  }

  /// Unblocks a user: their takes show again the next time a list loads.
  @discardableResult
  public func unblock(userID: String) async -> ExpressModerationOutcome {
    stored.blocked.removeAll { $0.id == userID }
    stored.pendingBlocks[userID] = nil
    if !ExpressDebug.isDryRun { stored.pendingUnblocks[userID] = Date() }
    save()
    blockedUsers = stored.blocked
    publishHidden(bump: true)
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped DELETE user/blocked")
      return .skipped
    }
    return await sendUnblock(userID)
  }

  private func sendBlock(_ userID: String) async -> ExpressModerationOutcome {
    guard let token = account.validAccessToken else { return .failed(nil) }
    let outcome = await client.blockUser(id: userID, accessToken: token)
    if outcome == .done {
      stored.pendingBlocks[userID] = nil
      save()
    }
    return outcome
  }

  private func sendUnblock(_ userID: String) async -> ExpressModerationOutcome {
    guard let token = account.validAccessToken else { return .failed(nil) }
    let outcome = await client.unblockUser(id: userID, accessToken: token)
    if outcome == .done {
      stored.pendingUnblocks[userID] = nil
      save()
    }
    return outcome
  }

  // MARK: Sync

  /// Sends what waited and refreshes the blocked list from the server, at most every 30
  /// minutes (straight away after the account changes). Does nothing while signed out.
  public func syncIfStale() {
    if let lastSync, Date().timeIntervalSince(lastSync) < Self.syncInterval { return }
    sync()
  }

  /// Sends what waited, then takes the server's blocked list (keeping blocks it hasn't heard
  /// of yet, and leaving out unblocks it hasn't).
  public func sync() {
    guard syncTask == nil, account.validAccessToken != nil else { return }
    syncTask = Task { @MainActor [weak self] in
      await self?.runSync()
      self?.syncTask = nil
    }
  }

  private func runSync() async {
    guard let token = account.validAccessToken else { return }
    lastSync = Date()
    dropExpiredPending()
    if ExpressDebug.isDryRun {
      // What waits from an earlier, real session keeps waiting for the next one.
      if !stored.pendingReports.isEmpty || !stored.pendingBlocks.isEmpty || !stored.pendingUnblocks.isEmpty {
        Logger.module.info("Express dry run: skipped sending waiting reports and blocks")
      }
    } else {
      await sendPending(token: token)
    }
    await runSyncList(token: token)
  }

  /// Reports, blocks and unblocks that didn't reach the server (no token then, the route not
  /// deployed yet, or offline), oldest first.
  private func sendPending(token: String) async {
    for report in stored.pendingReports {
      guard let reason = ExpressReportReason(rawValue: report.reason) else {
        stored.pendingReports.removeAll { $0.commentID == report.commentID }
        continue
      }
      let outcome = await client.reportComment(
        id: report.commentID,
        reason: reason,
        details: report.details,
        accessToken: token
      )
      if outcome == .done {
        stored.pendingReports.removeAll { $0.commentID == report.commentID }
      }
    }
    for userID in Array(stored.pendingBlocks.keys) { _ = await sendBlock(userID) }
    for userID in Array(stored.pendingUnblocks.keys) { _ = await sendUnblock(userID) }
    save()
  }

  private func runSyncList(token: String) async {
    do {
      let server = try await client.fetchBlockedUsers(accessToken: token)
      // The account may have changed while the list was on its way.
      guard account.validAccessToken == token else { return }
      merge(server)
    } catch {
      // 404 until the server has the route: the list here stands.
      Logger.module.info(
        "Express blocked list not loaded: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  private func merge(_ server: [ExpressBlockedUser]) {
    var merged = server.filter { stored.pendingUnblocks[$0.id] == nil }
    let known = Set(merged.map(\.id))
    // Blocks the server hasn't confirmed stay, first. In a dry run nothing was sent, so every
    // block made here stays.
    let keepAll = ExpressDebug.isDryRun
    let waiting = stored.blocked.filter {
      !known.contains($0.id) && (keepAll || stored.pendingBlocks[$0.id] != nil)
    }
    // The server's copy has the newer name and picture; fill gaps from ours.
    merged = merged.map { user in
      guard let local = stored.blocked.first(where: { $0.id == user.id }) else { return user }
      return ExpressBlockedUser(
        id: user.id,
        username: user.username ?? local.username,
        avatar: user.avatar ?? local.avatar
      )
    }
    merged = waiting + merged
    guard merged != stored.blocked else { return }
    stored.blocked = merged
    save()
    blockedUsers = merged
    publishHidden(bump: true)
  }

  private func dropExpiredPending() {
    let cutoff = Date().addingTimeInterval(-Self.pendingLifetime)
    stored.pendingReports.removeAll { $0.since < cutoff }
    stored.pendingBlocks = stored.pendingBlocks.filter { $0.value >= cutoff }
    stored.pendingUnblocks = stored.pendingUnblocks.filter { $0.value >= cutoff }
  }

  // MARK: Account deletion

  /// Forgets every block and report on this device (the account they belonged to is gone).
  public func clearAll() {
    syncTask?.cancel()
    syncTask = nil
    lastSync = nil
    stored = Stored()
    save()
    blockedUsers = []
    publishHidden(bump: true)
  }

  // MARK: Private

  private func publishHidden(bump: Bool) {
    Self.hidden.set(
      blockedUserIDs: Set(stored.blocked.map(\.id)),
      reportedIDs: Set(stored.reported)
    )
    if bump { revision += 1 }
  }

  private func save() {
    if let data = try? JSONEncoder().encode(stored) {
      UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
  }
}
