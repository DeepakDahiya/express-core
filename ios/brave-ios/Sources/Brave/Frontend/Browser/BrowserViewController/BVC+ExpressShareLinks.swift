// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Combine
import ExpressCore
import ObjectiveC
import Shared
import SwiftUI
import UIKit
import Web
import os.log

/// Opens a shared take or post in the app: the post's comments, on the shared take (Android's
/// `ShareLinkOpener`). One path for the ways a link arrives: a universal link (or any web link
/// while UGC is the default browser), and a link followed inside one of the app's own tabs. A
/// link that arrives before there is a session waits through sign-in, then opens. Links are made
/// and read by `ExpressShareLinks` (ExpressCore).
extension BrowserViewController {
  /// Opens a waiting link whenever the app comes forward or a session arrives. Called once, from
  /// `viewDidLoad`.
  func installExpressShareLinks() {
    let state = expressShareLinkState
    state.activeObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.openPendingExpressShareLink() }
    }
    // A guest session landing, or phone sign-in finishing (Android's `onLoginSuccess` and
    // `BrowserExpressGuestLogin` observer).
    state.sessionCancellable = ExpressAccount.shared.$accessToken
      .dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] token in
        guard token != nil else { return }
        MainActor.assumeIsolated { self?.openPendingExpressShareLink() }
      }
    // One kept from an earlier launch.
    openPendingExpressShareLink()
  }

  /// A link opened the app from outside (`SceneDelegate`: a universal link, or a web link while
  /// UGC is the default browser). True when it was a share link, which opens in the comments; the
  /// caller then must not load it in a tab.
  @discardableResult
  public func openExpressShareLink(_ url: URL) -> Bool {
    guard let target = ExpressShareLinks.parse(url) else { return false }
    // Stay with the link rather than going back to the new tab page.
    expressNewTabReturn.suppress()
    // A link from outside brought the app to the front (`session_start`'s entry point).
    ExpressFeedSession.shared.noteEntryPoint(.shareLink)
    ExpressShareInstall.noteLinkOpened(target)
    openExpressShareLink(target, via: .appLink)
    return true
  }

  /// A website share link followed in the tab in front (`BVC+TabPolicyDecider`) opens the shared
  /// take in the app instead of the web page (Android's `ShareLinkOpener.maybeHandleNavigation`).
  /// True when the tab must not load it. Reloads and back/forward are left alone, and so are
  /// private tabs (the post would open with the reader's account) and tabs not in front.
  func interceptExpressShareLink(
    _ url: URL,
    tab: some TabState,
    requestInfo: WebRequestInfo
  ) -> Bool {
    guard requestInfo.isMainFrame, !tab.isPrivate, !tab.isRestoring,
      requestInfo.navigationType != .reload, requestInfo.navigationType != .backForward,
      tab === tabManager.selectedTab,
      // Only with the browser in front (Android: not from a custom tab over it).
      view.window != nil, UIApplication.shared.applicationState == .active,
      let target = ExpressShareLinks.parse(url)
    else { return false }
    // A tab opened just for this link (a page's new window) closes, as on Android. After the
    // navigation has been turned down, not during its decision.
    if tab.opener != nil, !tab.canGoBack, tab.lastCommittedURL == nil {
      let openedForLink: any TabState = tab
      Task { @MainActor [weak self, weak openedForLink] in
        try? await Task.sleep(for: .milliseconds(300))
        guard let self, let openedForLink, openedForLink.lastCommittedURL == nil else { return }
        self.tabManager.removeTab(openedForLink)
      }
    }
    openExpressShareLink(target, via: .inApp)
    return true
  }

  private func openExpressShareLink(
    _ target: ExpressShareLinks.Target,
    via: ExpressShareLinkPending.Via
  ) {
    // Kept until it opens: through sign-in, and through a cold start still settling.
    ExpressShareLinkPending.save(target, via: via)
    // A link from outside lets the browser settle (restored tab, new tab page) before the
    // comments go over it (Android's `OPEN_DELAY_MS`).
    openPendingExpressShareLink(delay: via == .inApp ? .zero : .milliseconds(600))
  }

  /// Opens the link waiting for a session, if there is one and the reader now has a session and
  /// is looking at the browser (Android's `openPendingIfReady`).
  func openPendingExpressShareLink(delay: Duration = .milliseconds(600)) {
    guard ExpressShareLinkPending.isWaiting else { return }
    let state = expressShareLinkState
    guard ExpressAccount.shared.validAccessToken != nil else {
      startExpressSessionForShareLink()
      return
    }
    guard !state.isWaitingToOpen else { return }
    state.isWaitingToOpen = true
    Task { @MainActor [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }
      // Phone sign-in stays up until the reader leaves it, done step included (Android's
      // sign-in returns to the browser, whose resume opens the link). Up to 5 minutes; after
      // that the link waits for the app's next return.
      for _ in 0..<600 {
        guard let self, self.isShowingExpressSignIn else { break }
        try? await Task.sleep(for: .milliseconds(500))
      }
      state.isWaitingToOpen = false
      guard let self, UIApplication.shared.applicationState == .active, self.view.window != nil,
        !self.isShowingExpressSignIn, ExpressAccount.shared.validAccessToken != nil,
        let pending = ExpressShareLinkPending.take()
      else { return }
      await self.resolveExpressShareLink(pending.target, via: pending.via)
    }
  }

  /// Sign-in comes first (Android leaves it to the new tab page under the link). In India that's
  /// phone sign-in, whose skip also makes a guest session; elsewhere a guest session is made.
  /// Either way the session's arrival opens the link.
  private func startExpressSessionForShareLink() {
    if !ExpressAccount.isIndia {
      Task { @MainActor in await ExpressAccount.shared.ensureGuestAccount() }
      return
    }
    Task { @MainActor [weak self] in
      // Not before the browser is on screen (a cold start).
      try? await Task.sleep(for: .milliseconds(600))
      guard let self, self.view.window != nil, self.presentedViewController == nil,
        ExpressAccount.shared.validAccessToken == nil
      else { return }
      self.presentExpressSignIn(required: true)
    }
  }

  /// Looks the link up, then opens the post's comments on the shared take. A take that's gone
  /// opens the post; a post that's gone says so over the new tab page (Android's `resolve` and
  /// `show`).
  private func resolveExpressShareLink(
    _ target: ExpressShareLinks.Target,
    via: ExpressShareLinkPending.Via
  ) async {
    let (outcome, post) = await ExpressShareLookup.resolve(target)
    ExpressAnalytics.shared.capture(
      "Share Link Opened",
      [
        "via": via.rawValue,
        "post_id": target.postID,
        "take_id": target.takeID,
        "by": target.byUserID,
        "result": outcome.rawValue,
      ]
    )
    switch outcome {
    case .postGone:
      returnToExpressNewTabPage()
      showExpressShareToast("This post isn't around anymore")
    case .failed:
      showExpressShareToast("Couldn't open that link. Check your connection and try again.")
    case .opened, .takeGone:
      guard let post else { return }
      // Comments already up would hold the new ones back: this link replaces them (as a
      // notification does).
      if presentedViewController != nil {
        dismiss(animated: false)
      }
      presentExpressComments(
        for: .post(id: post.postID, title: post.caption),
        focusCommentID: post.anchorTakeID
      )
    }
  }

  /// Whether phone sign-in is on screen, over the browser or over something it presented.
  private var isShowingExpressSignIn: Bool {
    var controller = presentedViewController
    while let current = controller {
      if current is UIHostingController<ExpressSignInView> { return true }
      controller = current.presentedViewController
    }
    return false
  }

  /// Android's `Toast.LENGTH_LONG`, in the comments' toast look, above the toolbars and anything
  /// presented.
  private func showExpressShareToast(_ message: String) {
    guard let window = view.window else { return }
    let toast = UIHostingController(rootView: ExpressShareLinkToast(message: message))
    toast.view.backgroundColor = .clear
    toast.view.isUserInteractionEnabled = false
    window.addSubview(toast.view)
    toast.view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      toast.view.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      toast.view.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      toast.view.bottomAnchor.constraint(
        equalTo: window.safeAreaLayoutGuide.bottomAnchor,
        constant: -96
      ),
      toast.view.heightAnchor.constraint(equalToConstant: 120),
    ])
    toast.view.alpha = 0
    UIAccessibility.post(notification: .announcement, argument: message)
    UIView.animate(withDuration: 0.29) { toast.view.alpha = 1 }
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(ExpressToast.Length.long.seconds * 1_000_000_000))
      UIView.animate(withDuration: 0.36) {
        toast.view.alpha = 0
      } completion: { _ in
        toast.view.removeFromSuperview()
      }
    }
  }

  private var expressShareLinkState: ExpressShareLinkState {
    if let state = objc_getAssociatedObject(self, &expressShareLinkStateKey)
      as? ExpressShareLinkState
    {
      return state
    }
    let state = ExpressShareLinkState()
    objc_setAssociatedObject(
      self,
      &expressShareLinkStateKey,
      state,
      .OBJC_ASSOCIATION_RETAIN_NONATOMIC
    )
    return state
  }
}

private var expressShareLinkStateKey: UInt8 = 0

/// What one browser keeps for share links.
@MainActor
private final class ExpressShareLinkState {
  var activeObserver: NSObjectProtocol?
  var sessionCancellable: AnyCancellable?
  /// A waiting link is about to open; another trigger meanwhile adds nothing.
  var isWaitingToOpen = false
}

/// The toast pill, bottom-aligned in a full-width box.
private struct ExpressShareLinkToast: View {
  let message: String

  var body: some View {
    ExpressToastView(toast: ExpressToast(message: message, length: .long))
      .padding(.horizontal, 24)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
  }
}
