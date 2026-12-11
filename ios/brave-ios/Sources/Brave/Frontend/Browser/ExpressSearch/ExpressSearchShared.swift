// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreText
import ExpressCore
import SwiftUI
import UIKit

// Social search (Android's `browser_express_search`; design handoff "search results"): what the
// Comments button, the results page and Start conversation share. The pieces:
//
// - The button (`Toolbars/Express/ExpressSearchButton*.swift`, `BVC+ExpressSearchButton.swift`):
//   the pill's search states (3a fan, 6a count-up, quiet, static, add comment), opening and
//   closing the results page as a circle from the button, and "your reaction lives here".
// - The results page (`ExpressSearch/ExpressSearchResults*.swift` and its heroes): the four
//   cases, the warm-white sheet of feed cards, loading and failure.
// - Streams and Start conversation (`ExpressSearch/ExpressSearchStreams.swift`,
//   `ExpressSearch/ExpressSearchConversation.swift`, `BVC+ExpressSearchStreams.swift`): the
//   comments stream for takes across posts or one post, and the new-conversation composer.
//
// `ExpressSearchClient` (ExpressCore) loads the answer; `ExpressSearchUGC` is the answer.

// MARK: - What the results page and Start conversation need from the browser

/// Implemented by `BrowserViewController`: the button's half in `BVC+ExpressSearchButton.swift`,
/// the streams' half in `BVC+ExpressSearchStreams.swift`.
@MainActor
protocol ExpressSearchHost: AnyObject {
  /// Case 1: the vertical stream of compiled takes (from several posts), opened at `index`
  /// (0-based) over `presenter`. `onClosed(seen, total)`: the furthest take the reader got to
  /// (1-based, 0 for none) and how many there were.
  func expressSearchOpenTakes(
    _ takes: [ExpressComment],
    title: String,
    at index: Int,
    from presenter: UIViewController,
    onClosed: @escaping (_ seen: Int, _ total: Int) -> Void
  )

  /// Case 2 and feed cards on the sheets: `post`'s stream over `presenter`.
  /// - `leadTakeID`: open at that take; swiping then plays #1, #2 … skipping it (spec/04).
  /// - `resumeAt`: otherwise, open at this take (1-based; 0 for the first).
  /// - `title`: shown in the stream's top bar in place of the hashtag (a new conversation's
  ///   quoted search), or nil.
  /// - `founderID`: that user's takes show "Started this conversation" in place of their age.
  func expressSearchOpenPost(
    _ post: ExpressPost,
    leadTakeID: String?,
    resumeAt: Int,
    title: String?,
    founderID: String?,
    from presenter: UIViewController,
    onClosed: @escaping (_ seen: Int, _ total: Int) -> Void
  )

  /// Cases 3 and 4: the locked composer in its new-conversation form over `presenter` (the
  /// results page, blurred behind it). Send carries on from there (spec/07).
  func expressSearchStartConversation(
    query: String,
    composerAvatars: [ExpressSearchAvatar],
    from presenter: UIViewController
  )

  /// Closes the results page back into the Comments button (the reverse circle), then
  /// `completion`. Does nothing but `completion` when no page is open.
  func expressSearchCloseResults(animated: Bool, completion: (() -> Void)?)

  /// AI search was switched off while the page was open: close it, then open the page's own
  /// comments, as on any other website.
  func expressSearchFallBackToPageComments()

  /// The button's side of Start conversation.
  var expressSearchButtonFeedback: ExpressSearchButtonFeedback? { get }
}

/// The Comments button's side of Start conversation (spec/07 §2, spec/08).
@MainActor
protocol ExpressSearchButtonFeedback: AnyObject {
  /// Send was tapped. Optimistically: the results page closes into the button, the take flies
  /// into it as a small white card, the button turns filled wasabi with "1" and the unseen
  /// dot, and the "Your reaction lives here" tooltip shows. Call once the composer is away.
  func conversationSending(query: String, take: ExpressSearchSentTake)

  /// The conversation started and the take posted. The button keeps its static count until the
  /// server answers `exact` for the search.
  func conversationPosted(query: String, postID: String)

  /// Starting the conversation or posting the take failed: the button reverts to what it
  /// showed before the send, and the website shows "Couldn't post your reaction" with Retry,
  /// which calls `retry` (it re-sends without reopening the composer).
  func conversationFailed(query: String, retry: @escaping () -> Void)
}

/// The take that lifts off after Send: a small white card with the author's face,
/// "<handle> · just now" and the text.
struct ExpressSearchSentTake {
  var faceURL: URL?
  var handle: String
  /// The take's text, or a short media label ("Photo", "Video", "Voice note") when it has none.
  var text: String
}

extension BrowserViewController: ExpressSearchHost {}

// MARK: - Style tokens (handoff tokens.json / spec/00)

enum ExpressSearchStyle {
  static let ink = Color(expressHex: 0x151A18)
  static let inkRaised = Color(expressHex: 0x232927)
  static let inkComposer = Color(expressHex: 0x1A201E)
  static let warmWhite = Color(expressHex: 0xFAF9F2)
  /// The only accent: pills, hit eyebrows, glyphs, rings.
  static let wasabi = Color(expressHex: 0xC4F032)
  /// The marker behind matched words on light surfaces.
  static let wasabiMarker = Color(red: 196 / 255, green: 240 / 255, blue: 50 / 255, opacity: 0.6)
  /// Matched words as text colour on dark surfaces.
  static let wasabiOnDark = Color(red: 196 / 255, green: 240 / 255, blue: 50 / 255, opacity: 0.8)
  /// Eyebrows and the search glyph for cases 3 and 4.
  static let greyEyebrow = Color(expressHex: 0x9AA09D)
  static let captionOnVideo = Color.white.opacity(0.72)
  static let hairlineOnInk = Color.white.opacity(0.14)
  static let feedBorder = Color(expressHex: 0xECEBE4)

  static let uiInk = UIColor(expressRGB: 0x151A18)
  static let uiWasabi = UIColor(expressRGB: 0xC4F032)

  /// The default ease-out, `cubic-bezier(.2,.9,.3,1)`.
  static func easeOut(_ duration: Double) -> Animation {
    .timingCurve(0.2, 0.9, 0.3, 1, duration: duration)
  }

  /// Ease-out-back with an overshoot of about 1.7, for bumps.
  static func easeOutBack(_ duration: Double) -> Animation {
    .timingCurve(0.34, 1.56, 0.64, 1, duration: duration)
  }

  /// Inter (the variable font the app ships, as on Android) at `size` points and CSS `weight`
  /// (100–900). Falls back to the system font if Inter isn't available.
  static func inter(_ size: CGFloat, _ weight: CGFloat) -> Font {
    Font(uiInter(size, weight))
  }

  static func uiInter(_ size: CGFloat, _ weight: CGFloat) -> UIFont {
    registerInter()
    let wghtAxis = 0x7767_6874  // 'wght'
    let descriptor = UIFontDescriptor(fontAttributes: [
      .family: "Inter",
      UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [
        wghtAxis: weight
      ],
    ])
    let font = UIFont(descriptor: descriptor, size: size)
    if font.familyName == "Inter" { return font }
    return .systemFont(ofSize: size, weight: systemWeight(weight))
  }

  private static var interRegistered = false

  private static func registerInter() {
    guard !interRegistered else { return }
    interRegistered = true
    guard !UIFont.familyNames.contains("Inter"),
      let url = Bundle.module.url(forResource: "Inter-Variable", withExtension: "ttf")
    else { return }
    CTFontManagerRegisterFontURLs([url] as CFArray, .process, true, nil)
  }

  private static func systemWeight(_ weight: CGFloat) -> UIFont.Weight {
    switch weight {
    case ..<250: return .light
    case ..<450: return .regular
    case ..<550: return .medium
    case ..<650: return .semibold
    case ..<750: return .bold
    case ..<850: return .heavy
    default: return .black
    }
  }

  /// The case 3 glow tint from the server's `topTint` ("#RRGGBB"), kept light enough that the
  /// glow shows on ink (spec/01). Grey when missing or unreadable.
  static func clampTint(_ hex: String?) -> Color {
    var value: UInt32 = 0x5C6870
    if let hex {
      let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
      if digits.count == 6, let parsed = UInt32(digits, radix: 16) { value = parsed }
    }
    var hue: CGFloat = 0
    var saturation: CGFloat = 0
    var brightness: CGFloat = 0
    var alpha: CGFloat = 0
    UIColor(expressRGB: value).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
    return Color(hue: hue, saturation: saturation, brightness: max(brightness, 0.55))
  }

  /// The quoted search for titles: “query”.
  static func quoted(_ query: String) -> String { "\u{201C}\(query)\u{201D}" }
}

extension Color {
  /// An opaque colour from 0xRRGGBB.
  init(expressHex rgb: UInt32) {
    self.init(
      red: Double((rgb >> 16) & 0xFF) / 255,
      green: Double((rgb >> 8) & 0xFF) / 255,
      blue: Double(rgb & 0xFF) / 255
    )
  }
}

// MARK: - The search glyph

/// The magnifier from the handoff: a ring and a handle, drawn at `size` points with round caps.
/// Wasabi (stroke 2.4 at 18 pt) for hits, grey (2.2) for cases 3 and 4.
struct ExpressSearchGlyph: View {
  var size: CGFloat = 18
  var color: Color = ExpressSearchStyle.wasabi
  /// Stroke width at an 18 pt glyph; scaled with `size`.
  var lineWidth: CGFloat = 2.4

  var body: some View {
    Canvas { context, canvas in
      let s = canvas.width / 24
      var ring = Path()
      ring.addEllipse(in: CGRect(x: 4 * s, y: 4 * s, width: 13 * s, height: 13 * s))
      var handle = Path()
      handle.move(to: CGPoint(x: 15 * s, y: 15 * s))
      handle.addLine(to: CGPoint(x: 20 * s, y: 20 * s))
      let style = StrokeStyle(lineWidth: lineWidth * canvas.width / 18, lineCap: .round)
      context.stroke(ring, with: .color(color), style: style)
      context.stroke(handle, with: .color(color), style: style)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

// MARK: - Matched words

enum ExpressSearchMarks {
  /// `text` with every whole-word, case-insensitive occurrence of `words` marked: a wasabi
  /// marker background on light surfaces, soft wasabi text on dark ones (spec/00 "Matched
  /// words"). Only words that actually matched are marked; empty `words` marks nothing.
  static func marked(_ text: String, words: [String], onDark: Bool) -> AttributedString {
    var attributed = AttributedString(text)
    for range in ranges(of: words, in: text) {
      guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
        let upper = AttributedString.Index(range.upperBound, within: attributed)
      else { continue }
      if onDark {
        attributed[lower..<upper].foregroundColor = ExpressSearchStyle.wasabiOnDark
      } else {
        attributed[lower..<upper].backgroundColor = ExpressSearchStyle.wasabiMarker
      }
    }
    return attributed
  }

  /// The ranges of `text` that are one of `words` (whole words, case and accents ignored).
  static func ranges(of words: [String], in text: String) -> [Range<String.Index>] {
    let wanted = Set(words.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) })
    guard !wanted.isEmpty else { return [] }
    var out: [Range<String.Index>] = []
    text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
      guard let word else { return }
      if wanted.contains(word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)) {
        out.append(range)
      }
    }
    return out
  }
}
