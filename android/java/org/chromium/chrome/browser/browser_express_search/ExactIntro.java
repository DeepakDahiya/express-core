/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import static org.chromium.chrome.browser.browser_express_search.CompiledHero.cl;
import static org.chromium.chrome.browser.browser_express_search.CompiledHero.eio;
import static org.chromium.chrome.browser.browser_express_search.CompiledHero.eo;
import static org.chromium.chrome.browser.browser_express_search.CompiledHero.ob;

import android.animation.TimeAnimator;
import android.content.Context;
import android.graphics.BlurMaskFilter;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.RenderEffect;
import android.graphics.Shader;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.text.Spanned;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.recyclerview.widget.RecyclerView;

import com.bumptech.glide.Glide;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.app.helpers.ProfileAvatar;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.ntp.Post;
import org.chromium.chrome.browser.ntp.SubPost;

import java.util.ArrayList;
import java.util.List;

/**
 * Case 2's intro (spec/04 "Intro timeline", reference Exact Post Phone, variant hybrid), ~2.1s,
 * every time: the post's first take blurred behind everything ("<handle> · now playing"), two
 * faint real posts flicking through while it searches, then the matched post landing as its real
 * Home card with a bump, a wasabi ring ping and glow, the search glyph turning into a check, "FOUND
 * IT" stamping in and the marker sweeping the matched words. The card then shrinks toward the top
 * bar where the hashtag takes its place, the blur clears and the stream opens. Tap anywhere to skip
 * to the stream. If the first take's still isn't ready, the searching stage holds up to 3s, after
 * which the intro lands on the post page instead.
 */
final class ExactIntro {
    interface Listener {
        /** Opens the stream; false when it could not (the intro then lands on the post page). */
        boolean onStream();

        void onPostPage();
    }

    private static final long CARD_AT = 620;
    private static final long PING_AT = 1000;
    private static final long FOLD0 = 2150;
    private static final long STREAM_AT = FOLD0 + 200;
    private static final long END_AT = FOLD0 + 650;
    private static final long HOLD_MAX = 3000;
    /** How long the intro stays under the stream's sheet while it slides up. */
    private static final long COVER_HOLD_MS = 600;
    private static final long REDUCED_HOLD_MS = 1200;

    private static final int DIM = 0x8C0C0E0D; // rgba(12,14,13,.55)
    private static final int GHOST_AUTHOR = 0xFF676767;
    private static final int GHOST_TEXT = 0xFF111111;
    private static final int GHOST_MEDIA = 0xFFDCDAD2;

    private final SearchResultsPage mPage;
    private final SearchUgc mResult;
    private final Listener mListener;
    private final Context mContext;
    private final Handler mHandler = new Handler(Looper.getMainLooper());

    private final FrameLayout mOverlay;
    private @Nullable View mBlurred;
    private @Nullable View mNowPlaying;
    private final List<View> mGhosts = new ArrayList<>();
    private final LinearLayout mStage;
    private final View mCheckCircle;
    private final SearchGlyph mGlyph;
    private final TextView mFound;
    private final PingView mPing;
    private final RecyclerView mCard;
    private final View mTag;
    private @Nullable TextView mCaption;

    private @Nullable TimeAnimator mClock;
    private boolean mReady;
    private boolean mHolding;
    private long mShift;
    private boolean mStreamRequested;
    private boolean mDone;
    private boolean mStarted;

    /**
     * Puts the intro's first frame (the blurred first take) over the page at once, so the page's
     * circle opens onto it; {@link #start} then plays it.
     */
    static ExactIntro prepare(SearchResultsPage page, SearchUgc result, Listener listener) {
        ExactIntro intro = new ExactIntro(page, result, listener);
        page.addOverlay(intro.mOverlay);
        intro.mOverlay.setAlpha(0f);
        intro.mOverlay.animate().alpha(1f).setDuration(150).start();
        return intro;
    }

    private ExactIntro(SearchResultsPage page, SearchUgc result, Listener listener) {
        mPage = page;
        mResult = result;
        mListener = listener;
        mContext = page.getContext();
        Context context = mContext;
        Comment first = result.exactTakes.isEmpty() ? null : result.exactTakes.get(0);

        mOverlay = new FrameLayout(context);
        mOverlay.setBackgroundColor(SearchStyle.INK);
        mOverlay.setClipChildren(false);

        // The first take: sharp underneath, blurred and dimmed on top until the handoff.
        mReady = first == null || SearchUgc.isText(first);
        if (first != null && !SearchUgc.isText(first)) {
            ImageView sharp = new ImageView(context);
            sharp.setScaleType(ImageView.ScaleType.CENTER_CROP);
            mOverlay.addView(sharp, matchParent());
            TakeTile.loadStill(sharp, first, () -> mReady = true);
            FrameLayout blurred = new FrameLayout(context);
            ImageView blurredStill = new ImageView(context);
            blurredStill.setScaleType(ImageView.ScaleType.CENTER_CROP);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                float radius = SearchStyle.dpf(context, 22);
                blurredStill.setRenderEffect(
                        RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP));
                TakeTile.loadStill(blurredStill, first, null);
            }
            blurred.setBackgroundColor(SearchStyle.INK);
            blurred.addView(blurredStill, matchParent());
            View dim = new View(context);
            dim.setBackgroundColor(DIM);
            blurred.addView(dim, matchParent());
            mOverlay.addView(blurred, matchParent());
            mBlurred = blurred;

            // "<handle> · now playing", centred 64 above the bottom: face 20, gap 7.
            LinearLayout label = new LinearLayout(context);
            label.setOrientation(LinearLayout.HORIZONTAL);
            label.setGravity(Gravity.CENTER_VERTICAL);
            label.addView(TakeTile.face(context, first, 20, true),
                    TakeTile.faceParams(context, 20, true));
            TextView labelText = new TextView(context);
            SearchStyle.type(labelText, 500, 12f, 15f, 0f);
            labelText.setTextColor(SearchStyle.CAPTION_ON_VIDEO);
            labelText.setSingleLine(true);
            labelText.setText(context.getString(
                    R.string.browser_express_search_now_playing, SearchUgc.handleOf(first)));
            LinearLayout.LayoutParams labelTextParams = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            labelTextParams.setMarginStart(dp(7));
            label.addView(labelText, labelTextParams);
            FrameLayout.LayoutParams labelParams = new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                    Gravity.BOTTOM | Gravity.CENTER_HORIZONTAL);
            labelParams.bottomMargin = dp(64);
            mOverlay.addView(label, labelParams);
            label.setAlpha(0f);
            mNowPlaying = label;
        }

        // Searching: two faint real posts.
        for (int j = 0; j < Math.min(2, result.morePosts.size()); j++) {
            View ghost = ghostCard(context, result.morePosts.get(j));
            ghost.setAlpha(0f);
            ghost.setScaleX(0.94f);
            ghost.setScaleY(0.94f);
            FrameLayout.LayoutParams ghostParams = new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                    Gravity.TOP);
            ghostParams.setMargins(dp(12), 0, dp(12), 0);
            mOverlay.addView(ghost, ghostParams);
            mGhosts.add(ghost);
        }

        // The found post: "FOUND IT" row (padding 0 8, gap 6) over the Home card, gap 12.
        mStage = new LinearLayout(context);
        mStage.setOrientation(LinearLayout.VERTICAL);
        mStage.setClipChildren(false);
        mStage.setClipToPadding(false);
        LinearLayout foundRow = new LinearLayout(context);
        foundRow.setOrientation(LinearLayout.HORIZONTAL);
        foundRow.setGravity(Gravity.CENTER_VERTICAL);
        foundRow.setPadding(dp(8), 0, dp(8), 0);
        foundRow.setClipChildren(false);
        FrameLayout glyphSlot = new FrameLayout(context);
        mCheckCircle = new View(context);
        GradientDrawable circle = new GradientDrawable();
        circle.setShape(GradientDrawable.OVAL);
        circle.setColor(SearchStyle.WASABI);
        mCheckCircle.setBackground(circle);
        mCheckCircle.setScaleX(0f);
        mCheckCircle.setScaleY(0f);
        glyphSlot.addView(mCheckCircle, matchParent());
        mGlyph = new SearchGlyph(dp(12), SearchStyle.WASABI, 3f);
        ImageView glyph = new ImageView(context);
        glyph.setImageDrawable(mGlyph);
        glyphSlot.addView(glyph, new FrameLayout.LayoutParams(dp(12), dp(12), Gravity.CENTER));
        foundRow.addView(glyphSlot, new LinearLayout.LayoutParams(dp(16), dp(16)));
        mFound = new TextView(context);
        SearchStyle.type(mFound, 700, 13f, 16f, 0.08f);
        mFound.setAllCaps(true);
        mFound.setTextColor(SearchStyle.WASABI);
        mFound.setSingleLine(true);
        mFound.setText(R.string.browser_express_search_found_it);
        mFound.setAlpha(0f);
        LinearLayout.LayoutParams foundParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        foundParams.setMarginStart(dp(6));
        foundRow.addView(mFound, foundParams);
        mStage.addView(foundRow);

        FrameLayout cardHolder = new FrameLayout(context);
        cardHolder.setClipChildren(false);
        mPing = new PingView(context, dp(PingView.MARGIN_DP));
        FrameLayout.LayoutParams pingParams = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
        int m = -dp(PingView.MARGIN_DP);
        pingParams.setMargins(m, m, m, m);
        cardHolder.addView(mPing, pingParams);
        mCard = ExactPostHero.homeCard(context, result.exactPost, result);
        cardHolder.addView(mCard, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        LinearLayout.LayoutParams holderParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        holderParams.topMargin = dp(12);
        mStage.addView(cardHolder, holderParams);
        FrameLayout.LayoutParams stageParams = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP);
        stageParams.setMargins(dp(12), 0, dp(12), 0);
        mOverlay.addView(mStage, stageParams);
        mStage.setAlpha(0f);

        // Where the card lands: 280 down a 893-tall screen on the reference phone; the ghosts
        // pass 26 below that.
        mOverlay.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            int top = Math.round((b - t) * 280f / 893f);
            setTopMargin(mStage, top);
            for (View ghost : mGhosts) setTopMargin(ghost, top + dp(26));
        });

        // The top bar's "#Hashtag" (the quoted search for a new conversation), with the Back arrow.
        mTag = tagRow(context);
        mTag.setAlpha(0f);
        mOverlay.addView(mTag, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, page.topBarHeight(), Gravity.TOP));

        // Tap anywhere: straight to the stream.
        View tap = new View(context);
        tap.setClickable(true);
        tap.setContentDescription(context.getString(R.string.browser_express_search_found_it));
        tap.setOnClickListener(v -> skip());
        mOverlay.addView(tap, matchParent());
    }

    /** Plays the intro; it then opens the stream or lands on the post page. */
    void start() {
        if (mDone || mStarted) return;
        mStarted = true;
        if (!SearchStyle.motion()) {
            startReduced();
            return;
        }
        mClock = new TimeAnimator();
        mClock.setTimeListener((animation, total, delta) -> frame(total));
        mClock.start();
    }

    /** Stops at once and takes the intro away (the page is going). */
    void cancel() {
        mDone = true;
        stopClock();
        mHandler.removeCallbacksAndMessages(null);
        mPage.removeOverlay(mOverlay);
    }

    // ---------------------------------------------------------------------------------------------
    // Timeline
    // ---------------------------------------------------------------------------------------------

    private void frame(long e) {
        if (mDone) return;
        if (mPage.isClosing()) {
            cancel();
            return;
        }
        // The stream isn't ready when the card would land: keep searching, up to 3s.
        if (!mReady && e >= CARD_AT) {
            if (e > HOLD_MAX) {
                landOnPostPage();
                return;
            }
            mHolding = true;
            drawGhosts(160 + ((e - 160) % 440));
            return;
        }
        if (mHolding) {
            mHolding = false;
            mShift = e - CARD_AT;
        }
        long ee = e - mShift;
        draw(ee);
        if (ee >= STREAM_AT && !mStreamRequested) openStream();
        if (ee >= END_AT) stopClock();
    }

    private void draw(long ee) {
        drawGhosts(ee);

        float fold = eio((ee - FOLD0) / 420f);
        mStage.setAlpha(cl((ee - CARD_AT) / 160f) * (1f - cl((ee - FOLD0 - 60) / 260f)));
        mStage.setPivotX(mStage.getWidth() / 2f);
        mStage.setPivotY(0f);
        mStage.setTranslationX(SearchStyle.dpf(mContext, -78 * fold));
        mStage.setTranslationY(SearchStyle.dpf(mContext,
                (1f - eo((ee - CARD_AT) / 380f)) * 60f - 236f * fold));
        float scale = (0.9f + 0.1f * ob((ee - CARD_AT) / 420f)) * (1f - 0.62f * fold);
        mStage.setScaleX(scale);
        mStage.setScaleY(scale);

        // Found: ring ping and glow, the glyph turning into a check, FOUND IT, the marker.
        float ping = eo((ee - PING_AT) / 600f);
        float glow = cl((ee - PING_AT) / 900f);
        mPing.set(ee < PING_AT ? 0f : SearchStyle.dpf(mContext, 2 + 20 * ping),
                ee < PING_AT ? 0f : 0.95f * (1f - cl((ee - PING_AT) / 600f)),
                SearchStyle.dpf(mContext, 12 + 20 * ping),
                SearchStyle.dpf(mContext, 30 * (1f - glow)),
                ee < PING_AT ? 0f : 0.45f * (1f - glow));
        float check = ob((ee - PING_AT) / 380f);
        mCheckCircle.setScaleX(check);
        mCheckCircle.setScaleY(check);
        mGlyph.setColor(ee >= PING_AT ? SearchStyle.INK : SearchStyle.WASABI);
        mGlyph.setCheck(ee < PING_AT ? 0f : eo((ee - PING_AT) / 400f));
        mFound.setPivotX(0f);
        mFound.setPivotY(mFound.getHeight() / 2f);
        float stamp = 0.7f + 0.3f * ob((ee - 1040) / 380f);
        mFound.setScaleX(stamp);
        mFound.setScaleY(stamp);
        mFound.setAlpha(cl((ee - 1040) / 150f));
        sweep(eio((ee - 1250) / 380f));

        if (mNowPlaying != null) {
            mNowPlaying.setAlpha(cl((ee - 1500) / 300f) * (1f - cl((ee - FOLD0) / 250f)));
        }
        if (mBlurred != null) mBlurred.setAlpha(1f - cl((ee - FOLD0) / 450f));
        mTag.setAlpha(cl((ee - FOLD0 - 200) / 300f));
    }

    /** Ghost j passes 160 + 210j → +230: rising 40 → −50, fading in and out to .75. */
    private void drawGhosts(long e) {
        for (int j = 0; j < mGhosts.size(); j++) {
            View ghost = mGhosts.get(j);
            long a = 160 + j * 210L;
            float p = cl((e - a) / 230f);
            boolean visible = e >= a && e < a + 230;
            ghost.setTranslationY(SearchStyle.dpf(mContext, 40 - 90 * eio(p)));
            ghost.setAlpha(visible ? (float) Math.sin(Math.PI * p) * 0.75f : 0f);
        }
    }

    /** The marker behind the caption's matched words, drawn to {@code progress}. */
    private void sweep(float progress) {
        if (mCaption == null) mCaption = mCard.findViewById(R.id.post_caption);
        if (mCaption == null || !(mCaption.getText() instanceof Spanned)) return;
        Spanned text = (Spanned) mCaption.getText();
        SearchStyle.MarkerSpan[] markers =
                text.getSpans(0, text.length(), SearchStyle.MarkerSpan.class);
        if (markers.length == 0) return;
        for (SearchStyle.MarkerSpan marker : markers) marker.setProgress(progress);
        mCaption.invalidate();
    }

    // ---------------------------------------------------------------------------------------------
    // Endings
    // ---------------------------------------------------------------------------------------------

    private void skip() {
        if (mDone || mStreamRequested) return;
        stopClock();
        openStream();
    }

    private void openStream() {
        mStreamRequested = true;
        if (!mListener.onStream()) {
            landOnPostPage();
            return;
        }
        // The sheet slides up over the intro; then it goes.
        mHandler.postDelayed(() -> finish(null), COVER_HOLD_MS);
    }

    private void landOnPostPage() {
        if (mDone) return;
        stopClock();
        finish(mListener::onPostPage);
    }

    private void finish(@Nullable Runnable then) {
        if (mDone) return;
        mDone = true;
        stopClock();
        mHandler.removeCallbacksAndMessages(null);
        if (then != null) then.run();
        mOverlay.animate().cancel();
        mOverlay.animate().alpha(0f).setDuration(SearchStyle.REDUCED_MS)
                .withEndAction(() -> mPage.removeOverlay(mOverlay))
                .start();
    }

    private void stopClock() {
        if (mClock != null) {
            mClock.setTimeListener(null);
            mClock.cancel();
        }
        mClock = null;
    }

    /** Reduced motion: no searching stage; the found card crossfades in, then the stream. */
    private void startReduced() {
        mStage.setAlpha(1f);
        mCheckCircle.setScaleX(1f);
        mCheckCircle.setScaleY(1f);
        mGlyph.setColor(SearchStyle.INK);
        mGlyph.setCheck(1f);
        mFound.setAlpha(1f);
        if (mNowPlaying != null) mNowPlaying.setAlpha(1f);
        mPing.set(0f, 0f, 0f, 0f, 0f);
        long startedAt = android.os.SystemClock.uptimeMillis();
        Runnable next = new Runnable() {
            @Override
            public void run() {
                if (mDone) return;
                long waited = android.os.SystemClock.uptimeMillis() - startedAt;
                if (mReady && waited >= REDUCED_HOLD_MS) {
                    mTag.setAlpha(1f);
                    openStream();
                } else if (!mReady && waited > HOLD_MAX) {
                    landOnPostPage();
                } else {
                    mHandler.postDelayed(this, 100);
                }
            }
        };
        mHandler.postDelayed(next, REDUCED_HOLD_MS);
    }

    // ---------------------------------------------------------------------------------------------
    // Pieces
    // ---------------------------------------------------------------------------------------------

    /** A faint real post: face 16 + author, one line of caption, its 201-tall picture. */
    private View ghostCard(Context context, Post post) {
        LinearLayout card = new LinearLayout(context);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setBackground(SearchStyle.round(SearchStyle.WHITE, SearchStyle.dpf(context, 12)));
        card.setPadding(dp(10), dp(10), dp(10), dp(10));
        card.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
        SubPost sub = post.getSubPost();
        String author = sub != null ? sub.getAuthorUsername() : post.getPublisherName();
        String avatar = sub != null ? sub.getAuthorProfilePicture() : post.getPublisherImageUrl();
        String caption = sub != null ? sub.getContent() : post.getTitle();
        String image = sub != null ? sub.getMediaImageUrl() : post.getImageUrl();

        LinearLayout head = new LinearLayout(context);
        head.setOrientation(LinearLayout.HORIZONTAL);
        head.setGravity(Gravity.CENTER_VERTICAL);
        ImageView face = new ImageView(context);
        ProfileAvatar.load(face, avatar, author);
        head.addView(face, new LinearLayout.LayoutParams(dp(16), dp(16)));
        TextView name = new TextView(context);
        SearchStyle.type(name, 400, 12f, 15f, 0f);
        name.setTextColor(GHOST_AUTHOR);
        name.setSingleLine(true);
        name.setText(author != null ? author : "");
        LinearLayout.LayoutParams nameParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        nameParams.setMarginStart(dp(6));
        head.addView(name, nameParams);
        card.addView(head, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(16)));

        TextView text = new TextView(context);
        SearchStyle.type(text, 400, 14f, 17f, 0f);
        text.setTextColor(GHOST_TEXT);
        text.setSingleLine(true);
        text.setEllipsize(TextUtils.TruncateAt.END);
        text.setText(caption != null ? caption : "");
        LinearLayout.LayoutParams textParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        textParams.topMargin = dp(10);
        card.addView(text, textParams);

        ImageView media = new ImageView(context);
        media.setScaleType(ImageView.ScaleType.CENTER_CROP);
        media.setBackground(SearchStyle.round(GHOST_MEDIA, SearchStyle.dpf(context, 12)));
        TakeTile.clipRounded(media, SearchStyle.dpf(context, 12));
        if (image != null && !image.isEmpty() && !"null".equals(image)) {
            Glide.with(media).load(image).centerCrop().into(media);
        }
        LinearLayout.LayoutParams mediaParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(201));
        mediaParams.topMargin = dp(10);
        card.addView(media, mediaParams);
        return card;
    }

    /** The top bar's row: Back arrow (40×44) and the hashtag, Inter 600 17/22 white. */
    private View tagRow(Context context) {
        FrameLayout bar = new FrameLayout(context);
        LinearLayout row = new LinearLayout(context);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(6), 0, dp(12), 0);
        ImageView back = new ImageView(context);
        back.setImageDrawable(new Arrow(dp(24)));
        back.setScaleType(ImageView.ScaleType.CENTER);
        back.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        row.addView(back, new LinearLayout.LayoutParams(dp(40), dp(44)));
        TextView title = new TextView(context);
        SearchStyle.type(title, 600, 17f, 22f, 0f);
        title.setTextColor(SearchStyle.WHITE);
        title.setSingleLine(true);
        title.setEllipsize(TextUtils.TruncateAt.END);
        String hashtag = mResult.exactPost != null ? mResult.exactPost.getHashtag() : null;
        title.setText(!mResult.newConversation && hashtag != null && !hashtag.isEmpty()
                        ? (hashtag.startsWith("#") ? hashtag : "#" + hashtag)
                        : SearchStyle.quoted(mPage.query()));
        LinearLayout.LayoutParams titleParams =
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        titleParams.setMarginStart(dp(6));
        row.addView(title, titleParams);
        bar.addView(row, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT,
                dp(52), Gravity.BOTTOM));
        return bar;
    }

    private static void setTopMargin(View view, int top) {
        ViewGroup.MarginLayoutParams params = (ViewGroup.MarginLayoutParams) view.getLayoutParams();
        if (params.topMargin == top) return;
        params.topMargin = top;
        view.post(() -> view.setLayoutParams(params));
    }

    private static FrameLayout.LayoutParams matchParent() {
        return new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
    }

    private int dp(float value) {
        return SearchStyle.dp(mContext, value);
    }

    /**
     * The found card's ping, drawn {@link #MARGIN_DP} beyond the card on every side: a soft
     * wasabi glow and a thin wasabi ring pinging out from it.
     */
    private static final class PingView extends View {
        static final int MARGIN_DP = 40;
        private final int mMargin;
        private final Paint mGlow = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mRing = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF mRect = new RectF();
        private final float mCardRadius;
        private float mRingOut;
        private float mRingRadius;
        private float mGlowRadius;

        PingView(Context context, int marginPx) {
            super(context);
            mMargin = marginPx;
            mCardRadius = SearchStyle.dpf(context, 12);
            setLayerType(LAYER_TYPE_SOFTWARE, null);
            mGlow.setColor(SearchStyle.WASABI);
            mRing.setColor(SearchStyle.WASABI);
            mRing.setStyle(Paint.Style.STROKE);
            mRing.setStrokeWidth(SearchStyle.dpf(context, 2));
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        /** Ring {@code ringOut} outside the card at {@code ringAlpha}; glow blur and alpha. */
        void set(float ringOut, float ringAlpha, float ringRadius, float glowRadius,
                float glowAlpha) {
            mRingOut = ringOut;
            mRingRadius = ringRadius;
            mRing.setAlpha(Math.round(255 * cl(ringAlpha)));
            mGlowRadius = glowRadius;
            mGlow.setAlpha(Math.round(255 * cl(glowAlpha)));
            mGlow.setMaskFilter(glowRadius > 0.5f
                            ? new BlurMaskFilter(glowRadius, BlurMaskFilter.Blur.NORMAL)
                            : null);
            invalidate();
        }

        @Override
        protected void onDraw(@NonNull Canvas canvas) {
            float left = mMargin;
            float top = mMargin;
            float right = getWidth() - mMargin;
            float bottom = getHeight() - mMargin;
            if (right <= left || bottom <= top) return;
            if (mGlow.getAlpha() > 0 && mGlowRadius > 0.5f) {
                mRect.set(left, top, right, bottom);
                canvas.drawRoundRect(mRect, mCardRadius, mCardRadius, mGlow);
            }
            if (mRing.getAlpha() > 0 && mRingOut > 0f) {
                // A 2-wide border whose outer edge sits ringOut outside the card.
                float inset = mRingOut - mRing.getStrokeWidth() / 2f;
                mRect.set(left - inset, top - inset, right + inset, bottom + inset);
                canvas.drawRoundRect(mRect, mRingRadius, mRingRadius, mRing);
            }
        }
    }

    /** The stream's Back arrow: 24, white, 2 stroke, round caps. */
    private static final class Arrow extends Drawable {
        private final int mSize;
        private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);

        Arrow(int size) {
            mSize = size;
            mPaint.setStyle(Paint.Style.STROKE);
            mPaint.setStrokeCap(Paint.Cap.ROUND);
            mPaint.setStrokeJoin(Paint.Join.ROUND);
            mPaint.setColor(SearchStyle.WHITE);
        }

        @Override
        public void draw(@NonNull Canvas canvas) {
            Rect b = getBounds();
            float s = b.width() / 24f;
            mPaint.setStrokeWidth(2 * s);
            canvas.drawLine(b.left + 20 * s, b.top + 12 * s, b.left + 4 * s, b.top + 12 * s,
                    mPaint);
            canvas.drawLine(b.left + 10 * s, b.top + 6 * s, b.left + 4 * s, b.top + 12 * s,
                    mPaint);
            canvas.drawLine(b.left + 4 * s, b.top + 12 * s, b.left + 10 * s, b.top + 18 * s,
                    mPaint);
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
            mPaint.setAlpha(alpha);
        }

        @Override
        public void setColorFilter(@Nullable ColorFilter filter) {
            mPaint.setColorFilter(filter);
        }

        @Override
        public int getOpacity() {
            return PixelFormat.TRANSLUCENT;
        }
    }
}
