/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.ntp;

import android.content.Context;

import androidx.annotation.Nullable;

import org.chromium.chrome.R;

/**
 * The "why this post" line on a card in the reader's personalized feed
 * (browser-express-node docs/feed-events.md §6). The server writes it in English; an interface
 * in any other language builds it from the line's kind and topic with the app's own strings.
 */
public final class WhyLine {
    private WhyLine() {}

    /** The line to show for {@code why}, or null to show none. */
    @Nullable
    public static String text(Context context, Post.Why why) {
        String language =
                context.getResources().getConfiguration().getLocales().get(0).getLanguage();
        if ("en".equals(language)) return why.text;
        String built = build(context, why);
        return built != null ? built : why.text;
    }

    @Nullable
    private static String build(Context context, Post.Why why) {
        switch (why.kind) {
            case "pinned":
                return context.getString(R.string.browser_express_why_pinned);
            case "explore":
                return context.getString(R.string.browser_express_why_explore);
            case "story":
                return context.getString(R.string.browser_express_why_story);
            case "interest":
                return why.topic != null
                        ? context.getString(R.string.browser_express_why_interest_topic, why.topic)
                        : context.getString(R.string.browser_express_why_interest);
            case "new":
                return context.getString(R.string.browser_express_why_new);
            case "trending":
                return context.getString(R.string.browser_express_why_trending);
            case "popular":
                return context.getString(R.string.browser_express_why_popular);
            default:
                return null;
        }
    }
}
