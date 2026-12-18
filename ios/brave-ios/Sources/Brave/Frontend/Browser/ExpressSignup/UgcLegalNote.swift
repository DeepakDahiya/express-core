// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import UIKit

/// "By continuing, you agree to the Terms of Use and Privacy Policy. UGC has zero tolerance for
/// objectionable content or abusive users.", under the sign-up's main button (App Store guideline
/// 1.2). The two names open their pages in the in-app browser, over the sign-up. Taps are found
/// the way the code step's "Edit" finds them, so the text can't be selected.
final class UgcLegalNote: UITextView {
  private var links: [(range: NSRange, url: URL)] = []

  init() {
    super.init(frame: .zero, textContainer: nil)
    isEditable = false
    isSelectable = false
    isScrollEnabled = false
    backgroundColor = .clear
    textContainerInset = .zero
    textContainer.lineFragmentPadding = 0
    build()
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func build() {
    let terms = "Terms of Use"
    let privacy = "Privacy Policy"
    let sentence =
      "By continuing, you agree to the \(terms) and \(privacy). \(ExpressTermsConsent.zeroTolerance)"
    let font = UgcSignupFonts.text(12, 400)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = max(0, 17 - (font.ascender - font.descender))
    let text = NSMutableAttributedString(
      string: sentence,
      attributes: [.font: font, .foregroundColor: UgcSignupColors.faint, .paragraphStyle: paragraph]
    )
    links = []
    for (name, url) in [(terms, ExpressLegalLinks.termsOfUse), (privacy, ExpressLegalLinks.privacyPolicy)] {
      let range = (sentence as NSString).range(of: name)
      guard range.location != NSNotFound else { continue }
      text.addAttributes(
        [
          .font: UgcSignupFonts.text(12, 500),
          .foregroundColor: UgcSignupColors.sub,
          .underlineStyle: NSUnderlineStyle.single.rawValue,
        ],
        range: range
      )
      links.append((range, url))
    }
    attributedText = text

    accessibilityLabel = sentence
    accessibilityTraits = .staticText
    accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "Open \(terms)") { _ in
        ExpressLegal.open(ExpressLegalLinks.termsOfUse)
        return true
      },
      UIAccessibilityCustomAction(name: "Open \(privacy)") { _ in
        ExpressLegal.open(ExpressLegalLinks.privacyPolicy)
        return true
      },
    ]
  }

  @objc private func tapped(_ gesture: UITapGestureRecognizer) {
    let point = gesture.location(in: self)
    guard let position = closestPosition(to: point) else { return }
    let index = offset(from: beginningOfDocument, to: position)
    guard let link = links.first(where: { index >= $0.range.location && index <= NSMaxRange($0.range) })
    else { return }
    ExpressLegal.open(link.url)
  }
}
