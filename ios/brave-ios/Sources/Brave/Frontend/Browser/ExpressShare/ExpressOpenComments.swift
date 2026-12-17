// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

/// The comments sheet on screen, for what a share needs to know about it.
@MainActor
enum ExpressOpenComments {
  /// The post whose comments are on screen (Android's `CommentActionHost.sharePostId`): the
  /// topmost comments sheet's, when it shows a post; nil for a web page's or YouTube's comments.
  ///
  /// A shared reply's link names its post, and replies often record only the comment they
  /// answer, not the post (`postParent`); they are under the post the sheet shows. Android asks
  /// the sheet; here a share only has the comment, so the sheet is found on screen.
  static var postID: String? {
    guard case .post(let id, _) = topmostTarget, ExpressShareLinks.isID(id) else { return nil }
    return id
  }

  /// What the topmost comments sheet in the foreground window shows.
  private static var topmostTarget: ExpressCommentsTarget? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    var controller = scene?.keyWindow?.rootViewController
    var found: ExpressCommentsTarget?
    while let current = controller {
      if let sheet = current as? ExpressCommentsSheetHosting, let target = sheet.commentsTarget {
        found = target
      }
      controller = current.presentedViewController
    }
    return found
  }
}

/// A controller hosting the comments sheet.
@MainActor
private protocol ExpressCommentsSheetHosting {
  var commentsTarget: ExpressCommentsTarget? { get }
}

extension ExpressCommentsHostingController: ExpressCommentsSheetHosting {
  /// The sheet's target. Its root view is `ExpressCommentsSheetView` under the modifiers the
  /// presenter adds (`.environment`, `.onDisappear`).
  fileprivate var commentsTarget: ExpressCommentsTarget? {
    var view: Any = rootView
    while let modified = view as? ExpressModifiedView {
      view = modified.expressModifiedContent
    }
    return (view as? ExpressCommentsSheetView ?? Self.sheetView(in: rootView, depth: 0))?.target
  }

  /// The sheet inside a wrapper that isn't `ModifiedContent`, should a presenter add one.
  private static func sheetView(in value: Any, depth: Int) -> ExpressCommentsSheetView? {
    if let sheet = value as? ExpressCommentsSheetView { return sheet }
    guard depth < 6 else { return nil }
    for child in Mirror(reflecting: value).children {
      if let sheet = sheetView(in: child.value, depth: depth + 1) { return sheet }
    }
    return nil
  }
}

/// A view with modifiers applied, which lets the view inside be read.
private protocol ExpressModifiedView {
  var expressModifiedContent: Any { get }
}

extension ModifiedContent: ExpressModifiedView {
  fileprivate var expressModifiedContent: Any { content }
}
