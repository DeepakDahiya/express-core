// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

/// Settings › Your feed (Android's `BrowserExpressFeedPreferences`; browser-express-node
/// docs/feed-events.md, "Reader controls"): a switch for every topic the feed can show, the
/// hashtags the reader muted from a card's ⋯ menu, and "Reset my feed". A switch that is on means
/// the feed shows those stories. The screen draws itself again from each answer the server gives
/// to loading it.
enum ExpressFeedSettingsScreen {
  @MainActor static func make() -> UIViewController {
    let controller = UIHostingController(rootView: ExpressFeedSettingsView())
    controller.title = "Your feed"
    return controller
  }
}

struct ExpressFeedSettingsView: View {
  var body: some View {
    ExpressFeedSettingsForm()
      .expressToastHost()
  }
}

@MainActor
private final class ExpressFeedSettingsModel: ObservableObject {
  enum Status: Equatable {
    case loading
    case failed
    case loaded
  }

  @Published private(set) var status = Status.loading
  /// Every topic the feed can show, in the server's order.
  @Published private(set) var topics: [String] = []
  @Published private(set) var mutedTopics: Set<String> = []
  /// The hashtags muted when the screen last loaded. One turned back on stays listed (switched
  /// on) until the screen loads again, so the reader can change their mind.
  @Published private(set) var hashtags: [String] = []
  @Published private(set) var mutedHashtags: Set<String> = []

  private let controls = ExpressFeedControls.shared
  private var loadTask: Task<Void, Never>?

  func load() {
    status = .loading
    loadTask?.cancel()
    loadTask = Task { [weak self] in
      let state = await ExpressFeedControls.shared.load()
      guard let self, !Task.isCancelled else { return }
      self.show(state)
    }
  }

  /// Draws the switches from the server's answer; nil means loading them failed.
  private func show(_ state: ExpressFeedControls.State?) {
    guard let state else {
      status = .failed
      return
    }
    topics = state.topics.map { $0.lowercased() }
    mutedTopics = Set(state.mutedTopics.map { $0.lowercased() })
    hashtags = state.mutedHashtags
    mutedHashtags = Set(state.mutedHashtags)
    status = .loaded
  }

  func isShown(topic: String) -> Bool { !mutedTopics.contains(topic) }
  func isShown(hashtag: String) -> Bool { !mutedHashtags.contains(hashtag) }

  func setShown(topic: String, _ shown: Bool, onFailure: @escaping () -> Void) {
    let muted = !shown
    if muted { mutedTopics.insert(topic) } else { mutedTopics.remove(topic) }
    controls.setTopicMuted(topic, muted: muted) { [weak self] state in
      self?.changed(state, onFailure: onFailure)
    }
    ExpressAnalytics.shared.capture("Feed Topic Muted", ["topic": topic, "muted": muted])
  }

  func setShown(hashtag: String, _ shown: Bool, onFailure: @escaping () -> Void) {
    let muted = !shown
    if muted { mutedHashtags.insert(hashtag) } else { mutedHashtags.remove(hashtag) }
    controls.setHashtagMuted(hashtag, muted: muted) { [weak self] state in
      self?.changed(state, onFailure: onFailure)
    }
    ExpressAnalytics.shared.capture("Feed Hashtag Muted", ["hashtag": hashtag, "muted": muted])
  }

  /// The server's answer to a switch. The switches already say what was asked; a failure puts
  /// every switch back as the server has it.
  private func changed(_ state: ExpressFeedControls.State?, onFailure: () -> Void) {
    guard state == nil else { return }
    onFailure()
    loadTask?.cancel()
    loadTask = Task { [weak self] in
      let state = await ExpressFeedControls.shared.load()
      guard let self, !Task.isCancelled else { return }
      // Loading again after a failed save leaves the screen as it is if that fails too.
      if let state { self.show(state) }
    }
  }

  func reset() async -> Bool {
    ExpressAnalytics.shared.capture("Feed Reset")
    return await controls.reset()
  }
}

private struct ExpressFeedSettingsForm: View {
  @StateObject private var model = ExpressFeedSettingsModel()
  @State private var confirmsReset = false
  @Environment(\.expressToast) private var toast

  var body: some View {
    Form {
      if model.status != .loaded {
        Section {
          Button {
            model.load()
          } label: {
            Text(
              model.status == .loading
                ? "Loading…" : "Couldn't load your feed settings. Tap to try again."
            )
            .foregroundColor(Color(.secondaryLabel))
          }
          .disabled(model.status == .loading)
        }
      }
      if model.status == .loaded {
        if !model.topics.isEmpty {
          Section {
            ForEach(model.topics, id: \.self) { topic in
              Toggle(
                ExpressFeedControls.topicTitle(topic),
                isOn: Binding(
                  get: { model.isShown(topic: topic) },
                  set: { model.setShown(topic: topic, $0, onFailure: saveFailed) }
                )
              )
            }
          } header: {
            Text("Topics in your feed")
          } footer: {
            Text("Turn a topic off to stop seeing its stories.")
          }
        }
        Section {
          ForEach(model.hashtags, id: \.self) { hashtag in
            Toggle(
              "#\(hashtag)",
              isOn: Binding(
                get: { model.isShown(hashtag: hashtag) },
                set: { model.setShown(hashtag: hashtag, $0, onFailure: saveFailed) }
              )
            )
          }
        } header: {
          Text("Muted hashtags")
        } footer: {
          Text(
            model.hashtags.isEmpty
              ? "No muted hashtags. Hide one from a story's ⋯ menu."
              : "Turn a hashtag back on to see its stories again."
          )
        }
      }
      Section {
        Button {
          confirmsReset = true
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            Text("Reset my feed")
              .foregroundColor(Color(.label))
            Text(
              "Forget what your feed has learned from what you watch. Muted topics, hashtags and hidden stories stay hidden."
            )
            .font(.footnote)
            .foregroundColor(Color(.secondaryLabel))
          }
          .padding(.vertical, 2)
        }
      }
    }
    .tint(ExpressTrustColors.toggleOn)
    .navigationTitle("Your feed")
    .alert("Reset your feed?", isPresented: $confirmsReset) {
      Button("Cancel", role: .cancel) {}
      Button("Reset") {
        Task {
          let ok = await model.reset()
          toast(ok ? "Your feed has been reset" : "Couldn't reset your feed. Try again.")
        }
      }
    } message: {
      Text(
        "Your feed will forget what it has learned from what you watch and start fresh. Muted topics, muted hashtags and stories you marked Not interested stay hidden."
      )
    }
    .onAppear {
      if model.status == .loading { model.load() }
    }
  }

  private func saveFailed() {
    toast("Couldn't save that. Try again.")
  }
}
