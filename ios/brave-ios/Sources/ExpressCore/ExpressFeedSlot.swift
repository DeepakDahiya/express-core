// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import QuartzCore

/// Which response served an item and where in it, after Android's `FeedSlot`: the `requestId`
/// of the feed page or takes page, and the item's `position` in the whole list (0 = first,
/// counted across pages). Every event about the item sends both back, so the server can join it
/// to what it showed.
///
/// Also remembers the feed slot of each post the reader opened from a feed card, for the events
/// the comments sheet sends about that post. A sheet opened any other way (a notification, a
/// share link) finds none and sends its events without one.
public struct ExpressFeedSlot: Hashable, Sendable {
  public let requestID: String
  public let position: Int

  /// The slot, or nil when the response had no request id (an older server).
  public init?(requestID: String?, position: Int) {
    guard let requestID, !requestID.isEmpty, position >= 0 else { return nil }
    self.requestID = requestID
    self.position = position
  }

  // MARK: Opened from the feed

  /// A card tap opens its sheet well within this; a later claim is some other opening.
  private static let openClaimWindow: CFTimeInterval = 10
  private static let maxOpened = 20

  /// Post id and the feed slot it was opened from, newest last.
  @MainActor private static var opened: [(postID: String, slot: ExpressFeedSlot, at: CFTimeInterval)] = []

  /// The reader opened `postID` from its feed card, served at `slot`.
  @MainActor public static func noteOpenedFromFeed(_ postID: String, slot: ExpressFeedSlot?) {
    guard let slot else { return }
    opened.removeAll { $0.postID == postID }
    opened.append((postID, slot, CACurrentMediaTime()))
    if opened.count > maxOpened { opened.removeFirst(opened.count - maxOpened) }
  }

  /// The feed slot `postID`'s comments were just opened from, or nil when they weren't opened
  /// from a feed card. Used up by the call.
  @MainActor public static func claimOpenedFromFeed(_ postID: String?) -> ExpressFeedSlot? {
    guard let postID, let index = opened.firstIndex(where: { $0.postID == postID }) else {
      return nil
    }
    let entry = opened.remove(at: index)
    return CACurrentMediaTime() - entry.at <= openClaimWindow ? entry.slot : nil
  }

  // MARK: Takes

  /// The slot each take of a story was served at, by take id (Android keeps it on the
  /// `Comment`; here the takes response is read as it arrives, in `ExpressAPIClient.send`). A
  /// take from a response without a request id is known as a story's take, without a slot.
  private final class TakeSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var slots: [String: ExpressFeedSlot?] = [:]
    private var order: [String] = []
    private static let limit = 2000

    func note(_ entries: [(String, ExpressFeedSlot?)]) {
      lock.withLock {
        for (id, slot) in entries {
          if slots.updateValue(slot, forKey: id) == nil { order.append(id) }
        }
        if order.count > Self.limit {
          let drop = order.count - Self.limit
          for id in order.prefix(drop) { slots.removeValue(forKey: id) }
          order.removeFirst(drop)
        }
      }
    }

    func slot(_ id: String) -> ExpressFeedSlot? { lock.withLock { slots[id] ?? nil } }
    func contains(_ id: String) -> Bool { lock.withLock { slots[id] != nil } }
  }

  private static let takeSlots = TakeSlots()

  /// The slot the take `takeID` was served at in its story's takes, if known.
  public static func forTake(_ takeID: String?) -> ExpressFeedSlot? {
    guard let takeID else { return nil }
    return takeSlots.slot(takeID)
  }

  /// Whether `takeID` came in a story's own takes (not a take's replies).
  public static func isStoryTake(_ takeID: String?) -> Bool {
    guard let takeID else { return false }
    return takeSlots.contains(takeID)
  }

  /// Records where a story's takes page placed each take. Only a story's own takes (not
  /// replies) carry slots, as on Android.
  static func noteTakes(requestID: String?, firstPosition: Int, takeIDs: [String?]) {
    var entries: [(String, ExpressFeedSlot?)] = []
    for (index, id) in takeIDs.enumerated() {
      guard let id else { continue }
      entries.append((id, ExpressFeedSlot(requestID: requestID, position: firstPosition + index)))
    }
    if !entries.isEmpty { takeSlots.note(entries) }
  }
}
