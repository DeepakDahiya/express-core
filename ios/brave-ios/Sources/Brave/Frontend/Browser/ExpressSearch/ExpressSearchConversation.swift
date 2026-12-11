// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Combine
import CoreImage
import ExpressCore
import SwiftUI
import UIKit
import os.log

// Start conversation (Android's `SearchConversation`, handoff spec/07 and spec/08): the locked
// "Add your take" composer in its new-conversation form over the blurred results page, and what
// happens on Send.
//
// The composer is the comments' own box (`ExpressCommentComposer` with its take sheet) in the
// new-conversation form Android's comments sheet calls `search_new`: the quoted search as the
// topic card's title, "New conversation" beneath it, real faces from `composerAvatars` (emoji
// only with fewer than 3) and "Start the conversation" in the field. Closing it keeps a
// non-empty draft for as long as the results page is open.
//
// Send is optimistic (07 · Upload): the composer drops away and the Comments button plays
// "your reaction lives here" at once (`ExpressSearchButtonFeedback.conversationSending`), while
// in the background the conversation is started (`POST /v1/search/conversation`) and the take
// posted on it through the comments' upload manager. If either step fails the button reverts
// and offers Retry (08), which carries on from the step that failed with the same take; the
// composer is not reopened.

/// What the comment box hands Start conversation (`ExpressCommentComposer.conversation`).
struct ExpressNewConversationHandoff {
  /// The files kept from the last time the composer closed on this results page.
  var draftItems: [ExpressDraftItem]
  /// Send, with the trimmed text and the files. False keeps the composer (a sign-in first).
  var onSend: (String, [ExpressDraftItem]) -> Bool
  /// Closed without sending (×, the scrim, a swipe down), holding this text and these files.
  var onClose: (String, [ExpressDraftItem]) -> Void
}

@MainActor
enum ExpressSearchConversation {
  /// Opens the composer over `page` (the results page, from the case 3/4 card or its pill).
  /// `feedback` is the Comments button's side, asked for when each step lands.
  static func open(
    query: String,
    avatars: [ExpressSearchAvatar],
    over page: UIViewController,
    feedback: @escaping () -> ExpressSearchButtonFeedback?
  ) {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty, page.viewIfLoaded?.window != nil else { return }
    // One composer at a time (Android checks for its sheet's tag).
    if let presented = page.presentedViewController, !presented.isBeingDismissed { return }

    let draft = ExpressSearchConversationDrafts.shared.draft(for: page)
    let model = ExpressSearchComposerModel(
      query: query,
      // Real people active around this search; a new conversation has no one else yet.
      faces: avatars.compactMap(\.faceURL),
      draftText: draft.text,
      draftItems: draft.items,
      backdrop: page.view.window.flatMap { ExpressSearchBackdrop.blurredSnapshot(of: $0) }
    )
    let host = UIHostingController(rootView: ExpressSearchConversationView(model: model))
    host.view.backgroundColor = .clear
    host.view.accessibilityViewIsModal = true
    host.modalPresentationStyle = .overFullScreen
    // The sheet is ink whatever the app's appearance (spec/07).
    host.overrideUserInterfaceStyle = .dark

    final class Box {
      weak var host: UIViewController?
      weak var page: UIViewController?
    }
    let box = Box()
    box.host = host
    box.page = page
    model.onClosed = { text, items in
      // An empty draft is discarded; anything written stays until the page closes.
      if let page = box.page {
        ExpressSearchConversationDrafts.shared.keep(text, items, for: page)
      }
      box.host?.dismiss(animated: false)
    }
    model.onSent = { content, items in
      ExpressSearchConversationDrafts.shared.clear()
      let send = ExpressSearchConversationSend(
        query: query,
        content: content,
        items: items,
        feedback: feedback
      )
      // 07 §2: the composer has dropped away; the page closes back into the Comments button as
      // the take lifts off. The button hears of the send before anything can fail.
      let lift = {
        feedback()?.conversationSending(query: query, take: send.sentTake)
        send.start()
      }
      if let host = box.host, host.presentingViewController != nil {
        host.dismiss(animated: false, completion: lift)
      } else {
        lift()
      }
    }
    page.present(host, animated: false)
  }
}

// MARK: - The draft a closed composer left

/// The draft a closed composer left, for the page it was written on (07 §1, Android's
/// `sDraftPage`). Another page, or the page gone, starts empty.
@MainActor
final class ExpressSearchConversationDrafts {
  static let shared = ExpressSearchConversationDrafts()

  private weak var page: UIViewController?
  private var text = ""
  private var items: [ExpressDraftItem] = []

  func draft(for page: UIViewController) -> (text: String, items: [ExpressDraftItem]) {
    guard self.page === page else {
      clear()
      self.page = page
      return ("", [])
    }
    return (text, items)
  }

  func keep(_ text: String, _ items: [ExpressDraftItem], for page: UIViewController) {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !items.isEmpty else {
      clear()
      return
    }
    self.page = page
    self.text = text
    self.items = items
  }

  func clear() {
    text = ""
    items = []
  }
}

// MARK: - The composer

/// The composer's state: the take sheet in its new-conversation form, the draft, and whether it
/// is up (it rises and drops away itself, over a still of the page).
@MainActor
final class ExpressSearchComposerModel: ObservableObject {
  let query: String
  let take: ExpressTakeSheetModel
  /// The comment box works on a comments list. A conversation that hasn't started has none:
  /// nothing is ever loaded or posted through this one.
  let list: ExpressCommentsListModel
  @Published var draft: String
  let draftItems: [ExpressDraftItem]
  /// The results page as it was, blurred 10 pt.
  let backdrop: UIImage?
  @Published private(set) var isShown = false
  /// Signed out in India: a sign-in comes before the send (the comments' `needsSignIn`).
  @Published var needsSignIn = false
  var onClosed: ((String, [ExpressDraftItem]) -> Void)?
  var onSent: ((String, [ExpressDraftItem]) -> Void)?
  private var isLeaving = false

  init(
    query: String,
    faces: [URL],
    draftText: String,
    draftItems: [ExpressDraftItem],
    backdrop: UIImage?
  ) {
    self.query = query
    self.draft = draftText
    self.draftItems = draftItems
    self.backdrop = backdrop
    take = ExpressTakeSheetModel(isEnabled: true)
    list = ExpressCommentsListModel(mode: .root(.post(id: "", title: query)))
    take.openNewConversation(query: query, faces: faces)
  }

  var handoff: ExpressNewConversationHandoff {
    ExpressNewConversationHandoff(
      draftItems: draftItems,
      onSend: { [weak self] text, items in self?.send(text, items) ?? false },
      onClose: { [weak self] text, items in self?.close(text, items) }
    )
  }

  /// Rises over the page: ≈340 ms ease-out, or a 200 ms fade with Reduce Motion (spec/08).
  func appear() {
    guard !isShown, !isLeaving else { return }
    let animation: Animation =
      UIAccessibility.isReduceMotionEnabled
      ? .easeOut(duration: 0.2)
      : .timingCurve(0.2, 0.9, 0.25, 1, duration: 0.34)
    withAnimation(animation) { isShown = true }
  }

  /// The scrim, a swipe down or Escape: the box closes itself, with what it holds.
  func requestClose() {
    guard isShown, !isLeaving else { return }
    take.isPickerShown = false
    take.requestClose()
  }

  private func send(_ text: String, _ items: [ExpressDraftItem]) -> Bool {
    guard !isLeaving, !text.isEmpty || !items.isEmpty else { return false }
    // As the comments sheet's `ensureAccount`: in India a sign-in comes first. Elsewhere the
    // send makes a guest account in the background if there's no account yet.
    if ExpressAccount.shared.validAccessToken == nil, ExpressAccount.isIndia {
      needsSignIn = true
      return false
    }
    leave { [weak self] in self?.onSent?(text, items) }
    return true
  }

  private func close(_ text: String, _ items: [ExpressDraftItem]) {
    leave { [weak self] in self?.onClosed?(text, items) }
  }

  /// Drops away (≈220 ms; a 200 ms fade with Reduce Motion), then `then`.
  private func leave(then: @escaping () -> Void) {
    guard !isLeaving else { return }
    isLeaving = true
    let animation: Animation =
      UIAccessibility.isReduceMotionEnabled
      ? .easeOut(duration: 0.2)
      : .timingCurve(0.4, 0, 1, 1, duration: 0.22)
    withAnimation(animation) {
      isShown = false
    } completion: {
      then()
    }
  }
}

/// The composer over the results page: the page blurred under a `rgba(11,13,12,.45)` scrim,
/// and the ink sheet at the bottom with the keyboard up (spec/07 §1).
struct ExpressSearchConversationView: View {
  @ObservedObject var model: ExpressSearchComposerModel
  @FocusState private var focused: Bool
  @State private var dragOffset: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack(alignment: .bottom) {
      backdrop
      if model.isShown {
        sheet
          .offset(y: dragOffset)
          .transition(reduceMotion ? .opacity : .move(edge: .bottom))
      }
    }
    .onAppear { model.appear() }
    .expressSignInPrompt($model.needsSignIn)
  }

  private var backdrop: some View {
    ZStack {
      if let image = model.backdrop {
        Image(uiImage: image)
          .resizable()
          .accessibilityHidden(true)
      }
      Color(red: 11 / 255, green: 13 / 255, blue: 12 / 255).opacity(0.45)
    }
    .ignoresSafeArea()
    .opacity(model.isShown ? 1 : 0)
    .contentShape(Rectangle())
    .onTapGesture { model.requestClose() }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Close")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { model.requestClose() }
  }

  private var sheet: some View {
    ExpressCommentComposer(
      model: model.list,
      draft: $model.draft,
      focused: $focused,
      take: model.take,
      conversation: model.handoff
    )
    .overlay(alignment: .top) { dragStrip }
    // The keyboard opens at once (07 §1), as soon as the field is in.
    .onAppear { DispatchQueue.main.async { focused = true } }
    .accessibilityAction(.escape) { model.requestClose() }
  }

  /// The sheet's top strip (the handle, left of ×): dragging pulls the sheet down, and far or
  /// fast enough closes it.
  private var dragStrip: some View {
    HStack(spacing: 0) {
      Color.clear
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 4)
            .onChanged { value in dragOffset = max(0, value.translation.height) }
            .onEnded { value in
              if value.translation.height > 90 || value.predictedEndTranslation.height > 220 {
                // It leaves from where the finger left it.
                model.requestClose()
              } else {
                withAnimation(ExpressSearchStyle.easeOut(0.25)) { dragOffset = 0 }
              }
            }
        )
      // × keeps its own taps.
      Color.clear
        .frame(width: 56)
        .allowsHitTesting(false)
    }
    .frame(height: 44)
    .accessibilityHidden(true)
  }
}

// MARK: - The page behind

@MainActor
enum ExpressSearchBackdrop {
  private static let context = CIContext()

  /// What `view` shows, blurred 10 pt (spec/07 "page blur up to 10 px"). Drawn at 1× (it is
  /// blurred anyway) so it's quick.
  static func blurredSnapshot(of view: UIView) -> UIImage? {
    let bounds = view.bounds
    guard bounds.width > 0, bounds.height > 0 else { return nil }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let still = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
      _ = view.drawHierarchy(in: bounds, afterScreenUpdates: false)
    }
    guard let input = CIImage(image: still) else { return nil }
    let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 10).cropped(to: input.extent)
    guard let image = context.createCGImage(blurred, from: input.extent) else { return nil }
    return UIImage(cgImage: image)
  }
}

// MARK: - The send, in the background

/// One first take on its way (Android's `SearchConversation.Send`): the conversation, then the
/// take on it. It outlives the composer and the results page, which have gone by the time either
/// lands, and reports to the Comments button.
@MainActor
final class ExpressSearchConversationSend {
  /// Sends still going, or failed and waiting on Retry.
  private static var active: [ObjectIdentifier: ExpressSearchConversationSend] = [:]

  let query: String
  let content: String
  let items: [ExpressDraftItem]
  /// The small white card that lifts off into the button.
  let sentTake: ExpressSearchSentTake
  private let feedback: () -> ExpressSearchButtonFeedback?
  private var postID: String?
  private var created = false
  private var job: ExpressCommentUploads.Job?
  private var jobWatch: AnyCancellable?
  private var isStarting = false
  private var reported = false

  init(
    query: String,
    content: String,
    items: [ExpressDraftItem],
    feedback: @escaping () -> ExpressSearchButtonFeedback?
  ) {
    self.query = query
    self.content = content
    self.items = items
    self.feedback = feedback
    let profile = ExpressProfileModel.shared
    let handle =
      [profile.me?.username, ExpressAccount.shared.claims?.username]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty }
    sentTake = ExpressSearchSentTake(
      faceURL: profile.avatarURL,
      // No account yet (the send makes a guest one): Android leaves the handle empty.
      handle: handle ?? "",
      text: content.isEmpty ? (items.first?.label ?? "") : content
    )
  }

  func start() {
    Self.active[ObjectIdentifier(self)] = self
    startConversation()
  }

  /// Retry (08): carries on from the step that failed, with the same take.
  func retry() {
    guard postID != nil else {
      startConversation()
      return
    }
    if let job {
      switch job.state {
      case .failed:
        // Resends only the files not up yet.
        watch(job)
        ExpressCommentUploads.shared.retry(job)
        return
      case .uploading, .posted:
        // Already going again (from its card's own Retry in the post's comments).
        return
      case .cancelled:
        ExpressCommentUploads.shared.remove(job)
      }
    }
    sendTake()
  }

  // MARK: Steps

  /// Starts (or finds) the conversation titled with the search.
  private func startConversation() {
    guard !isStarting else { return }
    isStarting = true
    Task { await self.runStart() }
  }

  private func runStart() async {
    let account = ExpressAccount.shared
    let hadAccount = account.validAccessToken != nil
    guard await ensureAccount() else {
      isStarting = false
      Logger.module.error("Express search: no account to start the conversation with")
      fail()
      return
    }
    // Making the account is announced as a comment's send announces it
    // (`ensureAccountForSend`).
    if !hadAccount, account.validAccessToken != nil, let username = account.claims?.username {
      ExpressCommentUploads.shared.announceAccountCreated(username: username)
    }
    let result = await ExpressSearchClient.shared.startConversation(query: query)
    isStarting = false
    switch result {
    case .started(let postID, _, let created):
      self.postID = postID
      self.created = created
      sendTake()
    case .failed(let error):
      Logger.module.error("Express search: couldn't start the conversation: \(error, privacy: .public)")
      fail()
    }
  }

  /// An account to write with, as the comments sheet makes sure of one: a guest account outside
  /// India. In India the composer asked for a sign-in before Send; one that has lapsed since
  /// can't be replaced with a guest.
  private func ensureAccount() async -> Bool {
    let account = ExpressAccount.shared
    if account.validAccessToken != nil { return true }
    // Debug dry runs make nothing on the server; the start then fails without posting.
    if ExpressDebug.isDryRun { return true }
    if ExpressAccount.isIndia { return false }
    return await account.ensureGuestAccount()
  }

  /// Posts the take as the conversation's first, as any take on a post is.
  private func sendTake() {
    guard let postID else { return }
    let job = ExpressCommentUploads.shared.start(
      content: content,
      items: items,
      parent: .post(id: postID),
      topic: ExpressSearchStyle.quoted(query)
    )
    self.job = job
    watch(job)
    report()
  }

  /// Follows the take's upload (its state changes on the main actor).
  private func watch(_ job: ExpressCommentUploads.Job) {
    jobWatch = job.$state
      .dropFirst()
      .sink { [weak self] state in
        MainActor.assumeIsolated { self?.jobChanged(state) }
      }
  }

  private func jobChanged(_ state: ExpressCommentUploads.State) {
    switch state {
    case .uploading:
      break
    case .posted:
      jobWatch = nil
      // The search now resolves to the new post (07 §3).
      ExpressSearchClient.shared.invalidate(query)
      if let postID { feedback()?.conversationPosted(query: query, postID: postID) }
      Self.active[ObjectIdentifier(self)] = nil
    case .failed, .cancelled:
      Logger.module.error("Express search: the first take did not post")
      fail()
    }
  }

  private func fail() {
    feedback()?.conversationFailed(query: query) { [weak self] in self?.retry() }
  }

  /// `Commented`, as every take is reported, once per send however many retries it took.
  private func report() {
    guard !reported else { return }
    reported = true
    ExpressAnalytics.shared.capture(
      "Commented",
      [
        "content": content, "type": "post", "post_id": postID,
        "attachments": items.count,
        "attachment_kinds": items.map(\.kind.rawValue).joined(separator: ","),
        "from_take_sheet": true, "from_search": true, "new_conversation": created,
      ]
    )
  }
}
