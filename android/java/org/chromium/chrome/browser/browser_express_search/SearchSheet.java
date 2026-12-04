/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.annotation.SuppressLint;
import android.content.Context;
import android.graphics.drawable.GradientDrawable;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.Nullable;
import androidx.recyclerview.widget.LinearLayoutManager;
import androidx.recyclerview.widget.RecyclerView;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.ntp.Post;
import org.chromium.chrome.browser.ntp.PostListAdapter;

import java.util.ArrayList;
import java.util.List;

/**
 * The warm-white sheet under every results hero (00 · "Warm-white sheet"): top radius 24, a soft
 * shadow, overlapping the ink by 24, padding 18 12 32; an optional eyebrow and the title, then
 * the exact Home feed cards (PostListAdapter in its embedded mode). It scrolls with the page.
 * Cards rise in when {@link #arrive} runs.
 */
public final class SearchSheet extends LinearLayout {
    private final TextView mEyebrow;
    private final TextView mTitle;
    private final RecyclerView mCards;
    private final List<Post> mPosts = new ArrayList<>();
    private @Nullable PostListAdapter mAdapter;

    public SearchSheet(Context context) {
        super(context);
        setOrientation(VERTICAL);
        int r = SearchStyle.dp(context, 24);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(SearchStyle.WARM_WHITE);
        bg.setCornerRadii(new float[] {r, r, r, r, 0, 0, 0, 0});
        setBackground(bg);
        setElevation(SearchStyle.dpf(context, 8));
        setPadding(SearchStyle.dp(context, 12), SearchStyle.dp(context, 18),
                SearchStyle.dp(context, 12), SearchStyle.dp(context, 32));

        LinearLayout header = new LinearLayout(context);
        header.setOrientation(VERTICAL);
        header.setPadding(SearchStyle.dp(context, 4), 0, SearchStyle.dp(context, 4), 0);
        mEyebrow = new TextView(context);
        SearchStyle.eyebrow(mEyebrow, SearchStyle.SHEET_EYEBROW);
        mEyebrow.setVisibility(GONE);
        header.addView(mEyebrow, new LayoutParams(LayoutParams.WRAP_CONTENT,
                LayoutParams.WRAP_CONTENT));
        mTitle = new TextView(context);
        SearchStyle.type(mTitle, 700, 20f, 25f, -0.02f);
        mTitle.setTextColor(SearchStyle.INK);
        LayoutParams titleParams = new LayoutParams(LayoutParams.WRAP_CONTENT,
                LayoutParams.WRAP_CONTENT);
        titleParams.topMargin = SearchStyle.dp(context, 3);
        header.addView(mTitle, titleParams);
        header.setAccessibilityHeading(true);
        addView(header, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT));

        mCards = new RecyclerView(context);
        mCards.setLayoutManager(new LinearLayoutManager(context));
        mCards.setNestedScrollingEnabled(false);
        mCards.setItemAnimator(null);
        mCards.setOverScrollMode(OVER_SCROLL_NEVER);
        LayoutParams cardsParams = new LayoutParams(LayoutParams.MATCH_PARENT,
                LayoutParams.WRAP_CONTENT);
        cardsParams.topMargin = SearchStyle.dp(context, 12);
        addView(mCards, cardsParams);
    }

    /** Lays the sheet under a hero: 24 up over the ink. */
    public static LinearLayout.LayoutParams overlapParams(Context context) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        params.topMargin = -SearchStyle.dp(context, 24);
        return params;
    }

    /**
     * Shows {@code posts} as Home cards under {@code eyebrow} (null for none) and {@code title}.
     * {@code markWords}: the matched search words to mark in captions; null or empty for none.
     */
    @SuppressLint("NotifyDataSetChanged") // A new search replaces every card.
    public void bind(@Nullable String eyebrow, String title, List<Post> posts,
            @Nullable List<String> markWords) {
        mEyebrow.setVisibility(eyebrow != null ? VISIBLE : GONE);
        mEyebrow.setText(eyebrow);
        mTitle.setText(title);
        mPosts.clear();
        for (Post post : posts) {
            post.setMatchedWords(markWords);
            mPosts.add(post);
        }
        if (mAdapter == null) {
            mAdapter = PostListAdapter.embedded(getContext(), mPosts, mCards);
            mCards.setAdapter(mAdapter);
        } else {
            mAdapter.notifyDataSetChanged();
        }
        setVisibility(mPosts.isEmpty() && title.isEmpty() ? GONE : VISIBLE);
    }

    /**
     * The cards rise in together, staggered {@code staggerMs}, {@code durationMs} ease-out over
     * {@code travelDp}, after {@code delayMs}; matched words then sweep their marker in. With
     * reduced motion they crossfade.
     */
    public void arrive(long delayMs, long staggerMs, long durationMs, float travelDp) {
        mCards.post(() -> {
            boolean motion = SearchStyle.motion();
            float travel = SearchStyle.dpf(getContext(), travelDp);
            for (int i = 0; i < mCards.getChildCount(); i++) {
                View card = mCards.getChildAt(i);
                card.animate().cancel();
                card.setAlpha(0f);
                card.setTranslationY(motion ? travel : 0f);
                long at = delayMs + (motion ? i * staggerMs : 0);
                card.animate().alpha(1f).translationY(0f).setStartDelay(at)
                        .setDuration(motion ? durationMs : SearchStyle.REDUCED_MS)
                        .setInterpolator(SearchStyle.EASE_OUT)
                        .start();
                TextView caption = card.findViewById(R.id.post_caption);
                if (caption != null) {
                    SearchStyle.sweepMarkers(caption, at + durationMs / 2, 420);
                }
            }
        });
    }

    public RecyclerView cards() {
        return mCards;
    }
}
