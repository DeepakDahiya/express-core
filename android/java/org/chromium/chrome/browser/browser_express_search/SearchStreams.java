/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.app.Activity;
import android.os.Bundle;

import androidx.annotation.Nullable;
import androidx.fragment.app.FragmentActivity;
import androidx.fragment.app.FragmentManager;

import org.chromium.base.Log;
import org.chromium.chrome.browser.app.helpers.ProfileAvatar;
import org.chromium.chrome.browser.browser_express_comments.BrowserExpressCommentsBottomSheetFragment;
import org.chromium.chrome.browser.browser_express_comments.SourceChip;
import org.chromium.chrome.browser.ntp.Post;
import org.chromium.chrome.browser.ntp.SubPost;

/**
 * Opens the app's own comments sheet and vertical stream for the social search results (03 and 04
 * "Stream"): the takes a compiled answer gathered from several posts, or the exact post's stream.
 * The stream sits over the results page, so Back from it lands on the page. Each opener says when
 * the stream closes and how far the reader got.
 */
public final class SearchStreams {
    private static final String TAG = "SearchStreams";
    /** The tag BraveActivity uses too, so only one comments sheet is ever up. */
    private static final String SHEET_TAG = "BrowserExpressCommentsBottomSheetFragment";

    /** Hears the stream close. */
    public interface OnClosed {
        /** {@code seen}: the furthest take read, 1-based in the stream's own numbering; 0 for none. */
        void onClosed(int seen, int total);
    }

    private SearchStreams() {}

    /**
     * Case 1: the compiled takes ({@link SearchUgc#compiledTakesJson}) as one stream that fetches
     * nothing and posts nothing (no comment box, no "Add your take"), opening at take
     * {@code openAt} (0-based), under {@code title}.
     *
     * @return whether the stream opened.
     */
    public static boolean openTakes(Activity activity, String takesJson, String title, int openAt,
            @Nullable OnClosed onClosed) {
        Bundle args = new Bundle();
        args.putString(BrowserExpressCommentsBottomSheetFragment.COMMENTS_FOR,
                BrowserExpressCommentsBottomSheetFragment.COMMENTS_FOR_TAKES);
        args.putString(BrowserExpressCommentsBottomSheetFragment.OPEN_KEYBOARD, "false");
        args.putString(BrowserExpressCommentsBottomSheetFragment.STREAM_TAKES_JSON, takesJson);
        args.putString(BrowserExpressCommentsBottomSheetFragment.STREAM_TITLE, title);
        if (openAt > 0) {
            args.putInt(BrowserExpressCommentsBottomSheetFragment.STREAM_OPEN_AT_INDEX, openAt + 1);
        }
        return show(activity, args, onClosed);
    }

    /**
     * Case 2: {@code post}'s stream, as a feed card opens it, plus:
     *
     * @param leadTakeId a take to play first (a tapped tile); the stream then continues #1, #2…
     *         without it. Null for none.
     * @param resumeAt the take to open at, 1-based (Resume); 0 for the top. Ignored with a lead.
     * @param title the stream's title in place of the hashtag (a new conversation's quoted search);
     *         null for the hashtag.
     * @param founderId whose take reads "Started this conversation"; null for none.
     * @return whether the stream opened.
     */
    public static boolean openPost(Activity activity, Post post, @Nullable String leadTakeId,
            int resumeAt, @Nullable String title, @Nullable String founderId,
            @Nullable OnClosed onClosed) {
        SubPost sub = post.getSubPost();
        Bundle args = new Bundle();
        args.putString(BrowserExpressCommentsBottomSheetFragment.COMMENTS_FOR, "post");
        args.putString(BrowserExpressCommentsBottomSheetFragment.POST_ID, post.getId());
        args.putString(BrowserExpressCommentsBottomSheetFragment.POST_USERNAME,
                sub != null ? "@" + nonNull(sub.getAuthorUsername())
                            : nonNull(post.getPublisherName()));
        args.putString(BrowserExpressCommentsBottomSheetFragment.POST_CONTENT, caption(post));
        args.putString(BrowserExpressCommentsBottomSheetFragment.POST_AVATAR_URL,
                sub != null ? ProfileAvatar.resolve(
                        sub.getAuthorProfilePicture(), sub.getAuthorUsername())
                            : ProfileAvatar.resolve(
                                    post.getPublisherImageUrl(), post.getPublisherName()));
        args.putString(BrowserExpressCommentsBottomSheetFragment.OPEN_KEYBOARD, "false");
        args.putBundle(BrowserExpressCommentsBottomSheetFragment.POST_SOURCE_MEDIA,
                SourceChip.postMedia(
                        urlOrNull(sub != null ? sub.getMediaImageUrl() : post.getImageUrl()),
                        sub != null ? urlOrNull(sub.getMediaVideoUrl()) : null,
                        post.getAudioUrl(),
                        post.getAudioDurationMs(),
                        post.getCreatedAtMs(),
                        post.getHashtag(),
                        post.getCommentCount(),
                        post.getReactionCount()));
        if (leadTakeId != null) {
            args.putString(BrowserExpressCommentsBottomSheetFragment.STREAM_LEAD_TAKE_ID,
                    leadTakeId);
        } else if (resumeAt > 0) {
            args.putInt(BrowserExpressCommentsBottomSheetFragment.STREAM_OPEN_AT_INDEX, resumeAt);
        }
        if (title != null) {
            args.putString(BrowserExpressCommentsBottomSheetFragment.STREAM_TITLE, title);
        }
        if (founderId != null) {
            args.putString(BrowserExpressCommentsBottomSheetFragment.STREAM_FOUNDER_ID, founderId);
        }
        return show(activity, args, onClosed);
    }

    /** Whether a comments sheet is already up (a second one is never stacked). */
    public static boolean isOpen(Activity activity) {
        return activity instanceof FragmentActivity
                && ((FragmentActivity) activity).getSupportFragmentManager().findFragmentByTag(
                           SHEET_TAG)
                != null;
    }

    private static boolean show(Activity activity, Bundle args, @Nullable OnClosed onClosed) {
        if (!(activity instanceof FragmentActivity)) return false;
        FragmentManager manager = ((FragmentActivity) activity).getSupportFragmentManager();
        if (manager.isStateSaved() || manager.findFragmentByTag(SHEET_TAG) != null) return false;
        try {
            BrowserExpressCommentsBottomSheetFragment sheet =
                    BrowserExpressCommentsBottomSheetFragment.newInstance(true);
            sheet.setArguments(args);
            if (onClosed != null) sheet.setStreamListener(onClosed::onClosed);
            sheet.show(manager, SHEET_TAG);
            return true;
        } catch (RuntimeException e) {
            Log.e(TAG, "Could not open the stream: " + e);
            return false;
        }
    }

    /** The card's caption, as the feed card shows it (PostListAdapter#cardCaption). */
    private static String caption(Post post) {
        SubPost sub = post.getSubPost();
        if (sub != null) return nonNull(sub.getContent());
        String title = nonNull(post.getTitle());
        String content = Boolean.TRUE.equals(post.getShowFull()) ? nonNull(post.getContent()) : "";
        if (title.isEmpty()) return content;
        return content.isEmpty() ? title : title + "\n" + content;
    }

    private static String nonNull(@Nullable String value) {
        return value != null ? value : "";
    }

    private static @Nullable String urlOrNull(@Nullable String value) {
        return value == null || value.isEmpty() || "null".equals(value) ? null : value;
    }
}
