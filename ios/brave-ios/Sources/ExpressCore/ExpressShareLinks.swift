// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import os.log

// Share links, after the Android app's `browser_express_share/ShareLinks` and the networking and
// bookkeeping half of `ShareLinkOpener` (browser-express-node docs/share-links-android.md). The
// opening itself, which needs the browser, is `BVC+ExpressShareLinks.swift`.

/// The links a shared take or post travels as (Android's `ShareLinks`).
/// `https://www.getugc.app/t/<postId>?take=<commentId>&by=<userId>` opens an app-like web page for
/// people without the app, and the post in the app for people with it. The old
/// `/view?id=<takeId>` links still open in the app too.
public enum ExpressShareLinks {
  /// The host links are made on, the website's (Android's `ShareLinks.HOST`).
  public static var host: String { ExpressReferralLink.host }

  /// What a share link points at (Android's `ShareLinks.Target`).
  public struct Target: Equatable, Sendable {
    /// The post. Nil only for an old `/view?id=` link, which names just the take.
    public let postID: String?
    /// The shared take, a reply at any depth included; nil when a post was shared.
    public let takeID: String?
    /// Who shared it, when they were signed in.
    public let byUserID: String?

    public init(postID: String?, takeID: String?, byUserID: String?) {
      self.postID = postID
      self.takeID = takeID
      self.byUserID = byUserID
    }
  }

  /// Whether `value` is a Mongo id, the only kind of id the links carry.
  public static func isID(_ value: String?) -> Bool {
    guard let value, value.utf8.count == 24 else { return false }
    return value.unicodeScalars.allSatisfy { $0.properties.isASCIIHexDigit }
  }

  /// The link to a take (replies included) under `postID`; nil unless both are ids.
  public static func forTake(postID: String?, takeID: String?, by sharerID: String?) -> URL? {
    guard isID(postID), isID(takeID), let postID else { return nil }
    return build(postID: postID, takeID: takeID, by: sharerID)
  }

  /// The link to a post; nil unless `postID` is an id.
  public static func forPost(_ postID: String?, by sharerID: String?) -> URL? {
    guard isID(postID), let postID else { return nil }
    return build(postID: postID, takeID: nil, by: sharerID)
  }

  private static func build(postID: String, takeID: String?, by sharerID: String?) -> URL? {
    var link = URLComponents()
    link.scheme = "https"
    link.host = host
    link.path = "/t/\(postID)"
    var query: [URLQueryItem] = []
    if let takeID { query.append(URLQueryItem(name: "take", value: takeID)) }
    // The page greets the reader with the sharer's name and picture.
    if isID(sharerID) { query.append(URLQueryItem(name: "by", value: sharerID)) }
    link.queryItems = query.isEmpty ? nil : query
    return link.url
  }

  /// Who is sharing: the user id (JWT `_id`) of the stored session, guest or signed in, as
  /// Android's `ReferralHelper.signedInUserId` reads it. Reads the Keychain, so it works off the
  /// main actor; on it, `ExpressAccount.shared.claims?.userID` is the cheaper read.
  public static var storedSharerID: String? {
    guard let token = ExpressKeychain.string(for: .accessToken),
      let userID = ExpressJWT(token: token)?.userID, isID(userID)
    else { return nil }
    return userID
  }

  /// The take or post a website `/t/<postId>` or old `/view?id=<takeId>` link points at, on any
  /// of the website's hosts (Android's `ShareLinks.parse`); nil for any other URL.
  public static func parse(_ url: URL?) -> Target? {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      ExpressReferralLink.isWebsiteHost(url.host)
    else { return nil }
    let path = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func idParameter(_ name: String) -> String? {
      let value = query.first { $0.name == name }?.value
      return isID(value) ? value : nil
    }
    let by = idParameter("by")
    if path.count == 2, path[0] == "t", isID(path[1]) {
      return Target(postID: path[1], takeID: idParameter("take"), byUserID: by)
    }
    if path.count == 1, path[0] == "view", let take = idParameter("id") {
      return Target(postID: nil, takeID: take, byUserID: by)
    }
    return nil
  }
}

// MARK: - Lookup

/// The post a share link opens, as `GET /v1/public/share` describes it (the same answer the web
/// page renders).
public struct ExpressSharedPost: Equatable, Sendable {
  public let postID: String
  /// The post's text as the feed card's caption has it: title, then the rest.
  public let caption: String
  public let posterName: String?
  public let hashtag: String?
  /// The take the comments open on. A shared reply opens on the take it sits under (the stream
  /// holds top-level takes only); nil opens at the top.
  public let anchorTakeID: String?
}

/// Looks a share link up before it opens (Android's `ShareLinkOpener.resolve`).
public enum ExpressShareLookup {
  /// Android's `result` values, as `Share Link Opened` reports them.
  public enum Outcome: String, Sendable {
    case opened
    /// The take is gone; its post opens instead.
    case takeGone = "take_gone"
    /// The post is gone.
    case postGone = "post_gone"
    /// No answer (offline, a server error).
    case failed
  }

  /// A take that's gone opens its post; a post that's gone, or no answer, opens nothing.
  public static func resolve(
    _ target: ExpressShareLinks.Target
  ) async -> (outcome: Outcome, post: ExpressSharedPost?) {
    var lookup = await lookUp(postID: target.postID, takeID: target.takeID)
    var outcome = Outcome.opened
    if lookup.status == 404, target.takeID != nil, target.postID != nil {
      // The take is gone; the post it was under may not be.
      lookup = await lookUp(postID: target.postID, takeID: nil)
      outcome = .takeGone
    }
    if lookup.status == 404 {
      return (.postGone, nil)
    }
    guard let share = lookup.share else { return (.failed, nil) }
    return (outcome, sharedPost(from: share, anchored: outcome == .opened))
  }

  /// What the share answer says about the post, or nil when it names none (Android's `show`
  /// then opens nothing).
  static func sharedPost(from share: [String: Any], anchored: Bool) -> ExpressSharedPost? {
    guard let topic = share["topic"] as? [String: Any], let postID = id(topic["id"]) else {
      return nil
    }
    let poster = topic["poster"] as? [String: Any]
    var anchor: String?
    if anchored, let sharedTake = share["sharedTake"] as? [String: Any] {
      anchor = id(share["rootTakeId"]) ?? id(sharedTake["id"])
    }
    return ExpressSharedPost(
      postID: postID,
      caption: caption(title: text(topic["title"]), summary: text(topic["summary"])),
      posterName: text(poster?["name"]),
      hashtag: text(topic["hashtag"]),
      anchorTakeID: anchor
    )
  }

  /// Untitled, the title is the text's first line and the summary the rest. Titled, the summary
  /// is the whole text, which may begin with the title already.
  static func caption(title: String?, summary: String?) -> String {
    guard let title else { return summary ?? "" }
    guard let summary else { return title }
    return summary.hasPrefix(title) ? summary : title + "\n" + summary
  }

  /// `GET /v1/public/share?post=&take=` (no auth): its status (0 for none) and body when 200.
  private static func lookUp(
    postID: String?,
    takeID: String?
  ) async -> (status: Int, share: [String: Any]?) {
    var query: [(String, String)] = []
    if let postID { query.append(("post", postID)) }
    if let takeID { query.append(("take", takeID)) }
    let client = ExpressAPIClient.shared
    let request = client.makeRequest(path: "public/share", query: query, timeout: 10)
    do {
      let (data, response) = try await client.session.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard status == 200 else { return (status, nil) }
      return (status, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
    } catch {
      Logger.module.error(
        "Express share lookup failed: \(error.localizedDescription, privacy: .public)"
      )
      return (0, nil)
    }
  }

  /// `key`'s string, or nil when it is missing, null or empty.
  private static func text(_ value: Any?) -> String? {
    (value as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  private static func id(_ value: Any?) -> String? {
    let value = text(value)
    return ExpressShareLinks.isID(value) ? value : nil
  }
}

// MARK: - The link waiting to open

/// A share link that arrived before it could open: before there was a session, or while the app
/// was still starting (Android's `ShareLinkOpener` pending link). Kept across launches for 7 days.
public enum ExpressShareLinkPending {
  /// How the link arrived, as `Share Link Opened` reports it (Android's `VIA_*`).
  public enum Via: String, Codable, Sendable {
    /// From outside the app: a universal link, or any web link while UGC is the default browser.
    case appLink = "app_link"
    /// Followed inside one of the app's own tabs.
    case inApp = "in_app"
  }

  private struct Stored: Codable {
    var post: String?
    var take: String?
    var by: String?
    var via: Via
    /// Milliseconds since 1970.
    var at: Double
  }

  private static let key = "express.share_link.pending"
  private static let ttl: TimeInterval = 7 * 24 * 60 * 60

  /// Keeps `target` to open; a newer link replaces an older one.
  public static func save(_ target: ExpressShareLinks.Target, via: Via) {
    let stored = Stored(
      post: target.postID,
      take: target.takeID,
      by: target.byUserID,
      via: via,
      at: Date().timeIntervalSince1970 * 1000
    )
    guard let data = try? JSONEncoder().encode(stored) else { return }
    UserDefaults.standard.set(data, forKey: key)
  }

  /// Whether a link is waiting (one past its 7 days is dropped).
  public static var isWaiting: Bool { read() != nil }

  /// The waiting link, which stops waiting.
  public static func take() -> (target: ExpressShareLinks.Target, via: Via)? {
    guard let stored = read() else { return nil }
    clear()
    let target = ExpressShareLinks.Target(
      postID: stored.post,
      takeID: stored.take,
      byUserID: stored.by
    )
    return (target, stored.via)
  }

  public static func clear() {
    UserDefaults.standard.removeObject(forKey: key)
  }

  private static func read() -> Stored? {
    guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
    if let stored = try? JSONDecoder().decode(Stored.self, from: data) {
      let age = Date().timeIntervalSince1970 - stored.at / 1000
      let named = ExpressShareLinks.isID(stored.post) || ExpressShareLinks.isID(stored.take)
      if named, age >= 0, age < ttl { return stored }
    }
    clear()
    return nil
  }
}

// MARK: - Install attribution

/// iOS's stand-in for Android's share install referrer (`ReferralHelper.handleShareInstall`).
///
/// On Android a share page's install button hands Play `source=share&post=…&take=…&by=…`, so a
/// fresh install knows which take brought it and opens on it. iOS has no install referrer, and
/// this app doesn't read the pasteboard or match fingerprints for it. What it can see is a share
/// link opening the app: someone who installed from a share page usually goes back to the chat
/// and taps the link again. So the first share link that opens the app from outside within a day
/// of installing is reported as the share install, once per install. Like Android, nothing is
/// credited to the sharer on the server; the take itself opens through the link.
public enum ExpressShareInstall {
  private static let notedKey = "express.share_link.install_noted"
  /// How soon after installing a link still counts as the one that brought the install.
  private static let window: TimeInterval = 24 * 60 * 60

  /// A share link opened the app from outside.
  @MainActor
  public static func noteLinkOpened(_ target: ExpressShareLinks.Target) {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: notedKey) else { return }
    // Only the first link after installing is looked at.
    defaults.set(true, forKey: notedKey)
    guard let installedAt = installDate, Date().timeIntervalSince(installedAt) < window else {
      return
    }
    ExpressAnalytics.shared.capture(
      "referral_app_share_install",
      [
        "source": "app_link",
        "post_id": target.postID,
        "take_id": target.takeID,
        "by": target.byUserID,
      ]
    )
  }

  /// When the app was installed: its Library folder is made then (and again on a reinstall).
  private static var installDate: Date? {
    guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
    else { return nil }
    return try? library.resourceValues(forKeys: [.creationDateKey]).creationDate
  }
}
