// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import os.log

// Social search (Android's `browser_express_search`, design handoff "search results"): on a
// default search engine's results page the Comments button shows what UGC has for that search.
// One call per search (`GET /v1/search/ugc?q=`) decides the button's state and which of four
// results pages opens.

/// A range of a string as UTF-16 offsets, `start` inclusive, `end` exclusive (the server's
/// `{start, end}` spans).
public struct ExpressTextSpan: Decodable, Hashable, Sendable {
  public let start: Int
  public let end: Int

  public init(start: Int, end: Int) {
    self.start = start
    self.end = end
  }

  enum CodingKeys: String, CodingKey { case start, end }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    start = c.lenientInt(.start) ?? -1
    end = c.lenientInt(.end) ?? -1
  }

  /// The span as a range of `text`, or nil when it falls outside it.
  public func range(in text: String) -> Range<String.Index>? {
    let utf16 = text.utf16
    guard start >= 0, end > start, end <= utf16.count,
      let lower = utf16.index(utf16.startIndex, offsetBy: start, limitedBy: utf16.endIndex),
      let upper = utf16.index(utf16.startIndex, offsetBy: end, limitedBy: utf16.endIndex),
      let from = lower.samePosition(in: text), let to = upper.samePosition(in: text)
    else { return nil }
    return from..<to
  }
}

/// A real author shown on the button's chip or the composer's faces. Public profiles only; the
/// server leaves out blocked and hidden ones.
public struct ExpressSearchAvatar: Decodable, Hashable, Sendable {
  public let userID: String
  public let username: String
  public let avatar: String?

  enum CodingKeys: String, CodingKey { case userId, username, avatar }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    guard let id = c.lenientString(.userId), let name = c.lenientString(.username) else {
      throw DecodingError.dataCorruptedError(
        forKey: .userId,
        in: c,
        debugDescription: "Avatar without userId or username"
      )
    }
    userID = id
    username = name
    avatar = c.lenientString(.avatar)
  }

  /// The profile picture, or one of the default faces picked from the user id.
  public var faceURL: URL? { ExpressAvatar.resolve(avatar, seed: userID) }
}

/// What UGC has for one web search (spec/01's `SearchUGC`).
public struct ExpressSearchUGC: Decodable {
  public enum Case: String, Sendable {
    /// One existing post matches with high confidence (case 2).
    case exact
    /// No exact post, but takes about the search compile from several posts (case 1).
    case compiled
    /// Nothing exact; posts match parts of the search (case 3).
    case partial
    /// Nothing in UGC relates (case 4).
    case none
  }

  public let searchCase: Case
  /// The user's search as the server read it, shown verbatim.
  public let query: String
  /// Takes available (0 for `none`).
  public let total: Int
  /// For the 6a count-up and the unseen dot.
  public let newSinceLastVisit: Int
  /// Where the 6a count-up starts from.
  public let lastSeenTotal: Int
  /// 0–2: taps through the 3a fan so far, per user. 3a plays while this is below 2.
  public let firstSearchEngagements: Int
  /// Three authors of the fan's takes, for its chip (none the reader blocked).
  public var buttonAvatars: [ExpressSearchAvatar] {
    allButtonAvatars.filter { !ExpressModeration.isBlocked(userID: $0.userID) }
  }
  /// Five public takes for the 3a fan.
  public var fanTakes: [ExpressComment] { ExpressModeration.visible(allFanTakes) }
  /// The search words that matched, for the markers on captions.
  public let matchedWords: [String]

  // Case 2 (exact).
  public let exactPost: ExpressPost?
  public var exactTakes: [ExpressComment] { ExpressModeration.visible(allExactTakes) }
  /// How far the reader got in the post's takes last time (1-based; 0 for none).
  public let lastSeenIndex: Int
  /// The post was made through Start conversation (spec/04 "New conversation variant").
  public let newConversation: Bool
  /// The user id of whoever started that conversation.
  public let startedBy: String?

  // Case 1 (compiled).
  public var compiledTakes: [ExpressComment] { ExpressModeration.visible(allCompiledTakes) }
  /// The topic for "MORE ON #Topic", without "#".
  public let topicHashtag: String?
  /// Cases 1 and 2: the "MORE ON" sheet.
  public let morePosts: [ExpressPost]

  // Case 3 (partial).
  public let partialPosts: [ExpressPost]
  /// Which parts of `query` matched (underlined in the hero title).
  public let queryMatches: [ExpressTextSpan]
  /// The top partial match's dominant colour, "#RRGGBB"; the client keeps it light enough.
  public let topTint: String?

  // Cases 3 and 4.
  /// Real users active around this search, for the composer's faces (emoji only below 3).
  public var composerAvatars: [ExpressSearchAvatar] {
    allComposerAvatars.filter { !ExpressModeration.isBlocked(userID: $0.userID) }
  }

  // As the server sent them. The takes and faces above leave out what the reader reported and
  // whoever they blocked, as of each read (`ExpressModeration`), so an answer cached before a
  // block shows without them.
  private let allButtonAvatars: [ExpressSearchAvatar]
  private let allFanTakes: [ExpressComment]
  private let allExactTakes: [ExpressComment]
  private let allCompiledTakes: [ExpressComment]
  private let allComposerAvatars: [ExpressSearchAvatar]

  // Case 4 (none).
  public let trending: [ExpressPost]

  /// When this answer arrived (it stands in for a new call for a minute).
  public let loadedAt: Date

  public var isHit: Bool { searchCase == .exact || searchCase == .compiled }

  /// The takes a stream opened from the hero plays: the post's for case 2, the compiled ones
  /// for case 1.
  public var streamTakes: [ExpressComment] {
    searchCase == .exact ? exactTakes : compiledTakes
  }

  enum CodingKeys: String, CodingKey {
    case searchCase, query, total, newSinceLastVisit, lastSeenTotal, firstSearchEngagements
    case buttonAvatars, fanTakes, matchedWords, exact, compiled, partial, none
  }

  enum ExactKeys: String, CodingKey {
    case post, takes, lastSeenIndex, newConversation, startedBy, morePosts
  }
  enum CompiledKeys: String, CodingKey { case takes, topic, morePosts }
  enum TopicKeys: String, CodingKey { case hashtag }
  enum PartialKeys: String, CodingKey { case posts, matchedTerms, topTint, composerAvatars }
  enum NoneKeys: String, CodingKey { case trending, composerAvatars }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let rawCase = c.lenientString(.searchCase).flatMap(Case.init(rawValue:)) ?? .none
    searchCase = rawCase
    query = c.lenientString(.query) ?? ""
    total = max(0, c.lenientInt(.total) ?? 0)
    newSinceLastVisit = max(0, c.lenientInt(.newSinceLastVisit) ?? 0)
    lastSeenTotal = max(0, c.lenientInt(.lastSeenTotal) ?? 0)
    firstSearchEngagements = min(2, max(0, c.lenientInt(.firstSearchEngagements) ?? 0))
    allButtonAvatars = c.lossyArray(ExpressSearchAvatar.self, .buttonAvatars)
    allFanTakes = c.lossyArray(ExpressComment.self, .fanTakes)
    matchedWords = ((try? c.decodeIfPresent([String].self, forKey: .matchedWords)) ?? [])
      .filter { !$0.isEmpty }

    let exact = rawCase == .exact ? try? c.nestedContainer(keyedBy: ExactKeys.self, forKey: .exact) : nil
    exactPost = exact.flatMap { try? $0.decodeIfPresent(ExpressPost.self, forKey: .post) }
    allExactTakes = exact?.lossyArray(ExpressComment.self, .takes) ?? []
    lastSeenIndex = max(0, exact?.lenientInt(.lastSeenIndex) ?? 0)
    newConversation = exact?.lenientBool(.newConversation) ?? false
    startedBy = exact?.lenientString(.startedBy)

    let compiled =
      rawCase == .compiled ? try? c.nestedContainer(keyedBy: CompiledKeys.self, forKey: .compiled) : nil
    allCompiledTakes = compiled?.lossyArray(ExpressComment.self, .takes) ?? []
    let hashtag = (try? compiled?.nestedContainer(keyedBy: TopicKeys.self, forKey: .topic))?
      .lenientString(.hashtag)?
      .replacingOccurrences(of: "#", with: "")
    topicHashtag = (hashtag?.isEmpty ?? true) ? nil : hashtag
    morePosts =
      exact?.lossyArray(ExpressPost.self, .morePosts)
      ?? compiled?.lossyArray(ExpressPost.self, .morePosts) ?? []

    let partial =
      rawCase == .partial ? try? c.nestedContainer(keyedBy: PartialKeys.self, forKey: .partial) : nil
    let none = try? c.nestedContainer(keyedBy: NoneKeys.self, forKey: .none)
    partialPosts = partial?.lossyArray(ExpressPost.self, .posts) ?? []
    let queryLength = query.utf16.count
    queryMatches = (partial?.lossyArray(ExpressTextSpan.self, .matchedTerms) ?? [])
      .filter { $0.start >= 0 && $0.end > $0.start && $0.end <= queryLength }
    topTint = partial?.lenientString(.topTint)
    allComposerAvatars =
      partial?.lossyArray(ExpressSearchAvatar.self, .composerAvatars)
      ?? none?.lossyArray(ExpressSearchAvatar.self, .composerAvatars) ?? []
    trending = rawCase == .none ? none?.lossyArray(ExpressPost.self, .trending) ?? [] : []
    loadedAt = Date()
  }
}

extension KeyedDecodingContainer {
  /// The array at `key` with undecodable elements skipped; empty when it is missing.
  func lossyArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
    guard var array = try? nestedUnkeyedContainer(forKey: key) else { return [] }
    var out: [T] = []
    while !array.isAtEnd {
      if let element = try? array.decode(T.self) {
        out.append(element)
      } else if (try? array.decode(SkippedElement.self)) == nil {
        break
      }
    }
    return out
  }
}

/// The client for `https://api.browser.express/v1/search` (Android's `SearchUgcClient`): answers
/// are cached for a minute and one call is shared by everyone asking for the same search.
@MainActor
public final class ExpressSearchClient {
  public static let shared = ExpressSearchClient()

  /// How a load ended.
  public enum LoadResult {
    case loaded(ExpressSearchUGC)
    /// `offline`: the device has no connection, rather than the call failing.
    case failed(offline: Bool)
    /// The server has AI search switched off. The app's switch is already off; the caller goes
    /// back to the page's own comments.
    case disabled
  }

  /// How Start conversation ended.
  public enum ConversationResult {
    /// The search's conversation; `created` false when someone had started it already.
    case started(postID: String, post: ExpressPost?, created: Bool)
    case failed(String)
  }

  /// How long an answer stands in for a new call (the button's counts move slowly).
  static let cacheLifetime: TimeInterval = 60

  private var cache: [String: ExpressSearchUGC] = [:]
  private var inFlight: [String: Task<LoadResult, Never>] = [:]
  private let session: URLSession

  init(session: URLSession = .shared) {
    self.session = session
  }

  /// Whether AI search is on (`GET /v1/public/config` `enableAiSearch`, or the last search
  /// answer that said otherwise).
  public static var isEnabled: Bool { ExpressRemoteConfigStore.current.enableAiSearch }

  /// The same search however it was typed, as the server keys it.
  public nonisolated static func key(_ query: String) -> String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
      .lowercased()
  }

  /// A recent answer for `query`, or nil.
  public func cached(_ query: String) -> ExpressSearchUGC? {
    let k = Self.key(query)
    guard let hit = cache[k] else { return nil }
    if Date().timeIntervalSince(hit.loadedAt) > Self.cacheLifetime {
      cache[k] = nil
      return nil
    }
    return hit
  }

  /// Forgets the answer for `query`: the next load asks the server.
  public func invalidate(_ query: String) {
    cache[Self.key(query)] = nil
  }

  /// What UGC has for `query`: the cached answer, else one call shared by every asker.
  public func load(_ query: String) async -> LoadResult {
    if let hit = cached(query) { return .loaded(hit) }
    let k = Self.key(query)
    if let running = inFlight[k] { return await running.value }
    let task = Task<LoadResult, Never> { [weak self] in
      guard let self else { return .failed(offline: false) }
      let outcome = await self.request(
        "GET",
        path: "search/ugc",
        query: [("q", query)],
        body: nil
      )
      switch outcome {
      case .json(let json, let data):
        if Self.isDisabled(json) {
          ExpressRemoteConfigStore.setAiSearchEnabled(false)
          self.cache.removeAll()
          return .disabled
        }
        guard (json["success"] as? Bool) == true,
          let answer = try? JSONDecoder().decode(ExpressSearchUGC.self, from: data)
        else { return .failed(offline: false) }
        self.cache[k] = answer
        return .loaded(answer)
      case .failure(let offline):
        return .failed(offline: offline)
      }
    }
    inFlight[k] = task
    let result = await task.value
    inFlight[k] = nil
    return result
  }

  /// The user tapped Comments or "Watch the reactions" after a first-search fan started.
  public func reportEngaged() {
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped POST search/ugc/engaged")
      return
    }
    Task { _ = await request("POST", path: "search/ugc/engaged", body: [:]) }
  }

  /// The user opened the results for `query` at `total` takes, and (exact post) got to take
  /// `takeIndex` (1-based, 0 for none) of `postID`. The dot and count-up start from here next
  /// time.
  public func reportSeen(query: String, total: Int, postID: String?, takeIndex: Int) {
    invalidate(query)
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped POST search/ugc/seen")
      return
    }
    var body: [String: Any] = ["q": query, "total": total]
    if let postID { body["postId"] = postID }
    if takeIndex > 0 { body["takeIndex"] = takeIndex }
    Task { _ = await request("POST", path: "search/ugc/seen", body: body) }
  }

  /// Starts (or finds) the conversation titled `query` (`POST /v1/search/conversation`). Needs
  /// a signed-in or guest account.
  public func startConversation(query: String) async -> ConversationResult {
    defer { invalidate(query) }
    if ExpressDebug.isDryRun {
      Logger.module.info("Express dry run: skipped POST search/conversation")
      return .failed("Dry run: nothing was posted.")
    }
    let outcome = await request("POST", path: "search/conversation", body: ["q": query])
    guard case .json(let json, let data) = outcome else {
      return .failed("Could not start the conversation")
    }
    if Self.isDisabled(json) { ExpressRemoteConfigStore.setAiSearchEnabled(false) }
    struct Response: Decodable { let post: ExpressPost? }
    let post = (try? JSONDecoder().decode(Response.self, from: data))?.post
    let postJSON = json["post"] as? [String: Any]
    let postID = post?.id ?? (postJSON?["_id"] as? String) ?? ""
    guard !postID.isEmpty else {
      let error = (json["error"] as? String) ?? ""
      return .failed(error.isEmpty ? "Could not start the conversation" : error)
    }
    return .started(postID: postID, post: post, created: (json["created"] as? Bool) ?? true)
  }

  // MARK: - Requests

  private enum Outcome {
    /// The body as JSON (also for error statuses, so `enabled` and `error` are read).
    case json([String: Any], Data)
    case failure(offline: Bool)
  }

  /// The server answered with AI search switched off (`enabled: false`).
  private static func isDisabled(_ json: [String: Any]) -> Bool {
    (json["enabled"] as? Bool) == false
  }

  private func request(
    _ method: String,
    path: String,
    query: [(String, String)] = [],
    body: [String: Any]?
  ) async -> Outcome {
    let token = ExpressAccount.shared.validAccessToken
    var request = ExpressAPIClient.shared.makeRequest(
      path: path,
      query: query,
      method: method,
      authorization: token.map { .raw($0) } ?? .none,
      body: body.flatMap { try? JSONSerialization.data(withJSONObject: $0) },
      timeout: 15
    )
    // `makeRequest` adds the install, session and app version (`ExpressFeedSession`), so first-search
    // taps and visits are kept against the same session as the feed's, as on Android.
    do {
      let (data, response) = try await session.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        Logger.module.error("Express search \(path, privacy: .public) returned \(status) without JSON")
        return .failure(offline: false)
      }
      if !(200..<300).contains(status) {
        Logger.module.error(
          "Express search \(path, privacy: .public) returned \(status): \((json["error"] as? String) ?? "", privacy: .public)"
        )
      }
      return .json(json, data)
    } catch let error as URLError {
      let offline = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed]
        .contains(error.code)
      return .failure(offline: offline)
    } catch {
      return .failure(offline: false)
    }
  }
}
