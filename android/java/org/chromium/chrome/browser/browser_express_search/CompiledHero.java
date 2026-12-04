/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.TimeAnimator;
import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.Matrix;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.RenderEffect;
import android.graphics.Shader;
import android.graphics.SurfaceTexture;
import android.graphics.drawable.BitmapDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.media.MediaPlayer;
import android.os.Build;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.Surface;
import android.view.TextureView;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.bumptech.glide.Glide;
import com.bumptech.glide.request.target.CustomTarget;
import com.bumptech.glide.request.transition.Transition;

import org.chromium.base.Log;
import org.chromium.chrome.R;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.browser_express_comments.CommentVideoFrames;

import java.util.ArrayList;
import java.util.List;

/**
 * Case 1, compiled takes (spec/03): on ink, the "UGC RESULTS" eyebrow, the quoted search with the
 * "Play all N" pill, then the media row: a playing 9:16 lead take and up to two tiles (TakeTile),
 * "+N" on the last when there are more. On arrival the lead flicks through the takes and settles
 * with a wasabi ring while the tiles drop in and the count rolls up; the sheet's cards follow.
 * Every take opens the compiled stream at itself (SearchStreams#openTakes).
 */
final class CompiledHero implements SearchResultsPage.Case {
    private static final String TAG = "CompiledHero";

    // Timeline (Search Answer Phone v2): the flick runs R0–R1 every STEP; 1–2 takes settle at 800.
    private static final long R0 = 250;
    private static final long R1_MANY = 1350;
    private static final long R1_FEW = 800;
    private static final long STEP = 150;
    private static final long SHEET_AT = 1800;

    private static final int LEAD_BG = 0xFF232927;
    private static final int SOLO_DIM = 0x660C0E0D; // rgba(12,14,13,.4)
    private static final int MUTE_SCRIM = 0x73000000; // rgba(0,0,0,.45)
    private static final int PROGRESS_TRACK = 0x40FFFFFF; // rgba(255,255,255,.25)

    private final SearchResultsPage mPage;
    private final SearchUgc mResult;
    private final Context mContext;
    private final List<Comment> mTakes;
    private final int mTotal;
    private final boolean mSingle;
    private final int mPreviews;
    private final long mR1;

    private final LinearLayout mRoot;
    private final TextView mTitle;
    private final TextView mPill;
    private @Nullable ViewGroup mRow;
    private @Nullable FrameLayout mLead;
    private @Nullable ImageView mFlickLayer;
    private @Nullable View mLeadChrome;
    private @Nullable View mProgressFill;
    private @Nullable LeadPlayer mPlayer;
    private final List<TakeTile> mTiles = new ArrayList<>();
    private int mLeadIndex;
    private int mRowHeight;

    private final List<Comment> mFlickTakes = new ArrayList<>();
    private Drawable[] mFlickStills = new Drawable[0];
    private @Nullable TimeAnimator mClock;
    private @Nullable Ring mRing;
    private int mShownCount = -1;
    private boolean mStreamOpen;
    private boolean mReleased;

    public static SearchResultsPage.Case create(SearchResultsPage page, SearchUgc result) {
        return new CompiledHero(page, result);
    }

    private CompiledHero(SearchResultsPage page, SearchUgc result) {
        mPage = page;
        mResult = result;
        mContext = page.getContext();
        mTakes = result.compiledTakes;
        mTotal = Math.max(result.total, mTakes.size());
        mPreviews = Math.min(3, mTakes.size());
        mSingle = mTotal <= 1;
        mR1 = mPreviews >= 3 ? R1_MANY : R1_FEW;
        Context context = mContext;

        // Ink container: padding 18 12 40, column, gap 16.
        mRoot = new LinearLayout(context);
        mRoot.setOrientation(LinearLayout.VERTICAL);
        mRoot.setBackgroundColor(SearchStyle.INK);
        mRoot.setPadding(dp(12), dp(18), dp(12), dp(40));
        mRoot.setClipChildren(false);
        mRoot.setClipToPadding(false);

        // Header: padding 0 6, gap 9.
        LinearLayout header = new LinearLayout(context);
        header.setOrientation(LinearLayout.VERTICAL);
        header.setPadding(dp(6), 0, dp(6), 0);
        LinearLayout eyebrowRow = new LinearLayout(context);
        eyebrowRow.setOrientation(LinearLayout.HORIZONTAL);
        eyebrowRow.setGravity(Gravity.CENTER_VERTICAL);
        ImageView glyph = new ImageView(context);
        glyph.setImageDrawable(new SearchGlyph(dp(12), SearchStyle.WASABI, 3f));
        glyph.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        eyebrowRow.addView(glyph, new LinearLayout.LayoutParams(dp(12), dp(12)));
        TextView eyebrow = new TextView(context);
        SearchStyle.eyebrow(eyebrow, SearchStyle.WASABI);
        eyebrow.setText(mSingle ? R.string.browser_express_search_ugc_result
                                : R.string.browser_express_search_ugc_results);
        LinearLayout.LayoutParams eyebrowParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        eyebrowParams.setMarginStart(dp(6));
        eyebrowRow.addView(eyebrow, eyebrowParams);
        header.addView(eyebrowRow);

        LinearLayout titleRow = new LinearLayout(context);
        titleRow.setOrientation(LinearLayout.HORIZONTAL);
        titleRow.setGravity(Gravity.CENTER_VERTICAL);
        mTitle = new TextView(context);
        SearchStyle.heroTitle(mTitle, false);
        mTitle.setText(SearchStyle.quoted(page.query()));
        mTitle.setAccessibilityHeading(true);
        titleRow.addView(mTitle, new LinearLayout.LayoutParams(0,
                ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        mPill = new TextView(context);
        SearchStyle.pill(mPill, true);
        LinearLayout.LayoutParams pillParams =
                new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(36));
        pillParams.setMarginStart(dp(12));
        titleRow.addView(mPill, pillParams);
        mPill.setOnClickListener(v -> openStream(0));
        LinearLayout.LayoutParams titleRowParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        titleRowParams.topMargin = dp(9);
        header.addView(titleRow, titleRowParams);
        mRoot.addView(header, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        showCount(mSingle ? 0 : mTotal);

        if (mPreviews > 0) buildRow(context);

        // The media row is 320 tall, 288 when the title takes two lines.
        mRowHeight = dp(SearchStyle.titleWraps(page.query()) ? 288 : 320);
        applyRowHeight();
        mTitle.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            int height = dp(mTitle.getLineCount() > 1 ? 288 : 320);
            if (height == mRowHeight) return;
            mRowHeight = height;
            mTitle.post(this::applyRowHeight);
        });

        if (SearchStyle.motion()) {
            if (mLead != null) {
                mLead.setAlpha(0f);
                mLead.setScaleX(0.97f);
                mLead.setScaleY(0.97f);
            }
            if (mLeadChrome != null) mLeadChrome.setAlpha(0f);
            for (TakeTile tile : mTiles) tile.setAlpha(0f);
            if (!mSingle) showCount(0);
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Build
    // ---------------------------------------------------------------------------------------------

    private void buildRow(Context context) {
        mLeadIndex = 0;
        for (int i = 0; i < mTakes.size(); i++) {
            if (!SearchUgc.isText(mTakes.get(i))) {
                mLeadIndex = i;
                break;
            }
        }
        Comment lead = mTakes.get(mLeadIndex);
        for (Comment take : mTakes) {
            if (!SearchUgc.isText(take) && mFlickTakes.size() < 8) mFlickTakes.add(take);
        }

        mLead = buildLead(context, lead);
        mLead.setOnClickListener(v -> openStream(mLeadIndex));
        mLead.setContentDescription(TakeTile.describe(context, lead));
        TakeTile.hideChildrenFromAccessibility(mLead);

        if (mPreviews == 1) {
            // One take: the sharp 9:16 centred over a blurred, dimmed copy of itself.
            FrameLayout solo = new FrameLayout(context);
            TakeTile.clipRounded(solo, SearchStyle.dpf(context, 12));
            solo.setBackgroundColor(LEAD_BG);
            if (!SearchUgc.isText(lead)) {
                ImageView blurred = new ImageView(context);
                blurred.setScaleType(ImageView.ScaleType.CENTER_CROP);
                blurred.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    float radius = SearchStyle.dpf(context, 18);
                    blurred.setRenderEffect(
                            RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP));
                }
                TakeTile.loadStill(blurred, lead, null);
                solo.addView(blurred, new FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
                View dim = new View(context);
                dim.setBackgroundColor(SOLO_DIM);
                solo.addView(dim, new FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
            }
            // box-shadow 0 0 40 rgba(0,0,0,.45)
            mLead.setElevation(SearchStyle.dpf(context, 20));
            solo.addView(mLead, new FrameLayout.LayoutParams(0, 0, Gravity.CENTER));
            mRow = solo;
            mRoot.addView(solo, rowParams());
            return;
        }

        LinearLayout row = new LinearLayout(context);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setClipChildren(false);
        row.addView(mLead, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT));

        LinearLayout column = new LinearLayout(context);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setClipChildren(false);
        LinearLayout.LayoutParams columnParams =
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f);
        columnParams.setMarginStart(dp(6));
        row.addView(column, columnParams);

        for (int index : tileIndices()) {
            Comment take = mTakes.get(index);
            TakeTile tile = new TakeTile(context, take, mResult.matchedWords,
                    TakeTile.STYLE_COMPILED);
            tile.setTextClamp(mPreviews == 2 ? 12 : 4);
            tile.setOnClickListener(v -> openStream(index));
            LinearLayout.LayoutParams tileParams =
                    new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f);
            if (!mTiles.isEmpty()) tileParams.topMargin = dp(6);
            column.addView(tile, tileParams);
            mTiles.add(tile);
        }
        if (mPreviews >= 3 && mTotal > 3 && !mTiles.isEmpty()) {
            mTiles.get(mTiles.size() - 1).setPlusCount(mTotal - 3);
        }
        mRow = row;
        mRoot.addView(row, rowParams());
    }

    private LinearLayout.LayoutParams rowParams() {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(320));
        params.topMargin = dp(16);
        return params;
    }

    /**
     * The tiles beside the lead: with 3+ takes a text take over a picture or video when the takes
     * have both (the text tile is the only easily read text in the hero), else the next two in
     * order; with 2 takes the other one, filling the column.
     */
    private List<Integer> tileIndices() {
        List<Integer> rest = new ArrayList<>();
        for (int i = 0; i < mTakes.size(); i++) {
            if (i != mLeadIndex) rest.add(i);
        }
        List<Integer> out = new ArrayList<>();
        if (rest.isEmpty()) return out;
        if (mPreviews == 2) {
            out.add(rest.get(0));
            return out;
        }
        Integer text = null;
        Integer visual = null;
        for (int index : rest) {
            boolean isText = SearchUgc.isText(mTakes.get(index));
            if (isText && text == null) text = index;
            if (!isText && visual == null) visual = index;
        }
        if (text != null && visual != null) {
            out.add(text);
            out.add(visual);
        } else {
            out.add(rest.get(0));
            if (rest.size() > 1) out.add(rest.get(1));
        }
        return out;
    }

    /** The lead: a 9:16 take with its face and handle, mute mark, caption and progress. */
    private FrameLayout buildLead(Context context, Comment take) {
        FrameLayout lead = new FrameLayout(context);
        TakeTile.clipRounded(lead, SearchStyle.dpf(context, 12));
        lead.setBackgroundColor(LEAD_BG);
        if (SearchUgc.isText(take)) {
            // No picture or video among the takes: the lead is a quote tile.
            TakeTile tile = new TakeTile(context, take, mResult.matchedWords,
                    TakeTile.STYLE_COMPILED);
            tile.setTextClamp(12);
            tile.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            lead.addView(tile, matchParent());
            return lead;
        }
        boolean video = SearchUgc.isVideo(take);
        ImageView still = new ImageView(context);
        still.setScaleType(ImageView.ScaleType.CENTER_CROP);
        still.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        if (video && take.getMediaVideoUrl() != null && !take.getMediaVideoUrl().isEmpty()) {
            mPlayer = new LeadPlayer(context, take.getMediaVideoUrl(), () -> {
                // The first frame is up: the still gives way to the playing video.
                still.animate().alpha(0f).setDuration(SearchStyle.REDUCED_MS);
            });
            lead.addView(mPlayer.view, matchParent());
        }
        lead.addView(still, matchParent());
        TakeTile.loadStill(still, take, null);

        // The flick-through draws other takes' stills over the lead's own.
        mFlickLayer = new ImageView(context);
        mFlickLayer.setScaleType(ImageView.ScaleType.CENTER_CROP);
        mFlickLayer.setVisibility(View.GONE);
        lead.addView(mFlickLayer, matchParent());

        // linear-gradient(180deg, rgba(0,0,0,.35) 0%, 0 18%, 0 40%, .88 100%)
        View scrim = new View(context);
        scrim.setBackground(new TakeTile.Scrim(
                new int[] {0x59000000, 0x00000000, 0x00000000, 0xE0000000},
                new float[] {0f, 0.18f, 0.40f, 1f}));
        lead.addView(scrim, matchParent());

        FrameLayout chrome = new FrameLayout(context);
        lead.addView(chrome, matchParent());
        mLeadChrome = chrome;

        // Top row at 10,10,10, gap 6: face 22, handle 500 12/15 white, mute circle 26.
        LinearLayout top = new LinearLayout(context);
        top.setOrientation(LinearLayout.HORIZONTAL);
        top.setGravity(Gravity.CENTER_VERTICAL);
        FrameLayout.LayoutParams topParams = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP);
        topParams.setMargins(dp(10), dp(10), dp(10), 0);
        chrome.addView(top, topParams);
        top.addView(TakeTile.face(context, take, 22, true), TakeTile.faceParams(context, 22, true));
        TextView handle = new TextView(context);
        SearchStyle.type(handle, 500, 12f, 15f, 0f);
        handle.setTextColor(SearchStyle.WHITE);
        handle.setSingleLine(true);
        handle.setEllipsize(TextUtils.TruncateAt.END);
        handle.setText(SearchUgc.handleOf(take));
        LinearLayout.LayoutParams handleParams =
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        handleParams.setMarginStart(dp(6));
        handleParams.setMarginEnd(dp(6));
        top.addView(handle, handleParams);
        if (video) {
            ImageView mute = new ImageView(context);
            GradientDrawable circle = new GradientDrawable();
            circle.setShape(GradientDrawable.OVAL);
            circle.setColor(MUTE_SCRIM);
            mute.setBackground(circle);
            mute.setImageDrawable(new MutedIcon(dp(13)));
            mute.setScaleType(ImageView.ScaleType.CENTER);
            mute.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            top.addView(mute, new LinearLayout.LayoutParams(dp(26), dp(26)));
        }

        // Caption: Inter 500 12.5/17 at .72 white, two lines, cut at a word, matches soft wasabi.
        TextView caption = new TextView(context);
        SearchStyle.type(caption, 500, 12.5f, 17f, 0f);
        caption.setTextColor(SearchStyle.CAPTION_ON_VIDEO);
        caption.setMaxLines(2);
        caption.setEllipsize(TextUtils.TruncateAt.END);
        String text = clip(take.getContent(), mPreviews == 1 ? 92 : 42);
        caption.setText(SearchStyle.softWasabi(text, mResult.matchedWords));
        caption.setVisibility(text.isEmpty() ? View.GONE : View.VISIBLE);
        FrameLayout.LayoutParams captionParams = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM);
        captionParams.setMargins(dp(11), 0, dp(11), dp(14));
        chrome.addView(caption, captionParams);

        if (video) {
            // 3dp wasabi progress on a .25 white track along the bottom edge.
            FrameLayout track = new FrameLayout(context);
            track.setBackgroundColor(PROGRESS_TRACK);
            mProgressFill = new View(context);
            mProgressFill.setBackgroundColor(SearchStyle.WASABI);
            mProgressFill.setPivotX(0f);
            mProgressFill.setScaleX(0f);
            track.addView(mProgressFill, matchParent());
            chrome.addView(track, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, dp(3), Gravity.BOTTOM));
        }
        return lead;
    }

    private void applyRowHeight() {
        if (mRow == null || mLead == null) return;
        ViewGroup.LayoutParams rowParams = mRow.getLayoutParams();
        int leadWidth = Math.round(mRowHeight * 9f / 16f);
        ViewGroup.LayoutParams leadParams = mLead.getLayoutParams();
        boolean changed = rowParams.height != mRowHeight || leadParams.width != leadWidth;
        rowParams.height = mRowHeight;
        leadParams.width = leadWidth;
        if (mPreviews == 1) leadParams.height = mRowHeight;
        if (changed) {
            mRow.setLayoutParams(rowParams);
            mLead.setLayoutParams(leadParams);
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
        if (!SearchStyle.motion()) {
            settle();
            mPage.sheetArrive(SearchStyle.REDUCED_MS);
            return;
        }
        loadFlickStills();
        mPage.sheetArrive(SHEET_AT);
        if (mPlayer != null) mPlayer.prepare();
        mClock = new TimeAnimator();
        mClock.setTimeListener((animation, total, delta) -> frame(total));
        mClock.start();
    }

    @Override
    public void release() {
        mReleased = true;
        if (mClock != null) mClock.cancel();
        mClock = null;
        if (mPlayer != null) mPlayer.release();
        mPlayer = null;
        if (mRing != null) mRoot.getOverlay().remove(mRing);
        mRing = null;
    }

    /** The final state at once (reduced motion). */
    private void settle() {
        if (mLead != null) {
            mLead.setAlpha(1f);
            mLead.setScaleX(1f);
            mLead.setScaleY(1f);
        }
        if (mLeadChrome != null) mLeadChrome.setAlpha(1f);
        for (TakeTile tile : mTiles) {
            tile.setAlpha(1f);
            tile.setScaleX(1f);
            tile.setScaleY(1f);
        }
        showCount(mSingle ? 0 : mTotal);
        if (mPlayer != null) mPlayer.prepare();
        playLead();
    }

    /** Starts the lead's video (once) and the progress line that follows it. */
    private void playLead() {
        if (mPlayer == null || mPlayer.isPlayRequested() || mReleased) return;
        mPlayer.play();
        startProgress();
    }

    /** One frame of the arrival, {@code el} ms in (the reference's formulas). */
    private void frame(long el) {
        if (mReleased) return;
        long end = mR1 + 900;
        if (el >= end) {
            if (mClock != null) mClock.end();
            mClock = null;
            el = end;
        }
        float r1 = mR1;
        if (mLead != null) {
            mLead.setAlpha(cl((el - R0) / 160f));
            float scale = el < mR1 ? 0.97f : 0.97f + 0.03f * ob((el - r1) / 420f);
            mLead.setScaleX(scale);
            mLead.setScaleY(scale);
        }
        // Flick through the takes' stills, every STEP, until the lead settles on its own.
        if (mFlickLayer != null) {
            boolean flicking = mPreviews >= 3 && el >= R0 && el < mR1 && mFlickTakes.size() > 1;
            if (flicking) {
                int k = (int) ((el - R0) / STEP) % mFlickTakes.size();
                Drawable still = mFlickStills.length > k ? mFlickStills[k] : null;
                if (still != null) {
                    if (mFlickLayer.getDrawable() != still) mFlickLayer.setImageDrawable(still);
                    mFlickLayer.setVisibility(View.VISIBLE);
                }
            } else if (mFlickLayer.getVisibility() == View.VISIBLE) {
                mFlickLayer.setVisibility(View.GONE);
                mFlickLayer.setImageDrawable(null);
            }
        }
        if (mLeadChrome != null) mLeadChrome.setAlpha(cl((el - r1 - 150) / 350f));
        for (int j = 0; j < mTiles.size(); j++) {
            float l = R0 + 250 + j * 300;
            TakeTile tile = mTiles.get(j);
            float scale = 0.6f + 0.4f * ob((el - l) / 420f);
            tile.setScaleX(scale);
            tile.setScaleY(scale);
            tile.setAlpha(cl((el - l) / 150f));
        }
        if (!mSingle) {
            showCount(Math.round(mTotal * eo((el - R0) / (r1 - R0))));
            float bump = 1f + 0.08f * (float) Math.sin(Math.PI * cl((el - r1) / 300f));
            mPill.setScaleX(bump);
            mPill.setScaleY(bump);
        }
        // The settle: a wasabi ring spreading 2 → 12 and fading over 700ms.
        if (el >= mR1 && mLead != null) {
            float p = cl((el - r1) / 700f);
            ring(SearchStyle.dpf(mContext, 2 + 10 * eo(p)), 0.7f * (1f - p));
            if (!mStreamOpen) playLead();
        }
    }

    private void ring(float width, float alpha) {
        if (mLead == null) return;
        if (mRing == null) {
            mRing = new Ring(SearchStyle.dpf(mContext, 12));
            mRoot.getOverlay().add(mRing);
        }
        Rect rect = new Rect(0, 0, mLead.getWidth(), mLead.getHeight());
        mRoot.offsetDescendantRectToMyCoords(mLead, rect);
        mRing.set(rect, width, alpha);
        if (alpha <= 0f) {
            mRoot.getOverlay().remove(mRing);
            mRing = null;
        }
    }

    private void showCount(int n) {
        if (n == mShownCount) return;
        mShownCount = n;
        if (mSingle) {
            mPill.setText(R.string.browser_express_search_watch);
            mPill.setContentDescription(null);
            return;
        }
        String count = SearchStyle.count(n);
        mPill.setText(mContext.getString(R.string.browser_express_search_play_all, count));
        mPill.setContentDescription(mContext.getString(
                R.string.browser_express_search_play_all_description, SearchStyle.count(mTotal)));
    }

    private void startProgress() {
        if (mProgressFill == null || mPlayer == null) return;
        View fill = mProgressFill;
        LeadPlayer player = mPlayer;
        fill.postDelayed(new Runnable() {
            @Override
            public void run() {
                if (mReleased || mPlayer != player) return;
                // Nothing plays while the stream covers the page or the page is out of sight.
                boolean visible = fill.getWindowVisibility() == View.VISIBLE && fill.isShown();
                if (!visible || mStreamOpen) {
                    player.pause();
                } else {
                    player.play();
                }
                fill.setScaleX(player.progress());
                fill.postDelayed(this, 50);
            }
        }, 50);
    }

    // ---------------------------------------------------------------------------------------------
    // Stream
    // ---------------------------------------------------------------------------------------------

    private void openStream(int index) {
        if (mPage.isClosing() || mTakes.isEmpty()) return;
        String title = mResult.topicHashtag != null && !mResult.topicHashtag.isEmpty()
                ? "#" + mResult.topicHashtag
                : SearchStyle.quoted(mPage.query());
        boolean opened = SearchStreams.openTakes(mPage.activity(), mResult.compiledTakesJson,
                title, Math.max(0, Math.min(index, mTakes.size() - 1)), (seen, total) -> {
                    mStreamOpen = false;
                    // Opened before the lead settled: its video starts now.
                    if (mClock == null) playLead();
                });
        if (opened) {
            mStreamOpen = true;
            if (mPlayer != null) mPlayer.pause();
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Flick stills
    // ---------------------------------------------------------------------------------------------

    private void loadFlickStills() {
        if (mPreviews < 3 || mFlickTakes.size() < 2 || mLead == null) return;
        mFlickStills = new Drawable[mFlickTakes.size()];
        int width = Math.round(mRowHeight * 9f / 16f);
        for (int i = 0; i < mFlickTakes.size(); i++) {
            final int index = i;
            Comment take = mFlickTakes.get(i);
            String image = take.getDisplayImageUrl();
            if (image != null && !image.isEmpty() && !"null".equals(image)) {
                Glide.with(mLead).load(image).centerCrop().into(
                        new CustomTarget<Drawable>(width, mRowHeight) {
                            @Override
                            public void onResourceReady(@NonNull Drawable resource,
                                    @Nullable Transition<? super Drawable> transition) {
                                if (index < mFlickStills.length) mFlickStills[index] = resource;
                            }

                            @Override
                            public void onLoadCleared(@Nullable Drawable placeholder) {
                                if (index < mFlickStills.length) mFlickStills[index] = null;
                            }
                        });
            } else if (SearchUgc.isVideo(take) && take.getMediaVideoUrl() != null) {
                Bitmap frame = CommentVideoFrames.requestFrame(mContext, take.getMediaVideoUrl(),
                        (url, bitmap) -> {
                            if (bitmap != null && index < mFlickStills.length) {
                                mFlickStills[index] =
                                        new BitmapDrawable(mContext.getResources(), bitmap);
                            }
                        });
                if (frame != null) {
                    mFlickStills[index] = new BitmapDrawable(mContext.getResources(), frame);
                }
            }
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    /**
     * The lead's caption: at most {@code max} characters, cut at a word boundary with trailing
     * punctuation dropped, then "…".
     */
    static String clip(@Nullable String text, int max) {
        if (text == null) return "";
        String clean = text.trim().replaceAll("\\s+", " ");
        if (clean.length() <= max) return clean;
        String cut = clean.substring(0, max);
        int space = cut.lastIndexOf(' ');
        if (space > 0) cut = cut.substring(0, space);
        cut = cut.replaceAll("[\\s.,;:!?\\-–—]+$", "");
        return cut + "…";
    }

    private static FrameLayout.LayoutParams matchParent() {
        return new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
    }

    private int dp(float value) {
        return SearchStyle.dp(mContext, value);
    }

    static float cl(float x) {
        return Math.max(0f, Math.min(1f, x));
    }

    /** Ease-out cubic. */
    static float eo(float x) {
        float c = 1f - cl(x);
        return 1f - c * c * c;
    }

    /** Ease-in-out cubic. */
    static float eio(float x) {
        x = cl(x);
        return x < 0.5f ? 4f * x * x * x : 1f - (float) Math.pow(-2f * x + 2f, 3) / 2f;
    }

    /** Ease-out-back, as the reference's ob(). */
    static float ob(float x) {
        x = cl(x);
        if (x <= 0f) return 0f;
        float m = x - 1f;
        return 1f + 2.5f * m * m * m + 1.5f * m * m;
    }

    /** The settle ring: a wasabi stroke {@code width} wide just outside a rounded rectangle. */
    static final class Ring extends Drawable {
        private final float mRadius;
        private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF mRect = new RectF();
        private float mWidth;

        Ring(float radiusPx) {
            mRadius = radiusPx;
            mPaint.setStyle(Paint.Style.STROKE);
            mPaint.setColor(SearchStyle.WASABI);
        }

        void set(Rect around, float width, float alpha) {
            mWidth = width;
            float half = width / 2f;
            mRect.set(around.left - half, around.top - half, around.right + half,
                    around.bottom + half);
            mPaint.setStrokeWidth(width);
            mPaint.setAlpha(Math.round(255 * cl(alpha)));
            int pad = (int) Math.ceil(width) + 1;
            setBounds(around.left - pad, around.top - pad, around.right + pad, around.bottom + pad);
            invalidateSelf();
        }

        @Override
        public void draw(@NonNull Canvas canvas) {
            if (mWidth <= 0f) return;
            float r = mRadius + mWidth / 2f;
            canvas.drawRoundRect(mRect, r, r, mPaint);
        }

        @Override
        public void setAlpha(int alpha) {}

        @Override
        public void setColorFilter(@Nullable ColorFilter filter) {}

        @Override
        public int getOpacity() {
            return PixelFormat.TRANSLUCENT;
        }
    }

    /** The muted mark: a white speaker with an x, in a 24 grid. */
    static final class MutedIcon extends Drawable {
        private final int mSize;
        private final Paint mFill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mStroke = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path mSpeaker = new Path();

        MutedIcon(int sizePx) {
            mSize = sizePx;
            mFill.setColor(SearchStyle.WHITE);
            mStroke.setColor(SearchStyle.WHITE);
            mStroke.setStyle(Paint.Style.STROKE);
            mStroke.setStrokeCap(Paint.Cap.ROUND);
        }

        @Override
        public void draw(@NonNull Canvas canvas) {
            Rect b = getBounds();
            float s = b.width() / 24f;
            mSpeaker.reset();
            mSpeaker.moveTo(b.left + 11 * s, b.top + 5 * s);
            mSpeaker.lineTo(b.left + 6 * s, b.top + 9 * s);
            mSpeaker.lineTo(b.left + 2 * s, b.top + 9 * s);
            mSpeaker.lineTo(b.left + 2 * s, b.top + 15 * s);
            mSpeaker.lineTo(b.left + 6 * s, b.top + 15 * s);
            mSpeaker.lineTo(b.left + 11 * s, b.top + 19 * s);
            mSpeaker.close();
            canvas.drawPath(mSpeaker, mFill);
            mStroke.setStrokeWidth(2.2f * s);
            canvas.drawLine(b.left + 16 * s, b.top + 9 * s, b.left + 22 * s, b.top + 15 * s,
                    mStroke);
            canvas.drawLine(b.left + 22 * s, b.top + 9 * s, b.left + 16 * s, b.top + 15 * s,
                    mStroke);
        }

        @Override
        public int getIntrinsicWidth() {
            return mSize;
        }

        @Override
        public int getIntrinsicHeight() {
            return mSize;
        }

        @Override
        public void setAlpha(int alpha) {
            mFill.setAlpha(alpha);
            mStroke.setAlpha(alpha);
        }

        @Override
        public void setColorFilter(@Nullable ColorFilter filter) {
            mFill.setColorFilter(filter);
            mStroke.setColorFilter(filter);
        }

        @Override
        public int getOpacity() {
            return PixelFormat.TRANSLUCENT;
        }
    }

    /**
     * The lead's video: muted, looping, cropped to fill like the still, on a TextureView so it
     * clips to the lead's rounded corners. Any failure leaves the still in place.
     */
    static final class LeadPlayer implements TextureView.SurfaceTextureListener {
        final TextureView view;
        private final String mUrl;
        private final Runnable mOnFirstFrame;
        private @Nullable MediaPlayer mPlayer;
        private @Nullable Surface mSurface;
        private boolean mPrepareRequested;
        private boolean mPrepared;
        private boolean mPlayRequested;
        private boolean mReleased;

        LeadPlayer(Context context, String url, Runnable onFirstFrame) {
            mUrl = url;
            mOnFirstFrame = onFirstFrame;
            view = new TextureView(context);
            view.setSurfaceTextureListener(this);
            view.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> applyCrop());
        }

        void prepare() {
            mPrepareRequested = true;
            if (view.isAvailable() && mPlayer == null && view.getSurfaceTexture() != null) {
                start(view.getSurfaceTexture());
            }
        }

        boolean isPlayRequested() {
            return mPlayRequested;
        }

        void play() {
            mPlayRequested = true;
            if (mPlayer != null && mPrepared && !mPlayer.isPlaying()) mPlayer.start();
        }

        void pause() {
            if (mPlayer != null && mPrepared && mPlayer.isPlaying()) mPlayer.pause();
        }

        float progress() {
            if (mPlayer == null || !mPrepared) return 0f;
            try {
                int duration = mPlayer.getDuration();
                return duration > 0 ? cl(mPlayer.getCurrentPosition() / (float) duration) : 0f;
            } catch (IllegalStateException e) {
                return 0f;
            }
        }

        void release() {
            mReleased = true;
            if (mPlayer != null) {
                try {
                    mPlayer.release();
                } catch (RuntimeException e) {
                    // Already gone.
                }
            }
            mPlayer = null;
            if (mSurface != null) mSurface.release();
            mSurface = null;
        }

        private void start(SurfaceTexture texture) {
            if (mReleased || mPlayer != null) return;
            try {
                mSurface = new Surface(texture);
                MediaPlayer player = new MediaPlayer();
                mPlayer = player;
                player.setSurface(mSurface);
                player.setDataSource(mUrl);
                player.setVolume(0f, 0f);
                player.setLooping(true);
                player.setOnPreparedListener(mp -> {
                    if (mReleased) return;
                    mPrepared = true;
                    applyCrop();
                    if (mPlayRequested) mp.start();
                });
                player.setOnVideoSizeChangedListener((mp, w, h) -> applyCrop());
                player.setOnInfoListener((mp, what, extra) -> {
                    if (what == MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START) mOnFirstFrame.run();
                    return false;
                });
                player.setOnErrorListener((mp, what, extra) -> {
                    Log.w(TAG, "Lead video failed: " + what + "/" + extra);
                    release();
                    return true;
                });
                player.prepareAsync();
            } catch (Exception e) {
                Log.w(TAG, "Lead video failed: " + e);
                release();
            }
        }

        /** centerCrop for the video inside the TextureView. */
        private void applyCrop() {
            if (mPlayer == null || !mPrepared) return;
            int vw = mPlayer.getVideoWidth();
            int vh = mPlayer.getVideoHeight();
            int w = view.getWidth();
            int h = view.getHeight();
            if (vw <= 0 || vh <= 0 || w <= 0 || h <= 0) return;
            float scale = Math.max(w / (float) vw, h / (float) vh);
            Matrix matrix = new Matrix();
            matrix.setScale(scale * vw / w, scale * vh / h, w / 2f, h / 2f);
            view.setTransform(matrix);
        }

        @Override
        public void onSurfaceTextureAvailable(@NonNull SurfaceTexture texture, int w, int h) {
            if (mPrepareRequested) start(texture);
        }

        @Override
        public void onSurfaceTextureSizeChanged(@NonNull SurfaceTexture texture, int w, int h) {
            applyCrop();
        }

        @Override
        public boolean onSurfaceTextureDestroyed(@NonNull SurfaceTexture texture) {
            // The page went away under the player.
            release();
            return true;
        }

        @Override
        public void onSurfaceTextureUpdated(@NonNull SurfaceTexture texture) {}
    }
}
