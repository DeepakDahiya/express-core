/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.ValueAnimator;
import android.app.Activity;
import android.content.Context;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.Nullable;

import com.bumptech.glide.Glide;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.browser_express_search.SearchButtonController.Overlays;
import org.chromium.chrome.browser.browser_express_search.SearchButtonController.Pill;

import java.lang.ref.WeakReference;

/**
 * 07 §2 · "your reaction lives here", on the website after Send (reference "Lives Here Phone").
 *
 * <p>The page is already closing into the button (SearchConversation). Times from Send: the take
 * lifts as a small white card (0–380 ms); once the page has closed it arcs down into the button
 * (500–1100 ms, ease-in, a 120dp arc, shrinking and tilting); at 1100 the button bumps 28% with a
 * wasabi ping and turns live; the bar widens 190 → 222 over 420 ms while "1" rolls up (+100 ms)
 * and the unseen dot pops (+300 ms); the tooltip rises at +450 ms and stays 4 s or until tapped;
 * the glint passes at +550 ms and then every 5 s. Reduced motion: no card, 200 ms crossfades.
 *
 * <p>Also the failure banner on the website (08): "Couldn't post your reaction" + Retry.
 */
final class LivesHereOverlay {
    private static final float LIFT_MS = 380;
    private static final float FLY_AT = 500;
    private static final float FLY_MS = 600;
    private static final float GULP_AT = FLY_AT + FLY_MS;
    private static final float END_AT = GULP_AT + 1100;
    private static final long TIP_MS = 4000;
    private static final float TIP_W = 276;

    private static @Nullable WeakReference<View> sBanner;

    private final Activity mActivity;
    private final Context mContext;
    private final SearchButtonController mController;
    private final Pill mPill;
    private final SearchResultsPage.TakePreview mTake;

    private @Nullable FrameLayout mLayer;
    private @Nullable View mCard;
    private @Nullable View mRing;
    private @Nullable ValueAnimator mClock;
    private boolean mLanded;
    private boolean mCancelled;
    private boolean mGlintStarted;
    private boolean mTipShown;
    private boolean mTipGone;
    private float mStartX;
    private float mStartY;

    LivesHereOverlay(Activity activity, SearchButtonController controller, Pill pill,
            SearchResultsPage.TakePreview take) {
        mActivity = activity;
        mContext = activity;
        mController = controller;
        mPill = pill;
        mTake = take;
    }

    void start() {
        mLayer = Overlays.topLayer(mActivity);
        if (!SearchStyle.motion()) {
            // No fly-in: the button crossfades to its new state and the tooltip fades in.
            mLayer.postDelayed(() -> {
                if (mCancelled) return;
                land();
                mPill.setCountReveal(1f);
                mPill.countGroup.setAlpha(0f);
                mPill.countGroup.animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS).start();
                mController.growBar(SearchStyle.REDUCED_MS);
                showTip();
            }, SearchStyle.REDUCED_MS);
            return;
        }
        mLayer.post(() -> {
            if (mCancelled || mLayer == null) return;
            mCard = buildCard();
            mCard.setAlpha(0f);
            mLayer.addView(mCard, new FrameLayout.LayoutParams(
                    SearchStyle.dp(mContext, 300), ViewGroup.LayoutParams.WRAP_CONTENT));
            // Over the composer's field, where the take was written.
            mStartX = mLayer.getWidth() * 174f / 402f;
            mStartY = mLayer.getHeight() * 0.63f;
            // A long clock read in animation time; frame() ends it at END_AT.
            ValueAnimator clock = ValueAnimator.ofFloat(0f, 1f);
            clock.setDuration(60_000);
            clock.setInterpolator(null);
            clock.addUpdateListener(a -> frame(a.getCurrentPlayTime()));
            mClock = clock;
            clock.start();
        });
    }

    /** Stops and removes everything; the button keeps whatever it shows now. */
    void cancel() {
        mCancelled = true;
        if (mClock != null) {
            mClock.removeAllUpdateListeners();
            mClock.cancel();
        }
        mClock = null;
        mPill.bar.setScaleX(1f);
        mPill.bar.setScaleY(1f);
        mPill.setBob(1f);
        mPill.count.setTranslationY(0f);
        mPill.dot.setScaleX(1f);
        mPill.dot.setScaleY(1f);
        Overlays.remove(mLayer);
        mLayer = null;
    }

    private void frame(float t) {
        if (mCancelled || mLayer == null) return;
        float dp = SearchStyle.dpf(mContext, 1);

        // The card: lifts, then arcs into the icon.
        View card = mCard;
        if (card != null && card.getWidth() > 0) {
            float lift = Overlays.eo(t / LIFT_MS);
            float fly = Overlays.ei((t - FLY_AT) / FLY_MS);
            int[] icon = Overlays.centerIn(mLayer, mPill.tile);
            float sy0 = mStartY - 140f * dp * lift * (mLayer.getHeight() / (893f * dp));
            float cx = mStartX + (icon[0] - mStartX) * fly;
            float cy = sy0 + (icon[1] - sy0) * fly - 120f * dp * (float) Math.sin(Math.PI * fly);
            float sc = (0.92f + 0.08f * lift) * (1f - 0.9f * fly);
            card.setX(cx - card.getWidth() / 2f);
            card.setY(cy - card.getHeight() / 2f);
            card.setScaleX(sc);
            card.setScaleY(sc);
            card.setRotation(-6f * (float) Math.sin(Math.PI * fly));
            card.setAlpha(Overlays.cl(t / 120f) * (1f - Overlays.cl((t - (GULP_AT - 90)) / 90f)));
        }

        if (t < GULP_AT) return;
        if (!mLanded) {
            land();
            mController.growBar(420);
            if (card != null) card.setVisibility(View.GONE);
        }
        float g = t - GULP_AT;
        float bump = (float) Math.sin(Math.PI * Overlays.cl(g / 320f));
        mPill.setBob(1f + 0.28f * bump);
        mPill.bar.setScaleX(1f + 0.04f * bump);
        mPill.bar.setScaleY(1f + 0.04f * bump);
        // The ping: a wasabi ring spreading 14dp and fading over 600 ms.
        if (mRing != null) {
            float p = Overlays.eo(g / 600f);
            float grow = 1f + p * (28f * dp) / Math.max(1f, mRing.getWidth());
            mRing.setScaleX(grow);
            mRing.setScaleY(grow);
            mRing.setAlpha(1f - Overlays.cl(g / 600f));
            int[] icon = Overlays.centerIn(mLayer, mPill.tile);
            mRing.setX(icon[0] - mRing.getWidth() / 2f);
            mRing.setY(icon[1] - mRing.getHeight() / 2f);
        }
        // "1" rolls up, the dot pops.
        float num = Overlays.eo((g - 100f) / 300f);
        mPill.setCountReveal(Overlays.cl((g - 100f) / 300f));
        mPill.count.setAlpha(Overlays.cl((g - 100f) / 200f));
        mPill.count.setTranslationY(10f * dp * (1f - num));
        float dot = Overlays.ob((g - 300f) / 300f);
        mPill.dot.setScaleX(dot);
        mPill.dot.setScaleY(dot);
        if (g >= 450f && !mTipShown) showTip();
        if (g >= 550f && !mGlintStarted) {
            mGlintStarted = true;
            mController.startGlint(0);
        }
        if (t >= END_AT) finish();
    }

    /** The button turns live with "1" and the dot (still hidden: the frames bring them in). */
    private void land() {
        mLanded = true;
        mController.onLivesHereLanded();
        mPill.count.setText(SearchStyle.count(1));
        mPill.dot.setVisibility(View.VISIBLE);
        mPill.countGroup.animate().cancel();
        mPill.countGroup.setAlpha(1f);
        mPill.count.setTranslationX(0f);
        mPill.showCount(true);
        if (SearchStyle.motion()) {
            mPill.setCountReveal(0f);
            mPill.count.setAlpha(0f);
            mPill.dot.setScaleX(0f);
            mPill.dot.setScaleY(0f);
            mPill.section.performHapticFeedback(android.view.HapticFeedbackConstants.CONFIRM);
            if (mLayer != null) {
                mRing = new View(mContext);
                GradientDrawable ring = SearchStyle.round(0x00000000, SearchStyle.dpf(mContext, 10));
                ring.setStroke(SearchStyle.dp(mContext, 6), 0x73C4F032);
                mRing.setBackground(ring);
                int size = SearchStyle.dp(mContext, 36);
                mLayer.addView(mRing, new FrameLayout.LayoutParams(size, size));
                int[] icon = Overlays.centerIn(mLayer, mPill.tile);
                mRing.setX(icon[0] - size / 2f);
                mRing.setY(icon[1] - size / 2f);
                mRing.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            }
        }
    }

    private void finish() {
        if (mClock != null) {
            mClock.removeAllUpdateListeners();
            mClock.cancel();
        }
        mClock = null;
        mPill.setBob(1f);
        mPill.bar.setScaleX(1f);
        mPill.bar.setScaleY(1f);
        mPill.setCountReveal(1f);
        mPill.count.setAlpha(1f);
        mPill.count.setTranslationY(0f);
        mPill.dot.setScaleX(1f);
        mPill.dot.setScaleY(1f);
        if (mCard != null && mLayer != null) mLayer.removeView(mCard);
        mCard = null;
        if (mRing != null && mLayer != null) mLayer.removeView(mRing);
        mRing = null;
        // The layer stays while the tooltip is up; the tooltip removes it.
        if (!mTipShown || mTipGone) {
            Overlays.remove(mLayer);
            mLayer = null;
            mController.onLivesHereDone();
        }
    }

    // ---------------------------------------------------------------------------------------------
    // The take card and the tooltip
    // ---------------------------------------------------------------------------------------------

    /** White r18 card: face, "<handle> · just now", the text (and a small still if it has one). */
    private View buildCard() {
        Context c = mContext;
        LinearLayout card = new LinearLayout(c);
        card.setOrientation(LinearLayout.HORIZONTAL);
        card.setBackground(SearchStyle.round(SearchStyle.WHITE, SearchStyle.dpf(c, 18)));
        card.setElevation(SearchStyle.dpf(c, 12));
        card.setPadding(SearchStyle.dp(c, 14), SearchStyle.dp(c, 12), SearchStyle.dp(c, 14),
                SearchStyle.dp(c, 12));
        card.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);

        View face = Overlays.face(c, mTake.face, 30, false);
        card.addView(face, new LinearLayout.LayoutParams(
                SearchStyle.dp(c, 30), SearchStyle.dp(c, 30)));

        LinearLayout text = new LinearLayout(c);
        text.setOrientation(LinearLayout.VERTICAL);
        TextView name = new TextView(c);
        SearchStyle.type(name, 600, 12.5f, 15f, 0f);
        name.setTextColor(SearchStyle.INK);
        name.setSingleLine(true);
        name.setEllipsize(TextUtils.TruncateAt.END);
        name.setText(c.getString(R.string.browser_express_search_just_now, mTake.handle));
        text.addView(name);
        if (!TextUtils.isEmpty(mTake.text)) {
            TextView body = new TextView(c);
            SearchStyle.type(body, 400, 14f, 19f, 0f);
            body.setTextColor(SearchStyle.INK);
            body.setMaxLines(3);
            body.setEllipsize(TextUtils.TruncateAt.END);
            body.setText(mTake.text.trim());
            LinearLayout.LayoutParams bodyParams = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            bodyParams.topMargin = SearchStyle.dp(c, 3);
            text.addView(body, bodyParams);
        }
        LinearLayout.LayoutParams textParams = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        textParams.setMarginStart(SearchStyle.dp(c, 10));
        card.addView(text, textParams);

        if (mTake.mediaUri != null) {
            ImageView still = new ImageView(c);
            still.setScaleType(ImageView.ScaleType.CENTER_CROP);
            still.setBackgroundColor(SearchStyle.INK);
            Overlays.clipRound(still, SearchStyle.dpf(c, 8));
            LinearLayout.LayoutParams stillParams = new LinearLayout.LayoutParams(
                    SearchStyle.dp(c, 40), SearchStyle.dp(c, 40));
            stillParams.setMarginStart(SearchStyle.dp(c, 10));
            card.addView(still, stillParams);
            try {
                Glide.with(still).load(Uri.parse(mTake.mediaUri)).centerCrop().into(still);
            } catch (IllegalArgumentException e) {
                // The activity is going away.
            }
        }
        return card;
    }

    /** The dark tooltip pointing at the button: 4 s, or until tapped. */
    private void showTip() {
        mTipShown = true;
        FrameLayout layer = mLayer;
        if (layer == null) return;
        Context c = mContext;
        float dp = SearchStyle.dpf(c, 1);
        int width = SearchStyle.dp(c, TIP_W);
        int[] icon = Overlays.centerIn(layer, mPill.tile);
        int[] bar = Overlays.centerIn(layer, mPill.bar);
        float barTop = bar[1] - mPill.bar.getHeight() / 2f;
        float left = Math.min(layer.getWidth() - 12 * dp - width, Math.max(12 * dp, icon[0] - width / 2f));
        float arrowX = icon[0] - left;

        FrameLayout tip = new FrameLayout(c);
        tip.setClipChildren(false);
        LinearLayout box = new LinearLayout(c);
        box.setOrientation(LinearLayout.HORIZONTAL);
        box.setGravity(Gravity.CENTER_VERTICAL);
        box.setBackground(SearchStyle.round(SearchStyle.INK, 18 * dp));
        box.setElevation(12 * dp);
        box.setPadding(SearchStyle.dp(c, 14), SearchStyle.dp(c, 12), SearchStyle.dp(c, 14),
                SearchStyle.dp(c, 12));

        FrameLayout ringed = new FrameLayout(c);
        GradientDrawable wasabi = new GradientDrawable();
        wasabi.setShape(GradientDrawable.OVAL);
        wasabi.setColor(SearchStyle.WASABI);
        ringed.setBackground(wasabi);
        View face = Overlays.face(c, mTake.face, 34, false);
        ringed.addView(face, new FrameLayout.LayoutParams(
                SearchStyle.dp(c, 34), SearchStyle.dp(c, 34), Gravity.CENTER));
        box.addView(ringed, new LinearLayout.LayoutParams(
                SearchStyle.dp(c, 38), SearchStyle.dp(c, 38)));

        LinearLayout lines = new LinearLayout(c);
        lines.setOrientation(LinearLayout.VERTICAL);
        TextView title = new TextView(c);
        SearchStyle.type(title, 600, 14.5f, 18f, 0f);
        title.setTextColor(SearchStyle.WARM_WHITE);
        title.setText(R.string.browser_express_search_lives_here);
        lines.addView(title);
        TextView sub = new TextView(c);
        SearchStyle.type(sub, 400, 12.5f, 16f, 0f);
        sub.setTextColor(SearchStyle.GREY_EYEBROW);
        sub.setText(R.string.browser_express_search_lives_here_sub);
        LinearLayout.LayoutParams subParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        subParams.topMargin = SearchStyle.dp(c, 2);
        lines.addView(sub, subParams);
        LinearLayout.LayoutParams linesParams = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        // 10dp from the 34dp face (its 2dp ring is inside the 38).
        linesParams.setMarginStart(SearchStyle.dp(c, 8));
        box.addView(lines, linesParams);
        tip.addView(box, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        // The pointer: a 14dp ink square turned 45°, half under the box.
        View arrow = new View(c);
        arrow.setBackground(SearchStyle.round(SearchStyle.INK, 2 * dp));
        arrow.setRotation(45f);
        arrow.setElevation(12 * dp);
        int a = SearchStyle.dp(c, 14);
        FrameLayout.LayoutParams arrowParams = new FrameLayout.LayoutParams(a, a, Gravity.BOTTOM);
        arrowParams.leftMargin = Math.round(arrowX - a / 2f);
        arrowParams.bottomMargin = -SearchStyle.dp(c, 6);
        tip.addView(arrow, arrowParams);

        tip.setContentDescription(c.getString(R.string.browser_express_search_lives_here) + ". "
                + c.getString(R.string.browser_express_search_lives_here_sub));
        tip.setFocusable(true);
        tip.setOnClickListener(v -> dismissTip(tip));
        layer.addView(tip, new FrameLayout.LayoutParams(width, ViewGroup.LayoutParams.WRAP_CONTENT));
        tip.setX(left);
        // 14dp above the bar's top edge.
        tip.post(() -> {
            tip.setY(barTop - 14 * dp - tip.getHeight());
            tip.setPivotX(arrowX);
            tip.setPivotY(tip.getHeight());
            tip.announceForAccessibility(tip.getContentDescription());
            if (!SearchStyle.motion()) {
                tip.setAlpha(0f);
                tip.animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS).start();
                return;
            }
            ValueAnimator in = ValueAnimator.ofFloat(0f, 480f);
            in.setDuration(480);
            in.setInterpolator(null);
            in.addUpdateListener(an -> {
                float p = (float) an.getAnimatedValue();
                tip.setAlpha(Overlays.cl(p / 200f));
                tip.setTranslationY(14 * dp * (1f - Overlays.eo(p / 420f)));
                float s = 0.85f + 0.15f * Overlays.ob(p / 480f);
                tip.setScaleX(s);
                tip.setScaleY(s);
            });
            in.start();
        });
        tip.setAlpha(0f);
        tip.postDelayed(() -> dismissTip(tip), TIP_MS);
    }

    private void dismissTip(View tip) {
        if (mTipGone) return;
        mTipGone = true;
        tip.animate().alpha(0f).setDuration(SearchStyle.REDUCED_MS).withEndAction(() -> {
            if (mClock != null) return; // still landing; finish() removes the layer
            Overlays.remove(mLayer);
            mLayer = null;
            mController.onLivesHereDone();
        }).start();
    }

    // ---------------------------------------------------------------------------------------------
    // The failure banner (08 · Start conversation upload fails)
    // ---------------------------------------------------------------------------------------------

    /**
     * "Couldn't post your reaction" + Retry, floating over the website above the bar until Retry
     * is tapped or the user leaves the search. Retry runs {@code retry} (the draft is kept).
     */
    static void showFailure(Activity activity, Pill pill, Runnable retry) {
        hideFailure();
        Context c = activity;
        float dp = SearchStyle.dpf(c, 1);
        FrameLayout layer = Overlays.topLayer(activity);
        LinearLayout banner = new LinearLayout(c);
        banner.setOrientation(LinearLayout.HORIZONTAL);
        banner.setGravity(Gravity.CENTER_VERTICAL);
        banner.setBackground(SearchStyle.round(SearchStyle.INK, 16 * dp));
        banner.setElevation(12 * dp);
        banner.setPaddingRelative(SearchStyle.dp(c, 16), 0, SearchStyle.dp(c, 4), 0);
        banner.setMinimumHeight(SearchStyle.dp(c, 52));
        banner.setClickable(true);

        TextView message = new TextView(c);
        SearchStyle.type(message, 500, 14f, 19f, 0f);
        message.setTextColor(SearchStyle.WARM_WHITE);
        message.setText(R.string.browser_express_search_post_failed);
        banner.addView(message, new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        TextView action = new TextView(c);
        SearchStyle.type(action, 700, 14f, 0f, 0f);
        action.setTextColor(SearchStyle.WASABI);
        action.setGravity(Gravity.CENTER);
        action.setText(R.string.browser_express_search_retry);
        action.setPadding(SearchStyle.dp(c, 12), 0, SearchStyle.dp(c, 12), 0);
        SearchStyle.minTouch(action);
        action.setOnClickListener(v -> {
            hideFailure();
            retry.run();
        });
        banner.addView(action, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, SearchStyle.dp(c, 48)));

        FrameLayout.LayoutParams params = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        params.leftMargin = SearchStyle.dp(c, 16);
        params.rightMargin = SearchStyle.dp(c, 16);
        layer.addView(banner, params);
        banner.setAlpha(0f);
        banner.post(() -> {
            int[] bar = Overlays.centerIn(layer, pill.bar);
            float barTop = pill.bar.isShown() ? bar[1] - pill.bar.getHeight() / 2f
                                              : layer.getHeight() - 24 * dp;
            banner.setY(barTop - 12 * dp - banner.getHeight());
            boolean motion = SearchStyle.motion();
            float rise = motion ? 12 * dp : 0f;
            banner.setY(banner.getY() + rise);
            banner.animate().alpha(1f).yBy(-rise)
                    .setDuration(motion ? 260 : SearchStyle.REDUCED_MS)
                    .setInterpolator(SearchStyle.EASE_OUT).start();
            banner.announceForAccessibility(message.getText());
        });
        sBanner = new WeakReference<>(layer);
    }

    static void hideFailure() {
        View layer = sBanner != null ? sBanner.get() : null;
        sBanner = null;
        Overlays.remove(layer);
    }
}
