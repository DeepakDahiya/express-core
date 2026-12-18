// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Combine
import ExpressCore
import SwiftUI
import UIKit
import os.log

// Report and Block on someone else's take (App Store guideline 1.2), the terms the reader agrees
// to before their first post, and the legal pages. Both actions sit in a take's ⋮ menu (and the
// long press, which offers the same); what they hide goes at once (`ExpressModeration`), and the
// screens showing comments drop it as it happens (`ExpressCommentsListModel`).
//
// The report sheet and the confirmations are presented in UIKit over whatever is in front, as the
// share sheet is, so they work from any card without each screen hosting them. The comments'
// videos hold while they are up (`ExpressCommentsMediaFocus` covers).

// MARK: - Actions

@MainActor
enum ExpressModerationActions {
  /// Who a Block would block.
  struct BlockTarget {
    let id: String
    let username: String?
    let avatar: String?

    /// "@name", or "this person" for an author with no username.
    var handle: String { username.map { "@\($0)" } ?? "this person" }
  }

  static let reportThanks = "Thanks for reporting. We review reports within 24 hours."

  /// The reader wrote it: their own comments get neither action.
  static func isOwn(_ comment: ExpressComment) -> Bool {
    guard let me = ExpressAccount.shared.claims?.userID, let author = comment.user?.id else {
      return false
    }
    return author == me
  }

  /// The id a report is sent with; nil when the take can't be reported: the reader's own, one
  /// that exists only on YouTube (no UGC id yet), or one still being sent.
  static func reportID(for comment: ExpressComment) -> String? {
    guard !isOwn(comment) else { return nil }
    let ids = ExpressYouTubeIDs.shared
    guard !ids.isYouTubeOnly(comment) else { return nil }
    let id = ids.expressID(for: comment)
    return ExpressFeedEvents.isObjectID(id) ? id : nil
  }

  /// The author to block; nil for the reader's own takes and for YouTube comments (their author
  /// isn't a UGC user, even once copied into UGC).
  static func blockTarget(for comment: ExpressComment) -> BlockTarget? {
    guard comment.youtubeId == nil, !isOwn(comment),
      let userID = comment.user?.id, ExpressFeedEvents.isObjectID(userID)
    else { return nil }
    let name = comment.user?.username?.trimmingCharacters(in: .whitespacesAndNewlines)
    return BlockTarget(
      id: userID,
      username: (name?.isEmpty ?? true) ? nil : name,
      avatar: comment.user?.avatar
    )
  }

  /// Report: the reasons sheet, then the take goes and the thanks toast shows.
  static func presentReport(_ comment: ExpressComment, toast: ExpressToastAction?) {
    afterMenuCloses { showReport(comment, toast: toast) }
  }

  private static func showReport(_ comment: ExpressComment, toast: ExpressToastAction?) {
    guard let sendingID = reportID(for: comment), let top = topController() else { return }
    final class Box { weak var controller: UIViewController? }
    let box = Box()
    let sheet = ExpressReportSheet(
      cover: ExpressCommentsMediaFocus.shared.beginCover(),
      onCancel: { box.controller?.dismiss(animated: true) },
      onSend: { reason, details in
        ExpressAnalytics.shared.capture(
          "Comment Reported",
          ["comment_id": sendingID, "reason": reason.rawValue]
        )
        Task {
          await ExpressModeration.shared.report(
            comment,
            sendingID: sendingID,
            reason: reason,
            details: details
          )
        }
        box.controller?.dismiss(animated: true) {
          Task { @MainActor in say(reportThanks, toast: toast) }
        }
      }
    )
    let host = UIHostingController(rootView: sheet)
    host.modalPresentationStyle = .pageSheet
    if let presentation = host.sheetPresentationController {
      presentation.detents = [.large()]
      presentation.prefersGrabberVisible = true
    }
    box.controller = host
    top.present(host, animated: true)
  }

  /// Block: a confirmation, then everything by them goes and "Blocked @name" shows.
  static func confirmBlock(_ comment: ExpressComment, toast: ExpressToastAction?) {
    afterMenuCloses { showBlockConfirmation(comment, toast: toast) }
  }

  private static func showBlockConfirmation(_ comment: ExpressComment, toast: ExpressToastAction?) {
    guard let target = blockTarget(for: comment), let top = topController() else { return }
    let cover = ExpressCommentsMediaFocus.shared.beginCover()
    let alert = UIAlertController(
      title: "Block \(target.handle)?",
      message: "You won’t see their posts or replies anymore. They won’t be told.",
      preferredStyle: .alert
    )
    alert.addAction(
      UIAlertAction(title: "Cancel", style: .cancel) { _ in
        Task { @MainActor in cover.end() }
      }
    )
    alert.addAction(
      UIAlertAction(title: "Block", style: .destructive) { _ in
        Task { @MainActor in
          cover.end()
          ExpressAnalytics.shared.capture("User Blocked", ["user_id": target.id])
          say("Blocked \(target.handle)", toast: toast)
          await ExpressModeration.shared.block(
            userID: target.id,
            username: target.username,
            avatar: target.avatar
          )
        }
      }
    )
    top.present(alert, animated: true)
  }

  /// On the screen's toast host when there is one, else over the whole window.
  static func say(_ message: String, toast: ExpressToastAction?) {
    if let toast, toast.isHosted {
      toast(message, length: .long)
    } else {
      ExpressWindowToast.show(message)
    }
  }

  /// Whatever is in front: the comments sheet, the profile, a viewer. Never a ⋮ menu or long-press
  /// menu that is still closing: a sheet presented on one of those is lost and the menu stays up.
  static func topController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    guard var top = scene?.keyWindow?.rootViewController else { return nil }
    while let presented = top.presentedViewController, !presented.isBeingDismissed,
      !isMenu(presented)
    {
      top = presented
    }
    return top
  }

  /// Menu items' actions run while their menu is still on screen; what they present waits until
  /// it has gone.
  static func afterMenuCloses(_ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
      MainActor.assumeIsolated { work() }
    }
  }

  private static func isMenu(_ controller: UIViewController) -> Bool {
    let name = NSStringFromClass(type(of: controller))
    return name.contains("ContextMenu") || name.contains("UIMenu")
  }
}

/// Report and Block for a take's ⋮ menu (and long press), below what's already there. Nothing
/// for the reader's own takes, or for YouTube comments without a UGC id.
struct ExpressModerationMenuItems: View {
  let comment: ExpressComment
  let toast: ExpressToastAction?

  var body: some View {
    let canReport = ExpressModerationActions.reportID(for: comment) != nil
    let target = ExpressModerationActions.blockTarget(for: comment)
    // No Divider: a separator makes these a section of their own, which SwiftUI replaces each
    // time the menu's view redraws (every frame of a playing reel), and a tap on a replaced item
    // never fires.
    if canReport || target != nil {
      if canReport {
        Button {
          ExpressModerationActions.presentReport(comment, toast: toast)
        } label: {
          Label("Report", systemImage: "flag")
        }
      }
      if let target {
        Button(role: .destructive) {
          ExpressModerationActions.confirmBlock(comment, toast: toast)
        } label: {
          Label("Block \(target.handle)", systemImage: "hand.raised")
        }
      }
    }
  }
}

// MARK: - Report sheet

/// The reasons in plain words, a note for "Something else", and Send.
struct ExpressReportSheet: View {
  /// Holds the comments' videos until the sheet goes.
  let cover: ExpressCommentsCover
  var onCancel: () -> Void
  /// The reason, and the note when the reason is "Something else".
  var onSend: (ExpressReportReason, String?) -> Void

  @State private var reason: ExpressReportReason?
  @State private var details = ""

  private var isTooLong: Bool { details.count > ExpressReportReason.maxDetailsLength }

  var body: some View {
    NavigationStack {
      ScrollView { form }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(ExpressColors.commentsBackground).ignoresSafeArea())
        .navigationTitle("Report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", action: onCancel)
          }
        }
        .safeAreaInset(edge: .bottom) { sendBar }
    }
    .onDisappear { cover.end() }
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Why are you reporting this?")
        .font(.system(size: 17, weight: .semibold))
        .foregroundColor(Color(ExpressColors.emptyTitle))
      Text("Your report is private: they won’t know it was you. We review every report within 24 hours.")
        .font(.system(size: 13))
        .foregroundColor(Color(ExpressColors.emptyBody))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
      ExpressReportReasonList(selection: $reason)
        .padding(.top, 16)
      if reason == .other {
        ExpressReportDetailsField(text: $details)
          .padding(.top, 12)
      }
    }
    .padding(16)
  }

  private var sendBar: some View {
    Button {
      guard let reason else { return }
      onSend(reason, reason == .other ? details : nil)
    } label: {
      Text("Send report")
        .font(.system(size: 16, weight: .semibold))
        .foregroundColor(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(ExpressColors.accent)))
        .opacity(reason == nil || isTooLong ? 0.45 : 1)
    }
    .buttonStyle(.plain)
    .disabled(reason == nil || isTooLong)
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(Color(ExpressColors.commentsBackground).ignoresSafeArea())
  }
}

private struct ExpressReportReasonList: View {
  @Binding var selection: ExpressReportReason?

  var body: some View {
    VStack(spacing: 0) {
      ForEach(ExpressReportReason.allCases) { reason in
        ExpressReportReasonRow(title: reason.title, isSelected: selection == reason) {
          selection = reason
        }
        if reason != ExpressReportReason.allCases.last {
          Rectangle()
            .fill(Color(ExpressColors.reactionStroke).opacity(0.5))
            .frame(height: 0.5)
            .padding(.leading, 16)
        }
      }
    }
    .background(RoundedRectangle(cornerRadius: 12).fill(Color(ExpressColors.commentCard)))
    .clipShape(RoundedRectangle(cornerRadius: 12))
  }
}

private struct ExpressReportReasonRow: View {
  let title: String
  let isSelected: Bool
  var onTap: () -> Void

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: 12) {
        Text(title)
          .font(.system(size: 15))
          .foregroundColor(Color(ExpressColors.commentBody))
          .frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 20))
          .foregroundColor(Color(isSelected ? ExpressColors.accent : ExpressColors.reactionStroke))
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 48)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

private struct ExpressReportDetailsField: View {
  @Binding var text: String

  var body: some View {
    let limit = ExpressReportReason.maxDetailsLength
    VStack(alignment: .trailing, spacing: 4) {
      TextField("Tell us more (optional)", text: $text, axis: .vertical)
        .lineLimit(3...6)
        .font(.system(size: 15))
        .foregroundColor(Color(ExpressColors.commentBody))
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(ExpressColors.commentCard)))
      Text("\(text.count)/\(limit)")
        .font(.system(size: 11).monospacedDigit())
        .foregroundColor(Color(text.count > limit ? ExpressProfileColors.danger : ExpressColors.commentTime))
    }
  }
}

// MARK: - Replies of a hidden take

/// Closes the replies screens of a take that is hidden now (its author was just blocked), back to
/// the last level still showing.
struct ExpressHiddenRepliesPop: ViewModifier {
  @Binding var path: [ExpressComment]

  func body(content: Content) -> some View {
    content.onReceive(ExpressModeration.shared.$revision.dropFirst()) { _ in
      guard let first = path.firstIndex(where: ExpressModeration.isHidden) else { return }
      path.removeSubrange(first...)
    }
  }
}

// MARK: - Terms

/// The terms the reader agrees to before their first post. Signing up agrees to them on the
/// sign-up screen; a guest account made without it (outside India) is asked once, at the first
/// post.
@MainActor
enum ExpressTermsConsent {
  private static let key = "express.terms_agreed"

  static let zeroTolerance = "UGC has zero tolerance for objectionable content or abusive users."

  static var hasAgreed: Bool { UserDefaults.standard.bool(forKey: key) }

  static func markAgreed() {
    UserDefaults.standard.set(true, forKey: key)
  }

  /// True once the reader has agreed (asking them now if they haven't); false keeps the post in
  /// the box. Shown over whatever is in front.
  static func ensureAgreed() async -> Bool {
    if hasAgreed { return true }
    guard let top = ExpressModerationActions.topController() else {
      Logger.module.error("Express terms: nothing to ask over; posting")
      return true
    }
    return await withCheckedContinuation { continuation in
      let alert = UIAlertController(
        title: "Before you post",
        message: "By posting, you agree to the Terms of Use and Privacy Policy. \(zeroTolerance)",
        preferredStyle: .alert
      )
      let agree = UIAlertAction(title: "Agree", style: .default) { _ in
        Task { @MainActor in markAgreed() }
        continuation.resume(returning: true)
      }
      alert.addAction(agree)
      alert.addAction(
        UIAlertAction(title: "Terms of Use", style: .default) { _ in
          continuation.resume(returning: false)
          Task { @MainActor in ExpressLegal.open(ExpressLegalLinks.termsOfUse) }
        }
      )
      alert.addAction(
        UIAlertAction(title: "Privacy Policy", style: .default) { _ in
          continuation.resume(returning: false)
          Task { @MainActor in ExpressLegal.open(ExpressLegalLinks.privacyPolicy) }
        }
      )
      alert.addAction(
        UIAlertAction(title: "Cancel", style: .cancel) { _ in
          continuation.resume(returning: false)
        }
      )
      alert.preferredAction = agree
      top.present(alert, animated: true)
    }
  }
}

/// Opens the legal pages in the in-app browser the comments use for documents, over whatever is
/// in front.
@MainActor
enum ExpressLegal {
  static func open(_ url: URL, over presenter: UIViewController? = nil) {
    guard let top = presenter ?? ExpressModerationActions.topController() else { return }
    ExpressDocumentBrowser.present(url, over: top)
  }
}

// MARK: - Window toast

/// A toast over the whole window, for when the screen it's about has gone (the profile after the
/// account is deleted) or has no toast host. It wears the comments toast's look and never takes
/// touches.
@MainActor
enum ExpressWindowToast {
  static func show(_ message: String, seconds: TimeInterval = 3.5) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    guard let window = scene?.keyWindow else { return }

    let label = UILabel()
    label.text = message
    label.font = .systemFont(ofSize: 14, weight: .medium)
    label.textColor = ExpressProfileColors.toastText
    label.numberOfLines = 3
    label.textAlignment = .center
    label.translatesAutoresizingMaskIntoConstraints = false

    let toast = UIView()
    toast.isUserInteractionEnabled = false
    toast.backgroundColor = ExpressProfileColors.toastBackground
    toast.layer.cornerRadius = 20
    toast.layer.cornerCurve = .continuous
    toast.layer.shadowColor = UIColor.black.cgColor
    toast.layer.shadowOpacity = 0.2
    toast.layer.shadowRadius = 6
    toast.layer.shadowOffset = CGSize(width: 0, height: 3)
    toast.translatesAutoresizingMaskIntoConstraints = false
    toast.addSubview(label)
    window.addSubview(toast)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 16),
      label.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -16),
      label.topAnchor.constraint(equalTo: toast.topAnchor, constant: 10),
      label.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -10),
      toast.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
      toast.centerXAnchor.constraint(equalTo: window.centerXAnchor),
      toast.leadingAnchor.constraint(greaterThanOrEqualTo: window.leadingAnchor, constant: 24),
      toast.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -100),
    ])
    window.layoutIfNeeded()

    UIAccessibility.post(notification: .announcement, argument: message)
    toast.alpha = 0
    toast.transform = CGAffineTransform(translationX: 0, y: 8)
    UIView.animate(withDuration: 0.29, delay: 0, options: [.curveEaseOut]) {
      toast.alpha = 1
      toast.transform = .identity
    } completion: { _ in
      UIView.animate(withDuration: 0.36, delay: seconds, options: [.curveEaseIn]) {
        toast.alpha = 0
        toast.transform = CGAffineTransform(translationX: 0, y: 8)
      } completion: { _ in
        toast.removeFromSuperview()
      }
    }
  }
}
