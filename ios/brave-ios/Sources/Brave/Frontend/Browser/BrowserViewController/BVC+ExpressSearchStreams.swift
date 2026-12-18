// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

// The streams and Start conversation half of `ExpressSearchHost` (Android's `SearchStreams` and
// `SearchConversation`): the app's own comments reel over the results page, for the takes a
// compiled answer gathered (case 1) or one post (case 2 and the sheets' feed cards), and the
// new-conversation composer (cases 3 and 4). The button's half is `BVC+ExpressSearchButton.swift`.
//
// Each sits over the results page it was opened from, so closing it lands back on the page, and
// only one comments sheet is ever up (Android's `SearchStreams.show` checks for its tag).

extension BrowserViewController {
  /// Case 1 (Android's `SearchStreams.openTakes`): the takes as one stream that fetches nothing
  /// and posts nothing, opened at `index` (0-based) under `title`.
  func expressSearchOpenTakes(
    _ takes: [ExpressComment],
    title: String,
    at index: Int,
    from presenter: UIViewController,
    onClosed: @escaping (_ seen: Int, _ total: Int) -> Void
  ) {
    // A results page built before a block or report still holds those takes; the stream leaves
    // them out and opens at the same take (`ExpressModeration`).
    let tappedID = takes.indices.contains(index) ? takes[index].id : nil
    let shown = ExpressModeration.visible(takes)
    let at = tappedID.flatMap { id in shown.firstIndex { $0.id == id } } ?? 0
    guard !shown.isEmpty else { return }
    let stream = ExpressCommentsStream(
      givenTakes: shown,
      title: title,
      // Android hands the sheet 1-based `index + 1`, and nothing for the first.
      openAt: at > 0 ? min(at, shown.count - 1) + 1 : 0
    )
    presentExpressSearchStream(
      // The takes keep their own posts for reactions and replies; this only names the sheet.
      target: .post(id: shown.first?.postID ?? "", title: title),
      postSource: nil,
      stream: stream,
      commentsFor: "takes",
      over: presenter,
      onClosed: onClosed
    )
  }

  /// Case 2 and feed cards (Android's `SearchStreams.openPost`): `post`'s stream as a feed card
  /// opens it, with its lead take, resume point, title and founder.
  func expressSearchOpenPost(
    _ post: ExpressPost,
    leadTakeID: String?,
    resumeAt: Int,
    title: String?,
    founderID: String?,
    from presenter: UIViewController,
    onClosed: @escaping (_ seen: Int, _ total: Int) -> Void
  ) {
    let lead = leadTakeID.flatMap { $0.isEmpty ? nil : $0 }
    let stream = ExpressCommentsStream(
      title: title,
      leadTakeID: lead,
      // A lead take wins over Resume, as on Android.
      openAt: lead == nil ? max(0, resumeAt) : 0,
      founderID: founderID
    )
    presentExpressSearchStream(
      target: .post(id: post.id, title: post.caption),
      postSource: ExpressCommentsPostSource(post: post),
      stream: stream,
      commentsFor: "post",
      over: presenter,
      onClosed: onClosed
    )
  }

  /// Cases 3 and 4 (Android's `SearchConversation.open`): the new-conversation composer over the
  /// results page; Send carries on in `ExpressSearchConversationSend`.
  func expressSearchStartConversation(
    query: String,
    composerAvatars: [ExpressSearchAvatar],
    from presenter: UIViewController
  ) {
    ExpressSearchConversation.open(
      query: query,
      avatars: composerAvatars,
      over: presenter,
      feedback: { [weak self] in self?.expressSearchButtonFeedback }
    )
  }

  /// The comments sheet as the pill presents it (`presentExpressCommentsSheet`), over the results
  /// page and with a stream's options. `onClosed` hears how far the reader got, once it has gone
  /// by any route.
  private func presentExpressSearchStream(
    target: ExpressCommentsTarget,
    postSource: ExpressCommentsPostSource?,
    stream: ExpressCommentsStream,
    commentsFor: String,
    over presenter: UIViewController,
    onClosed: @escaping (_ seen: Int, _ total: Int) -> Void
  ) {
    // Never a second sheet over the page, nor over a page that has gone.
    guard presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
      !presenter.isBeingDismissed
    else { return }

    final class PresentedBox { weak var controller: UIViewController? }
    let box = PresentedBox()
    let postID: String? = {
      guard commentsFor == "post", case .post(let id, _) = target else { return nil }
      return id
    }()
    let openedAt = Date()
    // Android's `Comments Opened` / `Comments Closed`, marked as from the search.
    ExpressAnalytics.shared.capture(
      "Comments Opened",
      [
        "comments_for": commentsFor, "post_id": postID, "with_video": false,
        "from_notification": false, "from_search": true,
      ]
    )
    // Sends from a post's stream can land after it has gone; the watcher keeps them heard.
    let watcher = expressCommentsSendWatcher
    let host = ExpressCommentsHostingController(
      rootView: ExpressCommentsSheetView(
        target: target,
        pageTitle: nil,
        postSource: postSource,
        stream: stream,
        onClose: { box.controller?.dismiss(animated: true) }
      )
      // Documents open in an in-app Safari view over the stream; other links close the stream
      // and the results page, then open in a new tab.
      .environment(\.expressOpenURL) { [weak self] url in
        guard let comments = box.controller else { return }
        if ExpressDocumentBrowser.present(url, over: comments) { return }
        comments.dismiss(animated: true) {
          guard let self else { return }
          self.expressSearchCloseResults(animated: true) { [weak self] in
            self?.openURLInNewTab(url, isPrivate: false, isPrivileged: false)
          }
        }
      }
      .onDisappear {
        ExpressAnalytics.shared.capture(
          "Comments Closed",
          [
            "comments_for": commentsFor, "post_id": postID, "from_search": true,
            "duration_ms": Int64(Date().timeIntervalSince(openedAt) * 1000),
          ]
        )
      }
    )
    // Closed by any route (×, a swipe down, the page closing under it): the comments' voice note
    // stops, a recording is dropped, and the page hears how far the reader got.
    host.onDismissed = { [weak host] in
      ExpressCommentsMediaFocus.shared.commentsClosed()
      if let host { watcher.sheetClosed(host) }
      let result = stream.progress.result
      onClosed(result.seen, result.total)
    }
    box.controller = host
    watcher.sheetOpened(host, listKey: stream.givenTakes == nil ? Self.expressListKey(for: target) : nil)
    if let sheet = host.sheetPresentationController {
      sheet.detents = [.large()]
      sheet.prefersGrabberVisible = true
      sheet.prefersScrollingExpandsWhenScrolledToEdge = true
      sheet.preferredCornerRadius = 16
    }
    presenter.present(host, animated: true)
  }
}
