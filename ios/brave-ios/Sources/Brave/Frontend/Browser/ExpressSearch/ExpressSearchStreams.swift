// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import Foundation

// The comments streams the social search results open (Android's `SearchStreams` and the
// comments sheet's `STREAM_*` arguments, handoff spec/03 and spec/04 "Stream"): the app's own
// comments reel, told what to play and how to number it. `BVC+ExpressSearchStreams.swift`
// presents it over the results page; the comments model (`ExpressCommentsListModel.stream`)
// and the reel (`ExpressCommentsReelScreen`) follow these options.
//
// - Case 1: the takes a compiled answer gathered from several posts, as one stream that fetches
//   nothing and posts nothing (no comment box, no "Add your take", no source chip). Each take's
//   reactions and replies still go to the take itself, so they land on its own post.
// - Case 2 and feed cards: a post's stream, as a feed card opens it, plus a lead take (a tapped
//   tile plays first, then #1, #2 … without it), a take to resume at, a title in place of the
//   hashtag (a new conversation's quoted search) and whose takes read "Started this conversation".

/// A social search stream's options. Set on the comments model before its first load.
struct ExpressCommentsStream {
  /// Case 1: the takes to play, from several posts, instead of a post's comments (Android's
  /// `takes` sheet mode). Nil for a post's stream.
  var givenTakes: [ExpressComment]?
  /// The top bar's title in place of the hashtag (Android's `STREAM_TITLE`); nil for the hashtag.
  var title: String?
  /// This take plays first; the rest follow in their order without it (`STREAM_LEAD_TAKE_ID`).
  var leadTakeID: String?
  /// Open at this take, 1-based; 0 for the top (`STREAM_OPEN_AT_INDEX`). The first load uses it up.
  var openAt: Int
  /// Whose takes read "Started this conversation" in place of their age (`STREAM_FOUNDER_ID`).
  var founderID: String?
  /// How far the reader got, for whoever opened the stream once it closes. Shared by copies.
  let progress = ExpressStreamProgress()

  init(
    givenTakes: [ExpressComment]? = nil,
    title: String? = nil,
    leadTakeID: String? = nil,
    openAt: Int = 0,
    founderID: String? = nil
  ) {
    self.givenTakes = givenTakes
    self.title = title
    self.leadTakeID = leadTakeID
    self.openAt = openAt
    self.founderID = founderID
  }

  /// Android's `browser_express_search_started_conversation`.
  static let founderLabel = "Started this conversation"

  /// The title to show, when there is one.
  var shownTitle: String? {
    guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
    else { return nil }
    return title
  }

  /// The stream's own order (Android's `CommentReelFragment.applyStreamOrder`): the lead take
  /// first and the rest after it in their order; the founder's takes labelled. `leadFrom` is
  /// where the lead sat (0-based), or -1 when nothing moved.
  func ordered(_ comments: [ExpressComment]) -> (comments: [ExpressComment], leadFrom: Int) {
    var out = comments
    var leadFrom = -1
    if let lead = leadTakeID, let index = out.firstIndex(where: { $0.id == lead }), index > 0 {
      out.insert(out.remove(at: index), at: 0)
      leadFrom = index
    }
    if let founder = founderID?.trimmingCharacters(in: .whitespacesAndNewlines), !founder.isEmpty {
      for index in out.indices where out[index].user?.id == founder {
        out[index].streamLabel = Self.founderLabel
      }
    }
    return (out, leadFrom)
  }

  /// The take's own place for the `seen`th one shown (Android's `streamNumber`): a stream
  /// opened on a lead plays it first, then #1, #2 … without it, and still numbers each take by
  /// its place ("3 / 214", then "1 / 214"). Unchanged without a lead, and for 0 (none).
  static func number(_ seen: Int, leadFrom: Int) -> Int {
    guard leadFrom >= 0, seen > 0 else { return seen }
    let shown = seen - 1
    if shown == 0 { return leadFrom + 1 }
    return shown <= leadFrom ? shown : seen
  }
}

/// The furthest take a stream's reader got to (Android's `noteStreamPosition`), in the stream's
/// own numbering, and how many there were.
final class ExpressStreamProgress {
  private(set) var seen = 0
  private(set) var total = 0

  func note(seen: Int, total: Int) {
    self.total = total
    if seen > self.seen { self.seen = seen }
  }

  /// What the stream reports when it closes: seen at most total, 0 for none.
  var result: (seen: Int, total: Int) { (min(seen, total), total) }
}
