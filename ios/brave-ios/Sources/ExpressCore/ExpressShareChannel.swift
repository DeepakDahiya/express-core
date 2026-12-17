// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import UIKit

/// The app a story, or one of its takes, was shared to, as the `share` event's `channel`
/// ("whatsapp", "telegram", ... or the activity's own id), after Android's `ShareChannel`.
///
/// Android hears of the app picked in its chooser; here the share sheet's completion handler
/// says which activity was picked (`UIActivity.ActivityType`, a share extension's bundle id).
/// Closing the sheet without picking sends nothing.
public enum ExpressShareChannel {
  /// Share extensions by bundle id prefix, so other builds of the same app count too.
  private static let channelsByPrefix: [(prefix: String, channel: String)] = [
    ("net.whatsapp.", "whatsapp"),
    ("ph.telegra.", "telegram"),
    ("org.telegram.", "telegram"),
    ("com.burbn.instagram", "instagram"),
    ("com.facebook.Messenger", "messenger"),
    ("com.facebook.Facebook", "facebook"),
    ("com.atebits.Tweetie2", "x"),
    ("com.toyopagroup.picaboo", "snapchat"),
    ("com.linkedin.", "linkedin"),
    ("com.google.Gmail", "gmail"),
  ]

  /// The event's name for the activity a share went to; nil when none was picked.
  public static func channel(of activityType: UIActivity.ActivityType?) -> String? {
    guard let raw = activityType?.rawValue, !raw.isEmpty else { return nil }
    // Messages sends iMessage and SMS alike: Android's messaging apps are "sms".
    if activityType == .message { return "sms" }
    for entry in channelsByPrefix where raw.hasPrefix(entry.prefix) { return entry.channel }
    return raw
  }

  /// Reports the share of `postID` (and `takeID`, for a take) to the activity the reader
  /// picked. Call from the share sheet's completion handler; nothing is sent without a pick.
  @MainActor
  public static func report(
    activityType: UIActivity.ActivityType?,
    postID: String?,
    takeID: String?,
    slot: ExpressFeedSlot?
  ) {
    guard let postID, let channel = channel(of: activityType) else { return }
    ExpressFeedEvents.shared.recordShare(postID: postID, takeID: takeID, slot: slot, channel: channel)
  }
}
