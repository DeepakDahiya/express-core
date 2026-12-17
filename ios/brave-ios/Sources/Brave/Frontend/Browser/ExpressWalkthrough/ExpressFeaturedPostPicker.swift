// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import Foundation
import os.log

/// Chooses the post steps 2 and 3 feature (Android's `FeaturedPostPicker`): a world news post
/// with takes wins over any other, and among equals one whose stream starts with a vertical video
/// comes first, so step 4 can run as soon as it opens.
///
/// Finding that out takes each candidate's first take and its video's shape, which may have to be
/// probed. The checks start with step 1 and run while the reader reads it; if they aren't done
/// when step 2 needs an answer, the best guess so far wins.
///
/// Android also takes the server's own choice (`walkthroughPostId` on the feed's first page)
/// before any of this; the iOS feed model doesn't read that field yet, so the checks always run.
@MainActor
final class ExpressFeaturedPostPicker {
  private enum Check {
    case pending
    /// Its stream opens on a vertical video.
    case portrait
    /// It opens on a video of unknown or landscape shape.
    case video
    case other
  }

  /// How far down the feed to look for any post.
  private static let candidateCount = 6
  /// How many world news posts further down than that to look at as well.
  private static let worldCandidateCount = 3

  private var candidates: [ExpressPost] = []
  /// Per candidate: world news with takes, which beats any other post.
  private var world: [Bool] = []
  private var results: [Check] = []
  private var waiting: ((ExpressPost?) -> Void)?
  private var deadline: Task<Void, Never>?
  private var checks: [Task<Void, Never>] = []
  private var started = false
  private var cancelled = false

  init(posts: [ExpressPost]) {
    var worldExtra = 0
    for (index, post) in posts.enumerated() {
      // The walkthrough carries on in the post's takes: a stream with none can't feature.
      let isWorld = post.category == "world" && post.commentCount > 0
      if index < Self.candidateCount {
        candidates.append(post)
        world.append(isWorld)
      } else if isWorld, worldExtra < Self.worldCandidateCount {
        worldExtra += 1
        candidates.append(post)
        world.append(true)
      }
    }
    results = Array(repeating: .pending, count: candidates.count)
  }

  /// Starts looking at the candidates' streams.
  func start() {
    guard !started else { return }
    started = true
    let token = ExpressAccount.shared.validAccessToken
    for (index, post) in candidates.enumerated() {
      checks.append(
        Task { [weak self] in
          let response = try? await ExpressAPIClient.shared.fetchComments(
            for: .post(id: post.id, title: post.caption),
            accessToken: token
          )
          guard let self, !Task.isCancelled else { return }
          guard let response else {
            self.resolve(index, .other)
            return
          }
          await self.checkFirstTake(index, response.comments.first)
        }
      )
    }
  }

  private func checkFirstTake(_ index: Int, _ first: ExpressComment?) async {
    guard !cancelled else { return }
    guard let first, let url = first.videoURL else {
      resolve(index, .other)
      return
    }
    if first.mediaWidth > 0, first.mediaHeight > 0 {
      resolve(index, first.isPortraitVideo ? .portrait : .video)
      return
    }
    // The feed leaves many sizes out; the shared cache knows videos already probed.
    let size: CGSize?
    if let cached = await ExpressVideoDimensions.shared.cachedSize(for: url) {
      size = cached
    } else {
      size = await ExpressVideoDimensions.shared.size(for: url)
    }
    guard let size else {
      resolve(index, .video)
      return
    }
    resolve(index, size.height > size.width ? .portrait : .video)
  }

  private func resolve(_ index: Int, _ result: Check) {
    guard !cancelled, index < results.count, results[index] == .pending else { return }
    results[index] = result
    if waiting != nil, isDecided { deliver() }
  }

  /// Calls back with the featured post once it is known, or after `maxWait` seconds with the best
  /// guess so far. Nil only when there are no posts.
  func whenReady(maxWait: TimeInterval, _ callback: @escaping (ExpressPost?) -> Void) {
    start()
    waiting = callback
    if isDecided {
      deliver()
      return
    }
    deadline?.cancel()
    deadline = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(maxWait * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.deliver()
    }
  }

  func cancel() {
    cancelled = true
    waiting = nil
    deadline?.cancel()
    for check in checks { check.cancel() }
    checks = []
  }

  private var isDecided: Bool {
    if world.contains(true) {
      // A world news post wins whatever its stream opens on; which one is still open while an
      // earlier one hasn't been heard from.
      for (index, result) in results.enumerated() where world[index] {
        if result == .pending { return false }
        if result == .portrait { return true }
      }
      return true
    }
    for result in results {
      if result == .pending { return false }  // An earlier post may still win.
      if result == .portrait { return true }
    }
    return true
  }

  private func deliver() {
    deadline?.cancel()
    deadline = nil
    let callback = waiting
    waiting = nil
    guard let callback, !cancelled else { return }
    callback(pick())
  }

  private func pick() -> ExpressPost? {
    if let post = firstWorld([.portrait]) ?? firstWorld([.video])
      ?? firstWorld([.pending, .other])
    {
      return post
    }
    if let index = results.firstIndex(of: .portrait) { return candidates[index] }
    if let index = results.firstIndex(of: .video) { return candidates[index] }
    // Nothing heard back: a post with a video of its own is the likeliest to open on one.
    return candidates.first(where: { $0.mediaVideoURL != nil }) ?? candidates.first
  }

  /// The first world news candidate whose check came out as one of `wanted`.
  private func firstWorld(_ wanted: [Check]) -> ExpressPost? {
    for (index, result) in results.enumerated() where world[index] && wanted.contains(result) {
      return candidates[index]
    }
    return nil
  }
}
