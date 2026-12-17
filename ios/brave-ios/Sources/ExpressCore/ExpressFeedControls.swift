// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import os.log

/// The reader's feed controls (browser-express-node docs/feed-events.md, "Reader controls"),
/// after Android's `FeedControls`: muted topics and hashtags, and "Reset my feed". The server
/// keeps them per account when signed in, else per device, and honours them from the next feed
/// page.
///
/// The app keeps its own copy of the mutes too, so cards already loaded can go at once and a
/// page that was on its way when the reader muted leaves them out. Every answer from the server
/// replaces that copy. In a dry run the copy changes but mutes and resets aren't sent.
@MainActor
public final class ExpressFeedControls: ObservableObject {
  public static let shared = ExpressFeedControls()

  /// What the server says the reader has muted, and what can be muted.
  public struct State: Equatable, Sendable {
    public var mutedTopics: [String]
    public var mutedHashtags: [String]
    /// Every topic a reader can mute (the post categories).
    public var topics: [String]
  }

  private enum Keys {
    static let topics = "express.feed_controls.muted_topics"
    static let hashtags = "express.feed_controls.muted_hashtags"
  }

  /// Lower-case topics and normalized hashtags the reader muted, as this device knows them.
  @Published public private(set) var mutedTopics: Set<String>
  @Published public private(set) var mutedHashtags: Set<String>
  /// Goes up by one on every reset, so a feed that missed it can tell; feeds reload from their
  /// first page when it changes.
  @Published public private(set) var resetCount = 0

  private let defaults = UserDefaults.standard
  private let client: ExpressAPIClient

  init(client: ExpressAPIClient = .shared) {
    self.client = client
    mutedTopics = Set(UserDefaults.standard.stringArray(forKey: Keys.topics) ?? [])
    mutedHashtags = Set(UserDefaults.standard.stringArray(forKey: Keys.hashtags) ?? [])
  }

  // MARK: The local copy

  /// Whether the reader muted `post`'s topic or hashtag.
  public func isMuted(_ post: ExpressPost) -> Bool {
    if let category = post.category, mutedTopics.contains(category.lowercased()) { return true }
    if let hashtag = Self.normalizeHashtag(post.hashtag), mutedHashtags.contains(hashtag) {
      return true
    }
    return false
  }

  /// `value` as the server stores a muted hashtag: letters and digits, lower case, at most 40.
  public nonisolated static func normalizeHashtag(_ value: String?) -> String? {
    guard let value else { return nil }
    // Letters, marks and numbers (`[\p{L}\p{M}\p{N}]`), as on Android and the server.
    var scalars = String.UnicodeScalarView()
    for scalar in value.unicodeScalars {
      switch scalar.properties.generalCategory {
      case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
        .nonspacingMark, .spacingMark, .enclosingMark,
        .decimalNumber, .letterNumber, .otherNumber:
        scalars.append(scalar)
      default:
        break
      }
    }
    let cleaned = String(String(scalars).prefix(40)).lowercased()
    return cleaned.isEmpty ? nil : cleaned
  }

  /// How a topic reads in a sentence: "sports", "India", "cars and bikes".
  public nonisolated static func topicLabel(_ topic: String) -> String {
    switch topic {
    case "india": return "India"
    case "tech": return "tech"
    case "auto": return "cars and bikes"
    default: return topic
    }
  }

  /// A topic as a settings row title: "Sports", "India", "Cars and bikes".
  public nonisolated static func topicTitle(_ topic: String) -> String {
    let label = topicLabel(topic)
    guard let first = label.first else { return label }
    return first.uppercased() + label.dropFirst()
  }

  private func saveLocal() {
    defaults.set(Array(mutedTopics), forKey: Keys.topics)
    defaults.set(Array(mutedHashtags), forKey: Keys.hashtags)
  }

  private func adopt(_ state: State) {
    mutedTopics = Set(state.mutedTopics.map { $0.lowercased() })
    mutedHashtags = Set(state.mutedHashtags.compactMap(Self.normalizeHashtag))
    saveLocal()
  }

  // MARK: Requests

  /// `GET /v1/feed/controls`. Nil when the request failed.
  public func load() async -> State? {
    await request("GET", "controls", body: nil)
  }

  /// Mutes (`muted`) or unmutes a topic, a post category. The local copy changes at once; the
  /// server's answer then replaces it. `completion` gets the controls, nil when the request
  /// failed.
  public func setTopicMuted(
    _ topic: String,
    muted: Bool,
    completion: ((State?) -> Void)? = nil
  ) {
    let value = topic.lowercased()
    if muted {
      mutedTopics.insert(value)
    } else {
      mutedTopics.remove(value)
    }
    saveLocal()
    send("POST", "mute", body: Self.body("topic", value, muted: muted), completion: completion)
  }

  /// Mutes (`muted`) or unmutes a hashtag, given with or without its "#".
  public func setHashtagMuted(
    _ hashtag: String,
    muted: Bool,
    completion: ((State?) -> Void)? = nil
  ) {
    guard let value = Self.normalizeHashtag(hashtag) else { return }
    if muted {
      mutedHashtags.insert(value)
    } else {
      mutedHashtags.remove(value)
    }
    saveLocal()
    send("POST", "mute", body: Self.body("hashtag", value, muted: muted), completion: completion)
  }

  private func send(
    _ method: String,
    _ path: String,
    body: [String: Any],
    completion: ((State?) -> Void)?
  ) {
    Task { @MainActor in
      let state = await request(method, path, body: body)
      completion?(state)
    }
  }

  /// `POST /v1/feed/reset`: the server forgets what the feed learned about the reader; mutes
  /// and not-interested stories stay. On success every feed loads again from its first page.
  /// Returns whether it worked.
  public func reset() async -> Bool {
    let ok = await request("POST", "reset", body: [:]) != nil
    if ok { resetCount += 1 }
    return ok
  }

  private static func body(_ field: String, _ value: String, muted: Bool) -> [String: Any] {
    var body: [String: Any] = [field: value]
    if !muted { body["muted"] = false }
    return body
  }

  /// The answer when it was `success: true`, else nil. A reset answers without lists; anything
  /// else updates the local copy.
  private func request(_ method: String, _ path: String, body: [String: Any]?) async -> State? {
    if method == "POST", ExpressDebug.isDryRun {
      let description = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        .flatMap { String(data: $0, encoding: .utf8) } ?? ""
      Logger.module.info(
        "Express dry run: skipped POST feed/\(path, privacy: .public) \(description, privacy: .public)"
      )
      return State(
        mutedTopics: mutedTopics.sorted(),
        mutedHashtags: mutedHashtags.sorted(),
        topics: []
      )
    }
    let token = ExpressAccount.shared.validAccessToken
    let request = client.makeRequest(
      path: "feed/\(path)",
      method: method,
      authorization: token.map { .raw($0) } ?? .none,
      body: method == "POST" ? body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } : nil,
      timeout: 15
    )
    let object: [String: Any]
    do {
      let (data, response) = try await client.session.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard (200..<300).contains(status) else {
        Logger.module.error(
          "Express \(method, privacy: .public) feed/\(path, privacy: .public) failed: HTTP \(status, privacy: .public)"
        )
        return nil
      }
      guard let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
        parsed["success"] as? Bool == true
      else { return nil }
      object = parsed
    } catch {
      Logger.module.error(
        "Express \(method, privacy: .public) feed/\(path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
      )
      return nil
    }
    let state = State(
      mutedTopics: Self.strings(object["mutedTopics"]),
      mutedHashtags: Self.strings(object["mutedHashtags"]),
      topics: Self.strings(object["topics"])
    )
    if object["mutedTopics"] != nil { adopt(state) }
    return state
  }

  private static func strings(_ value: Any?) -> [String] {
    ((value as? [Any]) ?? []).compactMap {
      let string = ($0 as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
      return string.isEmpty ? nil : string
    }
  }
}
