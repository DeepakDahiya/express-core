// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import UIKit

/// The launch splash's side of the browser (Android's `UgcSplash` wiring in `BraveActivity`):
/// the browser tells it what it came up on, and the new tab page's prompts wait for it to go.
/// The new tab page reports itself when it appears (`expressNewTabPageDidAppear`, Android's
/// `BraveNewTabPageLayout` calling `UgcSplash.onHomeShown`).
extension BrowserViewController {
  /// Called from `viewDidLoad` (through `installExpressPrompts`).
  func installExpressSplashHooks() {
    guard ExpressSplash.isShowing else { return }
    // The new tab page's prompts held back while it showed get their turn (Android's
    // `UgcSplash.runWhenGone(this::maybeShowNtpPrompts)` in `maybeShowLaunchSplash`).
    ExpressSplash.whenFinished { [weak self] in self?.maybeShowExpressNewTabPrompts() }
    // The tabs are set up by the end of `viewDidLoad`: look once it has returned.
    DispatchQueue.main.async { [weak self] in
      self?.reportExpressSplashBrowserStarted(attempt: 0)
    }
  }

  /// Android's `UgcSplash.onTabShown` (from `onResumeWithNative`): the browser is up on a tab
  /// that isn't the new tab page, so the splash can fade into it.
  private func reportExpressSplashBrowserStarted(attempt: Int) {
    guard ExpressSplash.isShowing else { return }
    ExpressSplash.noteBrowserUp()
    guard let tab = tabManager.selectedTab else {
      // No tab yet: the browser is asking something first (restoring tabs after a crash).
      ExpressSplash.noteTabShown()
      return
    }
    // The new tab page reports itself as it appears.
    if activeNewTabPageViewController != nil || isExpressNewTabPage(tab) { return }
    if tab.visibleURL != nil {
      ExpressSplash.noteTabShown()
      return
    }
    // No address yet: look again shortly (the splash's own timeout covers the rest).
    guard attempt < 10 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
      self?.reportExpressSplashBrowserStarted(attempt: attempt + 1)
    }
  }
}
