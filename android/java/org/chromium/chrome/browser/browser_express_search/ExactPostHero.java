/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.Animator;
import android.animation.AnimatorListenerAdapter;
import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Outline;
import android.graphics.Rect;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewOutlineProvider;
import android.view.animation.DecelerateInterpolator;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.constraintlayout.widget.ConstraintLayout;
import androidx.recyclerview.widget.LinearLayoutManager;
import androidx.recyclerview.widget.RecyclerView;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.ntp.Post;
import org.chromium.chrome.browser.ntp.PostListAdapter;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * Case 2, the exact post (spec/04), as its post page: on ink the "UGC RESULTS" eyebrow with the
 * Play all / Resume / Watch pill, the post exactly as its Home card, and three static take tiles.
 * Arriving plays {@link ExactIntro} and then the post's stream; Back from the stream lands here,
 * Back from here goes to the website. A tile expands from its own rectangle into the stream,
 * which opens at that take and then plays #1, #2… without it.
 */
final class ExactPostHero implements SearchResultsPage.Case {
    private static final long EXPAND_MS = 440;
    /** How long a cover stays over the page while the stream's sheet slides up over it. */
    private static final long COVER_HOLD_MS = 600;

    private final SearchResultsPage mPage;
    private final SearchUgc mResult;
    private final Context mContext;
    private final @Nullable Post mPost;

    private final LinearLayout mRoot;
    private final View mHeader;
    private final TextView mPill;
    private @Nullable View mCard;
    private final List<TakeTile> mTiles = new ArrayList<>();
    /** Furthest take read, 1-based; 0 before any. */
    private int mSeen;
    private boolean mStreamOpen;
    private boolean mExpanding;
    private boolean mReleased;
    private @Nullable ExactIntro mIntro;

    public static SearchResultsPage.Case create(SearchResultsPage page, SearchUgc result) {
        return new ExactPostHero(page, result);
    }

    private ExactPostHero(SearchResultsPage page, SearchUgc result) {
        mPage = page;
        mResult = result;
        mContext = page.getContext();
        mPost = result.exactPost;
        mSeen = result.lastSeenIndex;
        Context context = mContext;
        if (mPost != null) mPost.setMatchedWords(result.matchedWords);

        // Ink hero: padding 14 12 40, gap 14.
        mRoot = new LinearLayout(context);
        mRoot.setOrientation(LinearLayout.VERTICAL);
        mRoot.setBackgroundColor(SearchStyle.INK);
        mRoot.setPadding(dp(12), dp(14), dp(12), dp(40));
        mRoot.setClipChildren(false);

        // Eyebrow left (padding 0 8, glyph 12, gap 6), wasabi pill right (padding-right 2).
        LinearLayout header = new LinearLayout(context);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(0, 0, dp(2), 0);
        LinearLayout eyebrowRow = new LinearLayout(context);
        eyebrowRow.setOrientation(LinearLayout.HORIZONTAL);
        eyebrowRow.setGravity(Gravity.CENTER_VERTICAL);
        eyebrowRow.setPadding(dp(8), 0, dp(8), 0);
        ImageView glyph = new ImageView(context);
        glyph.setImageDrawable(new SearchGlyph(dp(12), SearchStyle.WASABI, 3f));
        glyph.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        eyebrowRow.addView(glyph, new LinearLayout.LayoutParams(dp(12), dp(12)));
        TextView eyebrow = new TextView(context);
        SearchStyle.eyebrow(eyebrow, SearchStyle.WASABI);
        eyebrow.setText(R.string.browser_express_search_ugc_results);
        eyebrow.setAccessibilityHeading(true);
        LinearLayout.LayoutParams eyebrowParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        eyebrowParams.setMarginStart(dp(6));
        eyebrowRow.addView(eyebrow, eyebrowParams);
        header.addView(eyebrowRow, new LinearLayout.LayoutParams(0,
                ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        mPill = new TextView(context);
        SearchStyle.pill(mPill, true);
        mPill.setOnClickListener(v -> resume());
        LinearLayout.LayoutParams pillParams =
                new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36));
        pillParams.setMarginStart(dp(12));
        header.addView(mPill, pillParams);
        mRoot.addView(header, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        mHeader = header;
        updatePill();

        if (mPost != null) {
            mCard = buildCard(context);
            LinearLayout.LayoutParams cardParams = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            cardParams.topMargin = dp(14);
            mRoot.addView(mCard, cardParams);
        }
        buildTiles(context);

        // The intro's first frame goes up now, so the page's circle opens onto it.
        if (mPost != null) {
            mIntro = ExactIntro.prepare(page, result, new ExactIntro.Listener() {
                @Override
                public boolean onStream() {
                    return openStream(null, 0);
                }

                @Override
                public void onPostPage() {
                    pageArrive();
                }
            });
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Build
    // ---------------------------------------------------------------------------------------------

    /** The post as its Home card; a tap anywhere on it resumes the stream. */
    private View buildCard(Context context) {
        FrameLayout frame = new FrameLayout(context);
        RecyclerView cards = homeCard(context, mPost, mResult);
        // The tap layer speaks for the card.
        cards.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
        frame.addView(cards, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        View tap = new View(context);
        tap.setClickable(true);
        tap.setFocusable(true);
        tap.setContentDescription(mPost.getSubPost() != null && mPost.getSubPost().getContent() != null
                        ? mPost.getSubPost().getContent()
                        : mPost.getTitle());
        tap.setOnClickListener(v -> resume());
        frame.addView(tap, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        return frame;
    }

    /** Three static take tiles in a 3-column grid: gap 6, 200 tall, radius 12, no "+N". */
    private void buildTiles(Context context) {
        List<Comment> takes = mResult.exactTakes;
        if (takes.isEmpty()) return;
        // The first take plays behind the intro and leads the stream; the tiles are the next three.
        int from = takes.size() >= 4 ? 1 : 0;
        LinearLayout grid = new LinearLayout(context);
        grid.setOrientation(LinearLayout.HORIZONTAL);
        for (int column = 0; column < 3; column++) {
            int index = from + column;
            LinearLayout.LayoutParams params =
                    new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f);
            if (column > 0) params.setMarginStart(dp(6));
            if (index >= takes.size()) {
                grid.addView(new View(context), params);
                continue;
            }
            Comment take = takes.get(index);
            TakeTile tile = new TakeTile(context, take, mResult.matchedWords, TakeTile.STYLE_POST);
            tile.setOnClickListener(v -> expandThenOpen(tile));
            grid.addView(tile, params);
            mTiles.add(tile);
        }
        LinearLayout.LayoutParams gridParams =
                new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(200));
        gridParams.topMargin = dp(14);
        mRoot.addView(grid, gridParams);
    }

    private void updatePill() {
        int total = Math.max(mResult.total, mResult.exactTakes.size());
        if (mResult.newConversation) {
            mPill.setText(R.string.browser_express_search_watch);
            mPill.setContentDescription(null);
        } else if (mSeen > 0) {
            String label = mContext.getString(R.string.browser_express_search_resume,
                    SearchStyle.count(Math.min(mSeen, Math.max(total, mSeen))),
                    SearchStyle.count(Math.max(total, mSeen)));
            mPill.setText(label);
            mPill.setContentDescription(null);
        } else {
            mPill.setText(mContext.getString(
                    R.string.browser_express_search_play_all, SearchStyle.count(total)));
            mPill.setContentDescription(mContext.getString(
                    R.string.browser_express_search_play_all_description,
                    SearchStyle.count(total)));
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Case
    // ---------------------------------------------------------------------------------------------

    @Override
    public View view() {
        return mRoot;
    }

    @Override
    public void arrive() {
        if (mReleased) return;
        // The intro plays every time the page opens, then the post's stream from #1.
        if (mIntro == null) {
            pageArrive();
            return;
        }
        mIntro.start();
    }

    @Override
    public void release() {
        mReleased = true;
        if (mIntro != null) mIntro.cancel();
        mIntro = null;
    }

    /**
     * The post page coming into view (after the stream, or when the intro lands here): header
     * fades, the card settles .96 → 1, the tiles rise 24 staggered 90, the sheet's cards follow.
     */
    private void pageArrive() {
        if (mReleased) return;
        boolean motion = SearchStyle.motion();
        DecelerateInterpolator easeOut = new DecelerateInterpolator(1.5f);
        mHeader.animate().cancel();
        mHeader.setAlpha(0f);
        mHeader.animate().alpha(1f).setDuration(motion ? 300 : SearchStyle.REDUCED_MS).start();
        if (mCard != null) {
            mCard.animate().cancel();
            mCard.setAlpha(0f);
            mCard.setPivotX(mCard.getWidth() / 2f);
            mCard.setPivotY(mCard.getHeight() / 2f);
            float from = motion ? 0.96f : 1f;
            mCard.setScaleX(from);
            mCard.setScaleY(from);
            mCard.animate().alpha(1f).setDuration(motion ? 200 : SearchStyle.REDUCED_MS).start();
            if (motion) {
                ValueAnimator settle = ValueAnimator.ofFloat(0f, 1f);
                settle.setDuration(450);
                settle.setInterpolator(easeOut);
                View card = mCard;
                settle.addUpdateListener(a -> {
                    float s = 0.96f + 0.04f * (float) a.getAnimatedValue();
                    card.setScaleX(s);
                    card.setScaleY(s);
                });
                settle.start();
            }
        }
        for (int q = 0; q < mTiles.size(); q++) {
            TakeTile tile = mTiles.get(q);
            tile.animate().cancel();
            tile.setAlpha(0f);
            tile.setTranslationY(motion ? SearchStyle.dpf(mContext, 24) : 0f);
            tile.animate().alpha(1f).translationY(0f)
                    .setStartDelay(motion ? 250 + q * 90L : 0)
                    .setDuration(motion ? 450 : SearchStyle.REDUCED_MS)
                    .setInterpolator(easeOut)
                    .start();
        }
        mPage.sheetArrive(motion ? 150 : 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Stream
    // ---------------------------------------------------------------------------------------------

    /** The pill and the card: on from where the reader got to, else from #1. */
    private void resume() {
        openStream(null, mResult.newConversation ? 0 : mSeen);
    }

    private boolean openStream(@Nullable String leadTakeId, int resumeAt) {
        if (mPost == null || mStreamOpen || mPage.isClosing() || mReleased) return false;
        String title = mResult.newConversation ? SearchStyle.quoted(mPage.query()) : null;
        boolean opened = SearchStreams.openPost(mPage.activity(), mPost, leadTakeId, resumeAt,
                title, mResult.startedBy, this::onStreamClosed);
        mStreamOpen = opened;
        return opened;
    }

    private void onStreamClosed(int seen, int total) {
        mStreamOpen = false;
        if (mReleased) return;
        if (seen > 0) {
            if (seen > mSeen) mSeen = seen;
            int reportTotal = Math.max(mResult.total, total);
            if (mPost != null) {
                SearchUgcClient.get().reportSeen(mPage.query(), reportTotal, mPost.getId(), mSeen);
            }
            updatePill();
        }
        pageArrive();
    }

    /**
     * The tile grows from its exact rectangle to the whole page (≈440ms ease-in-out, corners 12 →
     * 42), then the stream opens at its take.
     */
    private void expandThenOpen(TakeTile tile) {
        if (mExpanding || mStreamOpen || mPage.isClosing()) return;
        String takeId = tile.take().getId();
        if (!SearchStyle.motion()) {
            openStream(takeId, 0);
            return;
        }
        View overlayRef = mPage;
        int[] pageAt = new int[2];
        int[] tileAt = new int[2];
        overlayRef.getLocationInWindow(pageAt);
        tile.getLocationInWindow(tileAt);
        Rect from = new Rect(tileAt[0] - pageAt[0], tileAt[1] - pageAt[1],
                tileAt[0] - pageAt[0] + tile.getWidth(), tileAt[1] - pageAt[1] + tile.getHeight());

        FrameLayout zoom = new FrameLayout(mContext);
        boolean text = tile.isTextTile();
        zoom.setBackgroundColor(text ? SearchStyle.INK : 0xFF000000);
        if (!text) {
            ImageView still = new ImageView(mContext);
            still.setScaleType(ImageView.ScaleType.CENTER_CROP);
            TakeTile.loadStill(still, tile.take(), null);
            zoom.addView(still, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }
        Rect clip = new Rect(from);
        float[] radius = {SearchStyle.dpf(mContext, 12)};
        zoom.setOutlineProvider(new ViewOutlineProvider() {
            @Override
            public void getOutline(View view, Outline outline) {
                outline.setRoundRect(clip, radius[0]);
            }
        });
        zoom.setClipToOutline(true);
        mPage.addOverlay(zoom);
        mExpanding = true;

        ValueAnimator expand = ValueAnimator.ofFloat(0f, 1f);
        expand.setDuration(EXPAND_MS);
        expand.setInterpolator(SearchStyle.EASE_IN_OUT);
        expand.addUpdateListener(a -> {
            float p = (float) a.getAnimatedValue();
            int w = mPage.getWidth();
            int h = mPage.getHeight();
            clip.set(Math.round(from.left * (1 - p)), Math.round(from.top * (1 - p)),
                    Math.round(from.right + (w - from.right) * p),
                    Math.round(from.bottom + (h - from.bottom) * p));
            radius[0] = SearchStyle.dpf(mContext, 12 + 30 * p);
            zoom.invalidateOutline();
        });
        expand.addListener(new AnimatorListenerAdapter() {
            @Override
            public void onAnimationEnd(Animator animation) {
                mExpanding = false;
                boolean opened = openStream(takeId, 0);
                // The take stays up while the stream's sheet comes over it, then goes.
                zoom.postDelayed(() -> zoom.animate().alpha(0f)
                        .setDuration(SearchStyle.REDUCED_MS)
                        .withEndAction(() -> mPage.removeOverlay(zoom))
                        .start(), opened ? COVER_HOLD_MS : 0);
            }
        });
        expand.start();
    }

    // ---------------------------------------------------------------------------------------------
    // The Home card, shared with the intro
    // ---------------------------------------------------------------------------------------------

    /**
     * {@code post} exactly as its Home card (PostListAdapter's embedded mode), laid straight on
     * the ink; a new conversation's media slot shows its first take as a warm-white quote with
     * "1 take".
     */
    static RecyclerView homeCard(Context context, Post post, SearchUgc result) {
        RecyclerView cards = new RecyclerView(context);
        cards.setLayoutManager(new LinearLayoutManager(context));
        cards.setNestedScrollingEnabled(false);
        cards.setItemAnimator(null);
        cards.setOverScrollMode(View.OVER_SCROLL_NEVER);
        List<Post> one = new ArrayList<>(Collections.singletonList(post));
        cards.setAdapter(PostListAdapter.embedded(context, one, cards));
        Comment first = result.newConversation && !result.exactTakes.isEmpty()
                ? result.exactTakes.get(0)
                : null;
        cards.addOnChildAttachStateChangeListener(
                new RecyclerView.OnChildAttachStateChangeListener() {
                    @Override
                    public void onChildViewAttachedToWindow(@NonNull View view) {
                        // The card's own frame would draw the feed background around it on ink.
                        view.setBackground(null);
                        view.setPadding(0, 0, 0, 0);
                        if (first != null) showQuoteInMedia(view, first, result.matchedWords);
                    }

                    @Override
                    public void onChildViewDetachedFromWindow(@NonNull View view) {}
                });
        return cards;
    }

    private static final String QUOTE_TAG = "be_search_quote";

    private static void showQuoteInMedia(View card, Comment take, List<String> words) {
        ViewGroup media = card.findViewById(R.id.post_media);
        if (!(media instanceof ConstraintLayout)) return;
        if (media.findViewWithTag(QUOTE_TAG) != null) return;
        Context context = card.getContext();
        media.setVisibility(View.VISIBLE);
        for (int i = 0; i < media.getChildCount(); i++) {
            View child = media.getChildAt(i);
            if (child.getId() != R.id.post_media_ratio) child.setVisibility(View.GONE);
        }
        FrameLayout quote = new FrameLayout(context);
        quote.setTag(QUOTE_TAG);
        TakeTile tile = new TakeTile(context, take, words, TakeTile.STYLE_POST);
        tile.setTextClamp(5);
        quote.addView(tile, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        TextView count = new TextView(context);
        SearchStyle.type(count, 600, 11.5f, 14f, 0f);
        count.setTextColor(0xFF5A5F5C);
        count.setText(R.string.browser_express_search_one_take);
        FrameLayout.LayoutParams countParams = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP | Gravity.END);
        countParams.topMargin = SearchStyle.dp(context, 12);
        countParams.setMarginEnd(SearchStyle.dp(context, 12));
        quote.addView(count, countParams);
        ConstraintLayout.LayoutParams params = new ConstraintLayout.LayoutParams(0, 0);
        params.topToTop = R.id.post_media_ratio;
        params.bottomToBottom = R.id.post_media_ratio;
        params.startToStart = R.id.post_media_ratio;
        params.endToEnd = R.id.post_media_ratio;
        media.addView(quote, params);
    }

    private int dp(float value) {
        return SearchStyle.dp(mContext, value);
    }
}
