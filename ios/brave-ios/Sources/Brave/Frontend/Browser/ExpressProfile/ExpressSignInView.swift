// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

// Phone sign-in: the UGC sign-up (`ExpressSignup/UgcSignupViewController`, Android's
// `BrowserExpressSignupPreferences`) for SwiftUI presenters. UIKit presenters
// (`BrowserViewController.presentExpressSignIn`) show the controller itself.

/// Full-screen sign-up. `isRequired` is Android's `authRequired`: opened by the app rather than
/// the reader, so it can't be swiped away; "Guest" still leaves.
struct ExpressSignInView: View {
  let isRequired: Bool
  /// The reader left with "Guest" without signing in.
  var onSkip: () -> Void
  /// The reader's number was verified.
  var onFinish: () -> Void

  var body: some View {
    UgcSignupScreen(isRequired: isRequired, onSkip: onSkip, onFinish: onFinish)
      .ignoresSafeArea()
      // Dark in both themes, status bar included.
      .preferredColorScheme(.dark)
      .interactiveDismissDisabled(isRequired)
  }
}

private struct UgcSignupScreen: UIViewControllerRepresentable {
  let isRequired: Bool
  var onSkip: () -> Void
  var onFinish: () -> Void

  func makeUIViewController(context: Context) -> UgcSignupViewController {
    UgcSignupViewController(isRequired: isRequired, onSkip: onSkip, onFinish: onFinish)
  }

  func updateUIViewController(_ controller: UgcSignupViewController, context: Context) {
    controller.onSkip = onSkip
    controller.onFinish = onFinish
  }
}

extension View {
  /// Sign-in the app asks for (commenting in India while signed out). Leaving with "Guest"
  /// starts a guest account, as Android does, and says "You're @name for now" when it arrives.
  func expressSignInPrompt(_ isPresented: Binding<Bool>) -> some View {
    fullScreenCover(isPresented: isPresented) {
      ExpressSignInView(
        isRequired: true,
        onSkip: {
          UgcGuestLogin.start(flow: "signup")
          isPresented.wrappedValue = false
        },
        onFinish: { isPresented.wrappedValue = false }
      )
    }
  }
}
