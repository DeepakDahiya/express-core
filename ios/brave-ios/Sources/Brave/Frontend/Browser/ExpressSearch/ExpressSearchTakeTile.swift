// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import SwiftUI
import UIKit

/// One take as a preview tile (Android's `TakeTile`; spec/03 "Video tile" / "Text tile", spec/04
/// take tiles). A video or picture take shows its real still with a play glyph (video), the face,
/// a quiet handle and the duration, nothing else; a text take is a warm-white quote tile with a
/// large opening quote mark and the matched words under the wasabi marker. The tile takes the
/// size it's given. A still that fails to load keeps the frame and the play glyph, so the tile
/// never collapses.
struct ExpressSearchTakeTile: View {
  enum Style {
    /// Case 1: play 34 / triangle 11, face + handle + duration, inset 9.
    case compiled
    /// Case 2's static tiles: play 32 / triangle 10, face + duration, inset 8.
    case post
  }

  let take: ExpressComment
  var style: Style = .compiled
  var matchedWords: [String] = []
  /// Text tiles: at most this many lines (4; 12 when the tile fills the column).
  var textClamp = 4
  /// The ink "+N" pill in the top-right corner; 0 for none.
  var plusCount = 0

  var body: some View {
    ZStack {
      if take.searchPageIsText {
        ExpressSearchTextTile(take: take, matchedWords: matchedWords, clamp: textClamp)
      } else {
        visual
      }
    }
    .overlay(alignment: .topTrailing) {
      if plusCount > 0 {
        ExpressSearchPlusPill(count: plusCount)
          .padding(8)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .contentShape(RoundedRectangle(cornerRadius: 12))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(take.searchPageDescription)
  }

  private var visual: some View {
    let post = style == .post
    let inset: CGFloat = post ? 8 : 9
    return ZStack {
      ExpressSearchStyle.inkRaised
      ExpressSearchPageStill(take: take)
      // linear-gradient(180deg, rgba(0,0,0,0) 55%, rgba(0,0,0,.7) 100%)
      LinearGradient(
        stops: [
          .init(color: .black.opacity(0), location: 0),
          .init(color: .black.opacity(0), location: 0.55),
          .init(color: .black.opacity(0.7), location: 1),
        ],
        startPoint: .top,
        endPoint: .bottom
      )
      if take.searchPageIsVideo {
        // The play glyph's centre sits at 46% of the tile's height.
        GeometryReader { proxy in
          ExpressSearchPagePlayCircle(size: post ? 32 : 34, triangle: post ? 10 : 11)
            .position(x: proxy.size.width / 2, y: proxy.size.height * 0.46)
        }
      }
      VStack(spacing: 0) {
        Spacer(minLength: 0)
        HStack(spacing: 0) {
          ExpressSearchPageFace(url: take.avatarURL, size: 20, ring: true)
          if post {
            Spacer(minLength: 0)
          } else {
            Text(take.searchPageHandle)
              .font(ExpressSearchStyle.inter(11, 500))
              .foregroundColor(ExpressSearchStyle.captionOnVideo)
              .lineLimit(1)
              .truncationMode(.tail)
              .padding(.horizontal, 5)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          if let duration = take.searchPageDuration {
            Text(duration)
              .font(ExpressSearchPageFonts.tabular(11, 600))
              .foregroundColor(.white)
              .lineLimit(1)
              .fixedSize()
          }
        }
        .padding(EdgeInsets(top: 0, leading: inset, bottom: inset, trailing: inset))
      }
    }
  }
}

/// A text take as a warm-white quote (also case 1's lead when no take has a picture, and a new
/// conversation's first take in its card).
struct ExpressSearchTextTile: View {
  let take: ExpressComment
  var matchedWords: [String] = []
  var clamp = 4

  private static let handleGrey = Color(expressHex: 0x5A5F5C)

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // The large opening quote mark: Inter 700 26/1 in a 15-tall slot (the glyph sits high).
      Text("\u{201C}")
        .font(ExpressSearchStyle.inter(26, 700))
        .foregroundColor(ExpressSearchStyle.ink)
        .fixedSize()
        .offset(y: -3)
        .frame(height: 15, alignment: .top)
        .accessibilityHidden(true)
      // Only whole lines: as many as the tile has room for, up to the clamp, then "…".
      Text(ExpressSearchMarks.marked(take.searchPageText, words: matchedWords, onDark: false))
        .font(ExpressSearchStyle.inter(13.5, 600))
        .lineSpacing(max(0, 18 - ExpressSearchStyle.uiInter(13.5, 600).lineHeight))
        .foregroundColor(ExpressSearchStyle.ink)
        .lineLimit(clamp)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 5)
      HStack(spacing: 6) {
        ExpressSearchPageFace(url: take.avatarURL, size: 20)
        Text(take.searchPageHandle)
          .font(ExpressSearchStyle.inter(11.5, 500))
          .foregroundColor(Self.handleGrey)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.top, 5)
    }
    .padding(EdgeInsets(top: 11, leading: 12, bottom: 10, trailing: 12))
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(ExpressSearchStyle.warmWhite)
  }
}

/// The "+N" on the last tile (spec/03: 24 tall, radius 12, padding 0 9, wasabi 700 12.5 tabular
/// on ink with a faint ring).
struct ExpressSearchPlusPill: View {
  let count: Int

  var body: some View {
    Text("+\(ExpressSearchPageFormat.count(count))")
      .font(ExpressSearchPageFonts.tabular(12.5, 700))
      .foregroundColor(ExpressSearchStyle.wasabi)
      .lineLimit(1)
      .padding(.horizontal, 9)
      .frame(height: 24)
      .background(
        RoundedRectangle(cornerRadius: 12)
          .fill(ExpressSearchStyle.ink)
          .overlay(
            RoundedRectangle(cornerRadius: 12)
              .strokeBorder(ExpressSearchStyle.hairlineOnInk, lineWidth: 1)
          )
      )
      .fixedSize()
      .accessibilityHidden(true)
  }
}
