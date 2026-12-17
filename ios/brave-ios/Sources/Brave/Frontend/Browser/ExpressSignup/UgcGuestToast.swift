// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import UIKit
import os.log

/// "You're @chai_ninja_284 for now", ported from Android's `UgcGuestToast`
/// (ugc-signup-handoff, src/components/GuestToast.tsx): the note a guest sees once their account
/// exists. It fades in 450 ms after it is asked for, sits above the bottom bar and starts fading
/// out at 3.6 s. It never takes a touch.
@MainActor
enum UgcGuestToast {
  private static let inDelay: TimeInterval = 0.45
  private static let hideAt: TimeInterval = 3.6
  private static let fade: TimeInterval = 0.24
  private static let rise: CGFloat = 8
  private static let bottom: CGFloat = 100

  /// Shows the toast for `username` (without the "@") over the app's window in front. Android
  /// adds it to the browser's own content; here it goes on the window, so it also shows over a
  /// sheet the sign-in was opened from.
  static func show(username: String) {
    guard UIApplication.shared.applicationState == .active,
      let window = frontWindow
    else { return }

    let handle = "@" + username
    let text = "You’re \(handle) for now"
    let styled = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: UgcSignupFonts.text(12, 400),
        .foregroundColor: UgcSignupColors.pillText,
      ]
    )
    let range = (text as NSString).range(of: handle)
    if range.location != NSNotFound {
      styled.addAttributes(
        [.font: UgcSignupFonts.text(12, 600), .foregroundColor: UgcSignupColors.ink],
        range: range
      )
    }

    let label = UILabel()
    label.attributedText = styled
    label.numberOfLines = 1
    label.translatesAutoresizingMaskIntoConstraints = false

    let toast = UIView()
    toast.isUserInteractionEnabled = false
    toast.backgroundColor = UgcSignupColors.toastBackground
    toast.layer.cornerRadius = 10
    toast.layer.borderWidth = 1
    toast.layer.borderColor = UgcSignupColors.toastBorder.cgColor
    toast.isAccessibilityElement = false
    toast.translatesAutoresizingMaskIntoConstraints = false
    toast.addSubview(label)
    window.addSubview(toast)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 12),
      label.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -12),
      label.topAnchor.constraint(equalTo: toast.topAnchor, constant: 7),
      label.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -7),
      toast.centerXAnchor.constraint(equalTo: window.centerXAnchor),
      toast.leadingAnchor.constraint(greaterThanOrEqualTo: window.leadingAnchor, constant: 16),
      toast.bottomAnchor.constraint(
        equalTo: window.safeAreaLayoutGuide.bottomAnchor,
        constant: -bottom
      ),
    ])
    window.layoutIfNeeded()

    toast.alpha = 0
    toast.transform = CGAffineTransform(translationX: 0, y: rise)
    // Android reads it out as a polite live region.
    UIAccessibility.post(notification: .announcement, argument: text)
    UIView.animate(withDuration: fade, delay: inDelay, options: [.curveEaseInOut]) {
      toast.alpha = 1
      toast.transform = .identity
    } completion: { _ in
      UIView.animate(
        withDuration: fade,
        delay: hideAt - inDelay - fade,
        options: [.curveEaseInOut]
      ) {
        toast.alpha = 0
        toast.transform = CGAffineTransform(translationX: 0, y: rise)
      } completion: { _ in
        toast.removeFromSuperview()
      }
    }
  }

  private static var frontWindow: UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    return scene?.keyWindow ?? scene?.windows.first { $0.isKeyWindow }
  }
}

/// The guest session a reader gets by leaving the sign-up with "Guest", after Android's
/// `BrowserExpressAuthUiUtil.skipAuthWithAutoLogin` and `BrowserExpressGuestLogin`: back to the
/// browser at once, a new account from `/auth/generate-username` follows in the background, and
/// "You're @name for now" shows when it arrives. Already signed in (a guest adding a phone
/// number), leaving only closes: a new guest account would replace the one they have.
@MainActor
enum UgcGuestLogin {
  /// Starts the guest login for a reader who left the sign-up during `flow`.
  static func start(flow: String = "signup") {
    let account = ExpressAccount.shared
    guard account.validAccessToken == nil else {
      #if DEBUG
      // Lets the toast be checked in a dry run on a device that already has an account.
      if ExpressDebug.isDryRun, let username = account.claims?.username.nonEmptyUsername {
        Logger.module.info("Express dry run: guest toast shown for the existing account")
        UgcGuestToast.show(username: username)
      }
      #endif
      return
    }
    Task { @MainActor in
      // `ensureGuestAccount` already retries after 1, 2 and 4 seconds, as Android does.
      guard await account.ensureGuestAccount(force: true) else { return }
      // Journey completion via the auto-login path, on the new account's id.
      ExpressAnalytics.shared.capture("User Signed Up", ["flow": flow, "method": "auto_login"])
      if let username = account.claims?.username.nonEmptyUsername {
        UgcGuestToast.show(username: username)
      }
    }
  }
}

extension Optional where Wrapped == String {
  fileprivate var nonEmptyUsername: String? {
    guard let value = self?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
    else { return nil }
    return value
  }
}
