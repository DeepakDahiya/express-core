// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

// The account's safety and legal rows (App Store guidelines 1.2 and 5.1.1(v)): blocked accounts,
// the community guidelines, terms and privacy policy, and deleting the account. They sit on the
// Profile (a card under its menu, and its ⋮ menu) and in Settings › Account.

// MARK: - Deleting the account

/// Two confirmations, then `DELETE user/me`; on success the reader is signed out as by Logout and
/// "Your account was deleted" shows. On failure they stay signed in and are told why. Shown over
/// whatever is in front, so the Profile and Settings share it.
@MainActor
enum ExpressAccountDeletion {
  static let explanation =
    "Your profile, phone number, takes, reactions and notifications are permanently deleted. This can’t be undone."

  /// `onDeleted` runs once the account is gone, before the toast (the Profile closes itself).
  static func start(onDeleted: @escaping () -> Void = {}) {
    // Also reached from the Profile's ⋮ menu: the alert waits for it to close.
    ExpressModerationActions.afterMenuCloses { begin(onDeleted: onDeleted) }
  }

  private static func begin(onDeleted: @escaping () -> Void) {
    guard let top = ExpressModerationActions.topController() else { return }
    guard ExpressAccount.shared.validAccessToken != nil else {
      let alert = UIAlertController(
        title: "No account to delete",
        message: "You’re not signed in on this device.",
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: "OK", style: .cancel))
      top.present(alert, animated: true)
      return
    }
    let first = UIAlertController(
      title: "Delete your account?",
      message: explanation,
      preferredStyle: .alert
    )
    first.addAction(UIAlertAction(title: "Cancel", style: .cancel))
    first.addAction(
      UIAlertAction(title: "Continue", style: .destructive) { _ in
        Task { @MainActor in confirm(onDeleted: onDeleted) }
      }
    )
    top.present(first, animated: true)
  }

  /// The second, explicit confirmation.
  private static func confirm(onDeleted: @escaping () -> Void) {
    guard let top = ExpressModerationActions.topController() else { return }
    let username =
      ExpressProfileModel.shared.me?.username ?? ExpressAccount.shared.claims?.username
    let who = username.map { "@\($0)" } ?? "Your account"
    let second = UIAlertController(
      title: "Delete account permanently?",
      message: "\(who) and everything in it will be gone for good.",
      preferredStyle: .alert
    )
    second.addAction(UIAlertAction(title: "Keep my account", style: .cancel))
    second.addAction(
      UIAlertAction(title: "Delete account", style: .destructive) { _ in
        Task { @MainActor in await run(onDeleted: onDeleted) }
      }
    )
    top.present(second, animated: true)
  }

  private static func run(onDeleted: @escaping () -> Void) async {
    let progress = UIAlertController(
      title: "Deleting your account…",
      message: nil,
      preferredStyle: .alert
    )
    ExpressModerationActions.topController()?.present(progress, animated: true)
    let failure = await ExpressProfileModel.shared.deleteAccount()
    if progress.presentingViewController != nil {
      await withCheckedContinuation { continuation in
        progress.dismiss(animated: true) { continuation.resume() }
      }
    }
    if let failure {
      let alert = UIAlertController(
        title: "Couldn’t delete your account",
        message: "\(failure) You’re still signed in.",
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: "OK", style: .cancel))
      ExpressModerationActions.topController()?.present(alert, animated: true)
      return
    }
    onDeleted()
    ExpressWindowToast.show("Your account was deleted")
  }
}

// MARK: - Blocked accounts

/// Settings › Account › Blocked accounts.
enum ExpressBlockedAccountsScreen {
  @MainActor static func make() -> UIViewController {
    let controller = UIHostingController(rootView: ExpressBlockedAccountsView())
    controller.title = "Blocked accounts"
    return controller
  }
}

/// The Profile's Blocked accounts, as a sheet with Done.
struct ExpressBlockedAccountsSheet: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ExpressBlockedAccountsView()
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
          }
        }
    }
  }
}

/// Everyone the reader blocked, newest first, each with Unblock. Refreshed from the server as it
/// opens.
struct ExpressBlockedAccountsView: View {
  @ObservedObject private var moderation = ExpressModeration.shared

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .background(Color(ExpressProfileColors.page).ignoresSafeArea())
      .navigationTitle("Blocked accounts")
      .navigationBarTitleDisplayMode(.inline)
      .task { ExpressModeration.shared.sync() }
      .expressToastHost()
  }

  @ViewBuilder private var content: some View {
    if moderation.blockedUsers.isEmpty {
      VStack(spacing: 8) {
        Image(systemName: "hand.raised")
          .font(.system(size: 28))
          .foregroundColor(Color(ExpressProfileColors.textMeta))
        Text("No blocked accounts")
          .font(.system(size: 16, weight: .semibold))
          .foregroundColor(Color(ExpressProfileColors.textPrimary))
        Text("When you block someone from a take’s ⋮ menu, you won’t see their posts or replies, and they’ll show up here.")
          .font(.system(size: 13))
          .foregroundColor(Color(ExpressProfileColors.textSecondary))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 32)
      .padding(.top, 64)
    } else {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(moderation.blockedUsers) { user in
            ExpressBlockedAccountRow(user: user)
            if user.id != moderation.blockedUsers.last?.id {
              Rectangle()
                .fill(Color(ExpressProfileColors.divider))
                .frame(height: 1)
                .padding(.leading, 70)
            }
          }
        }
        .background(ExpressProfileCardBackground())
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .padding(16)
      }
    }
  }
}

private struct ExpressBlockedAccountRow: View {
  let user: ExpressBlockedUser
  @Environment(\.expressToast) private var toast

  private var handle: String { user.username.map { "@\($0)" } ?? "Unknown account" }

  var body: some View {
    HStack(spacing: 14) {
      ExpressAvatarView(url: user.avatarURL, size: 40)
        .accessibilityHidden(true)
      Text(handle)
        .font(.system(size: 15, weight: .medium))
        .foregroundColor(Color(ExpressProfileColors.textPrimary))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button {
        Task {
          toast("Unblocked \(handle)")
          await ExpressModeration.shared.unblock(userID: user.id)
        }
      } label: {
        Text("Unblock")
          .font(.system(size: 13, weight: .semibold))
          .foregroundColor(Color(ExpressProfileColors.textPrimary))
          .padding(.horizontal, 14)
          .frame(height: 32)
          .background(Capsule().fill(Color(ExpressProfileColors.editPill)))
          .overlay(Capsule().stroke(Color(ExpressProfileColors.cardEdge), lineWidth: 1))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Unblock \(handle)")
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 64)
  }
}

// MARK: - Profile card

/// The Profile's "Account & safety" card, under its menu: blocked accounts, the guidelines and
/// legal pages (in the in-app browser), and Delete account.
struct ExpressProfileSafetyCard: View {
  /// Shared with the Profile's ⋮ menu, which opens the same sheet.
  @Binding var showingBlocked: Bool
  var onDeleteAccount: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("ACCOUNT & SAFETY")
        .font(.system(size: 11, weight: .semibold))
        .tracking(0.8)
        .foregroundColor(Color(ExpressProfileColors.textMeta))
        .padding(.leading, 4)
        .accessibilityAddTraits(.isHeader)
      rows
        .background(ExpressProfileCardBackground())
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
    .sheet(isPresented: $showingBlocked) { ExpressBlockedAccountsSheet() }
  }

  private var rows: some View {
    VStack(spacing: 0) {
      ExpressProfileSafetyRow(title: "Blocked accounts", symbol: "hand.raised") {
        showingBlocked = true
      }
      divider
      ExpressProfileSafetyRow(title: "Community guidelines & reporting", symbol: "flag") {
        ExpressLegal.open(ExpressLegalLinks.communityGuidelines)
      }
      divider
      ExpressProfileSafetyRow(title: "Terms of Use", symbol: "doc.text") {
        ExpressLegal.open(ExpressLegalLinks.termsOfUse)
      }
      divider
      ExpressProfileSafetyRow(title: "Privacy Policy", symbol: "lock.shield") {
        ExpressLegal.open(ExpressLegalLinks.privacyPolicy)
      }
      divider
      ExpressProfileSafetyRow(title: "Delete account", symbol: "trash", isDestructive: true) {
        onDeleteAccount()
      }
    }
  }

  private var divider: some View {
    Rectangle()
      .fill(Color(ExpressProfileColors.divider))
      .frame(height: 1)
      .padding(.leading, 56)
  }
}

/// A row in the Profile's look (`ExpressProfileView.menuRow`).
private struct ExpressProfileSafetyRow: View {
  let title: String
  let symbol: String
  var isDestructive = false
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 14) {
        Image(systemName: symbol)
          .font(.system(size: 17))
          .foregroundColor(Color(isDestructive ? ExpressProfileColors.danger : ExpressProfileColors.menuIcon))
          .frame(width: 20)
        Text(title)
          .font(.system(size: 15, weight: .medium))
          .foregroundColor(Color(isDestructive ? ExpressProfileColors.danger : ExpressProfileColors.textPrimary))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.right")
          .font(.system(size: 13, weight: .semibold))
          .foregroundColor(Color(ExpressProfileColors.chevron))
      }
      .padding(.horizontal, 16)
      .frame(height: 54)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// The Profile's card: white (dark grey) with a faint edge.
private struct ExpressProfileCardBackground: View {
  var body: some View {
    RoundedRectangle(cornerRadius: 18)
      .fill(Color(ExpressProfileColors.card))
      .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(ExpressProfileColors.cardEdge), lineWidth: 1))
  }
}
