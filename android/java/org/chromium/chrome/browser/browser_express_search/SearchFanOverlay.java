/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.Animator;
import android.animation.AnimatorListenerAdapter;
import android.animation.ValueAnimator;
import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RadialGradient;
import android.graphics.RenderEffect;
import android.graphics.Shader;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.Nullable;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.browser_express_search.SearchButtonController.Overlays;
import org.chromium.chrome.browser.browser_express_search.SearchButtonController.Pill;

import java.util.ArrayList;
import java.util.List;

/**
 * 3a · the first-search fan over the website (spec/02, reference "Social Search Phone" variant g).
 *
 * <p>From R (the results shown + 800 ms): the button squashes and pops (R+720), five real takes
 * spiral out of it into a fan above it (R+950, 45 ms apart, back-out), a soft wasabi beam joins
 * button and fan, the button glows and Home dims, a scrim darkens the lower screen. A chip with
 * three authors and "N people are talking about this" (the count rolling up R+1600–2500) sits
 * above the fan, "Watch the reactions" below it. At R+4100 (or when the scrim is tapped) the
 * cards spiral back, the button gulps them and goes live; the controller's 6a settle takes over.
 *
 * <p>Scrim, beam, cards, chip and pill sit under the floating bar; the glow and burst ring round
 * the icon sit above it.
 */
final class SearchFanOverlay {
    interface Listener {
        /** The user tapped "Watch the reactions" or a card. */
        void onOpenTapped();

        /** The cards are gulped: the button is live (the reference's liveAt = OG + 560). */
        void onLive();

        /** Everything is gone. */
        void onDone();
    }

    /** From the results being shown to R. */
    private static final long LEAD_MS = 800;
    /** OG: when the cards go back in, unless the scrim is tapped first. */
    private static final float HOLD_UNTIL_MS = 4100;
    /** Card slots: x from the fan's centre, height of the centre above the button, rotation. */
    private static final float[][] SLOTS = {
            {-112, 209, -10}, {-56, 230, -5}, {0, 241, 0}, {56, 230, 5}, {112, 209, 10}};
    /** Which slot each fanTakes rank goes to: the first in the middle, then out. */
    private static final int[] SLOT_OF_RANK = {2, 1, 3, 0, 4};
    /** Drawing order: the outer cards first, the middle one on top. */
    private static final int[] DRAW_ORDER = {0, 4, 1, 3, 2};
    private static final float CARD_W = 92;
    private static final float CARD_H = 128;

    private final Activity mActivity;
    private final Pill mPill;
    private final SearchUgc mR;
    private final Listener mListener;
    private final Context mContext;

    private @Nullable FrameLayout mUnder;
    private @Nullable FrameLayout mTop;
    private @Nullable View mScrim;
    private @Nullable BeamView mBeam;
    private final List<Card> mCards = new ArrayList<>();
    private @Nullable LinearLayout mChip;
    private @Nullable TextView mChipCount;
    private @Nullable TextView mCta;
    private @Nullable View mHalo;
    private @Nullable View mGlow;
    private @Nullable View mBurst;
    private @Nullable ValueAnimator mClock;

    private float mR0;
    private float mCutAt = -1f;
    private float mNow;
    private boolean mLiveSent;
    private boolean mEnded;
    private float mBx;
    private float mBy;
    private float mFanX;

    SearchFanOverlay(Activity activity, Pill pill, SearchUgc r, Listener listener) {
        mActivity = activity;
        mContext = activity;
        mPill = pill;
        mR = r;
        mListener = listener;
    }

    /** Plays from now; {@code sinceShownMs}: how long the results have been on screen. */
    void start(long sinceShownMs) {
        mR0 = Math.max(0f, LEAD_MS - sinceShownMs);
        mUnder = Overlays.underLayer(mActivity, mPill.bar);
        mTop = Overlays.topLayer(mActivity);
        mUnder.post(() -> {
            if (mEnded || mUnder == null || !mUnder.isAttachedToWindow()) return;
            build();
            ValueAnimator clock = ValueAnimator.ofFloat(0f, 1f);
            clock.setDuration(60_000);
            clock.setInterpolator(null);
            clock.addUpdateListener(a -> frame(a.getCurrentPlayTime()));
            mClock = clock;
            clock.start();
        });
    }

    /** The scrim was tapped: everything goes back into the button now. */
    private void dismiss() {
        if (mCutAt < 0f) mCutAt = mNow;
    }

    /**
     * The results are opening (the button or "Watch the reactions" was tapped): the cards fly up
     * into the page as it opens from the button, the rest fades at once.
     */
    void cutForOpen() {
        if (mEnded) return;
        stopClock();
        mPill.setHomeAlpha(1f);
        mPill.setBob(1f);
        FrameLayout top = mTop;
        if (top != null && mUnder != null) {
            int[] under = new int[2];
            int[] above = new int[2];
            mUnder.getLocationInWindow(under);
            top.getLocationInWindow(above);
            float w = top.getWidth();
            float h = top.getHeight();
            int i = 0;
            for (Card card : mCards) {
                View v = card.view;
                if (v.getAlpha() <= 0.01f) continue;
                float x = v.getX() + under[0] - above[0];
                float y = v.getY() + under[1] - above[1];
                ((ViewGroup) v.getParent()).removeView(v);
                v.setX(x);
                v.setY(y);
                top.addView(v);
                float[] slot = SLOTS[card.slot];
                float targetCx = w / 2f + SearchStyle.dpf(mContext, slot[0]) * 1.5f;
                float targetCy = h * 0.28f;
                v.animate()
                        .x(targetCx - v.getWidth() / 2f)
                        .y(targetCy - v.getHeight() / 2f)
                        .scaleX(1.4f).scaleY(1.4f).rotation(0f).alpha(0f)
                        .setStartDelay(i++ * 30L)
                        .setDuration(SearchStyle.REVEAL_MS)
                        .setInterpolator(SearchStyle.EASE_OUT)
                        .start();
            }
        }
        fadeAndRemove(mUnder, 150);
        mUnder = null;
        if (mHalo != null) mHalo.setAlpha(0f);
        if (mGlow != null) mGlow.setAlpha(0f);
        if (mBurst != null) mBurst.setAlpha(0f);
        final FrameLayout topLayer = mTop;
        mTop = null;
        if (topLayer != null) {
            topLayer.postDelayed(() -> Overlays.remove(topLayer), SearchStyle.REVEAL_MS + 300);
        }
        end(false);
    }

    /** Gone at once, nothing more reported (leaving the search, a new state). */
    void cancel() {
        if (mEnded) return;
        stopClock();
        mPill.setHomeAlpha(1f);
        mPill.setBob(1f);
        Overlays.remove(mUnder);
        Overlays.remove(mTop);
        mUnder = null;
        mTop = null;
        mEnded = true;
    }

    private void end(boolean report) {
        if (mEnded) return;
        mEnded = true;
        if (report) mListener.onDone();
    }

    private void stopClock() {
        if (mClock != null) {
            mClock.removeAllUpdateListeners();
            mClock.cancel();
        }
        mClock = null;
    }

    private static void fadeAndRemove(@Nullable View layer, long ms) {
        if (layer == null) return;
        layer.animate().alpha(0f).setDuration(ms).setListener(new AnimatorListenerAdapter() {
            @Override
            public void onAnimationEnd(Animator animation) {
                if (layer.getParent() instanceof ViewGroup) {
                    ((ViewGroup) layer.getParent()).removeView(layer);
                }
            }
        }).start();
    }

    // ---------------------------------------------------------------------------------------------
    // Building
    // ---------------------------------------------------------------------------------------------

    private void build() {
        FrameLayout under = mUnder;
        FrameLayout top = mTop;
        if (under == null || top == null) return;
        int[] button = Overlays.centerIn(under, mPill.tile);
        mBx = button[0];
        mBy = button[1];
        // The fan, chip and pill centre between the screen's centre and the button's.
        mFanX = (under.getWidth() / 2f + mBx) / 2f;

        // Scrim: the lower screen, tappable while the fan is up.
        View scrim = new View(mContext);
        scrim.setBackground(new ScrimDrawable(Overlays.dark(mContext)));
        scrim.setAlpha(0f);
        scrim.setOnClickListener(v -> dismiss());
        scrim.setClickable(false);
        scrim.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        under.addView(scrim, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        mScrim = scrim;

        BeamView beam = new BeamView(mContext, mBx, mBy, mFanX);
        beam.setAlpha(0f);
        under.addView(beam, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        mBeam = beam;

        // The cards: up to five, ranked into the slots.
        List<Card> bySlot = new ArrayList<>();
        int n = Math.min(5, mR.fanTakes.size());
        for (int rank = 0; rank < n; rank++) {
            Card card = new Card(SLOT_OF_RANK[rank]);
            buildCard(mR.fanTakes.get(rank), card);
            card.view.setAlpha(0f);
            card.view.setOnClickListener(v -> mListener.onOpenTapped());
            bySlot.add(card);
        }
        for (int slot : DRAW_ORDER) {
            for (Card card : bySlot) {
                if (card.slot != slot) continue;
                under.addView(card.view, new FrameLayout.LayoutParams(
                        SearchStyle.dp(mContext, CARD_W), SearchStyle.dp(mContext, CARD_H)));
                mCards.add(card);
            }
        }

        mChip = buildChip();
        mChip.setAlpha(0f);
        under.addView(mChip, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, SearchStyle.dp(mContext, 38)));

        mCta = buildCta();
        mCta.setAlpha(0f);
        under.addView(mCta, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, SearchStyle.dp(mContext, 44)));

        // Round the icon, over the bar: the hold glow and the burst ring.
        int[] icon = Overlays.centerIn(top, mPill.tile);
        mHalo = new HaloView(mContext);
        place(top, mHalo, icon, 90, 90);
        mGlow = new View(mContext);
        GradientDrawable glow = SearchStyle.round(0x24C4F032, SearchStyle.dpf(mContext, 14));
        glow.setStroke(SearchStyle.dp(mContext, 2), SearchStyle.WASABI);
        mGlow.setBackground(glow);
        place(top, mGlow, icon, 46, 46);
        mBurst = new View(mContext);
        GradientDrawable burst = SearchStyle.round(0x00000000, SearchStyle.dpf(mContext, 14));
        burst.setStroke(Math.max(1, SearchStyle.dp(mContext, 1.5f)), 0xD9FFFFFF);
        mBurst.setBackground(burst);
        place(top, mBurst, icon, 44, 44);
        mHalo.setAlpha(0f);
        mGlow.setAlpha(0f);
        mBurst.setAlpha(0f);

        // Position what has a size now; frames move the rest.
        under.post(this::placeStatics);
    }

    private void place(FrameLayout layer, View view, int[] center, float wDp, float hDp) {
        int w = SearchStyle.dp(mContext, wDp);
        int h = SearchStyle.dp(mContext, hDp);
        layer.addView(view, new FrameLayout.LayoutParams(w, h));
        view.setX(center[0] - w / 2f);
        view.setY(center[1] - h / 2f);
        view.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    private void placeStatics() {
        if (mChip != null) {
            mChip.setX(mFanX - mChip.getWidth() / 2f);
            mChip.setY(mBy - SearchStyle.dpf(mContext, 365));
        }
        if (mCta != null) {
            mCta.setX(mFanX - mCta.getWidth() / 2f);
            mCta.setY(mBy - SearchStyle.dpf(mContext, 119));
        }
    }

    /** A 92 × 128 take card: media with author and caption over a fade, or a white text card. */
    private void buildCard(Comment take, Card card) {
        Context c = mContext;
        boolean media = take.hasVisualMedia();
        boolean video = take.hasVideoMedia();
        float ring = SearchStyle.dpf(c, 1.5f);
        float radius = SearchStyle.dpf(c, 11);

        FrameLayout outer = new FrameLayout(c);
        outer.setBackground(SearchStyle.round(0xD9FFFFFF, radius + ring));
        outer.setElevation(SearchStyle.dpf(c, 10));
        outer.setClipChildren(true);
        FrameLayout inner = new FrameLayout(c);
        inner.setBackgroundColor(media ? SearchStyle.INK : SearchStyle.WHITE);
        Overlays.clipRound(inner, radius);
        FrameLayout.LayoutParams innerParams = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
        int m = Math.round(ring);
        innerParams.setMargins(m, m, m, m);
        outer.addView(inner, innerParams);

        String handle = SearchUgc.handleOf(take);
        String caption = take.getContent() != null ? take.getContent().trim() : "";
        if (media) {
            ImageView still = new ImageView(c);
            still.setScaleType(ImageView.ScaleType.CENTER_CROP);
            inner.addView(still, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
            Overlays.loadStill(still, take);
            View fade = new View(c);
            fade.setBackground(new GradientDrawable(GradientDrawable.Orientation.TOP_BOTTOM,
                    new int[] {0x00000000, 0x00000000, 0xB3000000}));
            inner.addView(fade, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

            LinearLayout text = new LinearLayout(c);
            text.setOrientation(LinearLayout.VERTICAL);
            text.addView(authorRow(take, handle, 0xE6FFFFFF));
            if (!caption.isEmpty()) {
                TextView cap = new TextView(c);
                SearchStyle.type(cap, 500, 10.5f, 13f, 0f);
                cap.setTextColor(SearchStyle.WHITE);
                cap.setMaxLines(2);
                cap.setEllipsize(TextUtils.TruncateAt.END);
                cap.setText(caption);
                LinearLayout.LayoutParams capParams = new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                capParams.topMargin = SearchStyle.dp(c, 4);
                text.addView(cap, capParams);
            }
            FrameLayout.LayoutParams textParams = new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                    Gravity.BOTTOM);
            textParams.setMargins(SearchStyle.dp(c, 7), 0, SearchStyle.dp(c, 7),
                    SearchStyle.dp(c, 9));
            inner.addView(text, textParams);

            if (video) {
                FrameLayout play = new FrameLayout(c);
                GradientDrawable disc = new GradientDrawable();
                disc.setShape(GradientDrawable.OVAL);
                disc.setColor(0x66000000);
                play.setBackground(disc);
                ImageView glyph = new ImageView(c);
                glyph.setImageDrawable(
                        new SearchStyle.PlayTriangle(SearchStyle.dp(c, 9), SearchStyle.WHITE));
                glyph.setScaleType(ImageView.ScaleType.CENTER);
                play.addView(glyph, new FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
                FrameLayout.LayoutParams playParams = new FrameLayout.LayoutParams(
                        SearchStyle.dp(c, 20), SearchStyle.dp(c, 20), Gravity.TOP | Gravity.END);
                playParams.setMargins(0, SearchStyle.dp(c, 6), SearchStyle.dp(c, 6), 0);
                inner.addView(play, playParams);

                FrameLayout track = new FrameLayout(c);
                track.setBackground(SearchStyle.round(0x4DFFFFFF, SearchStyle.dpf(c, 1)));
                View fill = new View(c);
                fill.setBackgroundColor(SearchStyle.WHITE);
                fill.setPivotX(0f);
                fill.setScaleX(0f);
                track.addView(fill, new FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
                Overlays.clipRound(track, SearchStyle.dpf(c, 1));
                FrameLayout.LayoutParams trackParams = new FrameLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, SearchStyle.dp(c, 2), Gravity.BOTTOM);
                trackParams.setMargins(SearchStyle.dp(c, 7), 0, SearchStyle.dp(c, 7),
                        SearchStyle.dp(c, 4));
                inner.addView(track, trackParams);
                card.still = still;
                card.fill = fill;
            }
        } else {
            LinearLayout text = new LinearLayout(c);
            text.setOrientation(LinearLayout.VERTICAL);
            int pad = SearchStyle.dp(c, 9);
            text.setPadding(pad, pad, pad, pad);
            text.addView(authorRow(take, handle, 0xFF676767));
            TextView cap = new TextView(c);
            SearchStyle.type(cap, 600, 11f, 14.5f, 0f);
            cap.setTextColor(0xFF1A1B20);
            cap.setMaxLines(6);
            cap.setEllipsize(TextUtils.TruncateAt.END);
            cap.setText(caption);
            LinearLayout.LayoutParams capParams = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f);
            capParams.topMargin = SearchStyle.dp(c, 6);
            text.addView(cap, capParams);
            inner.addView(text, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }
        outer.setContentDescription(video
                        ? handle + (SearchUgc.durationOf(take) != null
                                ? ", " + SearchUgc.durationOf(take) : "")
                        : handle + ": " + caption);
        card.view = outer;
    }

    private LinearLayout authorRow(Comment take, String handle, int color) {
        Context c = mContext;
        LinearLayout row = new LinearLayout(c);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        View face = Overlays.face(c, SearchUgc.faceOf(take), 12, false);
        row.addView(face, new LinearLayout.LayoutParams(
                SearchStyle.dp(c, 12), SearchStyle.dp(c, 12)));
        TextView name = new TextView(c);
        SearchStyle.type(name, 500, 9.5f, 12f, 0f);
        name.setTextColor(color);
        name.setSingleLine(true);
        name.setEllipsize(TextUtils.TruncateAt.END);
        name.setText(handle);
        LinearLayout.LayoutParams nameParams = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        nameParams.setMarginStart(SearchStyle.dp(c, 4));
        row.addView(name, nameParams);
        return row;
    }

    /** 38 tall ink chip: three faces, the rolling count in wasabi, "people are talking...". */
    private LinearLayout buildChip() {
        Context c = mContext;
        LinearLayout chip = new LinearLayout(c);
        chip.setOrientation(LinearLayout.HORIZONTAL);
        chip.setGravity(Gravity.CENTER_VERTICAL);
        GradientDrawable bg = SearchStyle.round(SearchStyle.INK, SearchStyle.dpf(c, 19));
        bg.setStroke(Math.max(1, SearchStyle.dp(c, 1)), 0x4DC4F032);
        chip.setBackground(bg);
        chip.setElevation(SearchStyle.dpf(c, 8));
        // The faces' 2dp ink rings sit outside their 22dp; 8dp of padding to the first face.
        chip.setPaddingRelative(SearchStyle.dp(c, 6), 0, SearchStyle.dp(c, 16), 0);
        chip.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);

        List<String> faces = new ArrayList<>();
        for (SearchUgc.Avatar avatar : mR.buttonAvatars) {
            if (faces.size() == 3) break;
            faces.add(avatar.face());
        }
        for (Comment take : mR.fanTakes) {
            if (faces.size() == 3) break;
            String face = SearchUgc.faceOf(take);
            if (!faces.contains(face)) faces.add(face);
        }
        for (int i = 0; i < faces.size(); i++) {
            FrameLayout ringed = new FrameLayout(c);
            GradientDrawable ink = new GradientDrawable();
            ink.setShape(GradientDrawable.OVAL);
            ink.setColor(SearchStyle.INK);
            ringed.setBackground(ink);
            View face = Overlays.face(c, faces.get(i), 22, false);
            FrameLayout.LayoutParams faceParams = new FrameLayout.LayoutParams(
                    SearchStyle.dp(c, 22), SearchStyle.dp(c, 22), Gravity.CENTER);
            ringed.addView(face, faceParams);
            LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                    SearchStyle.dp(c, 26), SearchStyle.dp(c, 26));
            if (i > 0) params.setMarginStart(-SearchStyle.dp(c, 10));
            chip.addView(ringed, params);
        }

        TextView count = new TextView(c);
        SearchStyle.type(count, 700, 14f, 18f, 0f);
        count.setFontFeatureSettings("tnum");
        count.setTextColor(SearchStyle.WASABI);
        count.setMinWidth(SearchStyle.dp(c, 40));
        count.setSingleLine(true);
        count.setText(SearchStyle.count(0));
        LinearLayout.LayoutParams countParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        countParams.setMarginStart(SearchStyle.dp(c, faces.isEmpty() ? 10 : 8));
        chip.addView(count, countParams);
        mChipCount = count;

        TextView label = new TextView(c);
        SearchStyle.type(label, 500, 13.5f, 18f, 0f);
        label.setTextColor(SearchStyle.WARM_WHITE);
        label.setSingleLine(true);
        label.setText(R.string.browser_express_search_talking);
        LinearLayout.LayoutParams labelParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        labelParams.setMarginStart(SearchStyle.dp(c, 6));
        chip.addView(label, labelParams);
        return chip;
    }

    /** "Watch the reactions": 44 tall wasabi pill with the play triangle. */
    private TextView buildCta() {
        Context c = mContext;
        TextView cta = new TextView(c);
        SearchStyle.type(cta, 600, 15f, 0f, 0f);
        cta.setTextColor(SearchStyle.INK);
        cta.setSingleLine(true);
        cta.setGravity(Gravity.CENTER_VERTICAL);
        cta.setText(R.string.browser_express_search_watch_reactions);
        cta.setBackground(SearchStyle.round(SearchStyle.WASABI, SearchStyle.dpf(c, 22)));
        cta.setElevation(SearchStyle.dpf(c, 8));
        cta.setPaddingRelative(SearchStyle.dp(c, 16), 0, SearchStyle.dp(c, 20), 0);
        cta.setCompoundDrawablesRelativeWithIntrinsicBounds(
                new SearchStyle.PlayTriangle(SearchStyle.dp(c, 15), SearchStyle.INK), null, null,
                null);
        cta.setCompoundDrawablePadding(SearchStyle.dp(c, 8));
        cta.setOnClickListener(v -> mListener.onOpenTapped());
        cta.setClickable(false);
        return cta;
    }

    // ---------------------------------------------------------------------------------------------
    // Frames
    // ---------------------------------------------------------------------------------------------

    private void frame(float now) {
        if (mEnded) return;
        mNow = now;
        float r = mR0;
        float og = mCutAt >= 0f ? Math.min(mCutAt, r + HOLD_UNTIL_MS) : r + HOLD_UNTIL_MS;
        float dp = SearchStyle.dpf(mContext, 1);

        // The fan out, the float, the spiral back.
        for (Card card : mCards) {
            int i = card.slot;
            float[] slot = SLOTS[i];
            float st = r + 950 + (4 - i) * 45;
            float pr = Overlays.r(now, st, st + 600);
            View v = card.view;
            if (pr <= 0f) {
                v.setAlpha(0f);
                continue;
            }
            float b0 = og + i * 45;
            float po = Overlays.io(Overlays.r(now, b0, b0 + 450));
            float k = Overlays.ob(pr) * (1f - po);
            float fl = 5f * dp * (float) Math.sin(now / 520f + i * 1.3f) * (1f - po);
            float tx = mFanX + slot[0] * dp;
            float ty = mBy - slot[1] * dp;
            float cx = mBx + (tx - mBx) * k;
            float cy = mBy + (ty - mBy) * k + fl;
            float base = i == 2 ? 1.1f : 1f;
            float sc = .12f + (base - .12f) * k;
            float rot = slot[2] * k + (i - 2) * 30f * (po + (1f - Overlays.eo(pr)));
            v.setX(cx - v.getWidth() / 2f);
            v.setY(cy - v.getHeight() / 2f);
            v.setScaleX(sc);
            v.setScaleY(sc);
            v.setRotation(rot);
            v.setAlpha(Overlays.cl(pr * 4f) * (1f - Overlays.r(now, b0 + 300, b0 + 450)));
            v.setClickable(now < og);
            if (card.still != null && card.fill != null) {
                // A video's still: Ken Burns (2.6 s each way); its progress bar fills in 3.6 s.
                View still = card.still;
                float ken = (1f - (float) Math.cos(Math.PI * (now - st) / 2600f)) / 2f;
                still.setScaleX(1f + .16f * ken);
                still.setScaleY(1f + .16f * ken);
                still.setTranslationX(-.04f * still.getWidth() * ken);
                still.setTranslationY(-.03f * still.getHeight() * ken);
                card.fill.setScaleX(Overlays.cl((now - st) / 3600f));
            }
        }

        float hold = Overlays.eo(Overlays.r(now, r + 1050, r + 1400))
                * (1f - Overlays.io(Overlays.r(now, og, og + 350)));
        if (mBeam != null) mBeam.setAlpha(hold);
        if (mHalo != null) mHalo.setAlpha(hold);
        if (mGlow != null) mGlow.setAlpha(hold);
        mPill.setHomeAlpha(1f - .55f * hold);

        if (mScrim != null) {
            mScrim.setAlpha(Overlays.eo(Overlays.r(now, r + 700, r + 1100))
                    * (1f - Overlays.io(Overlays.r(now, og, og + 400))));
            mScrim.setClickable(now > r + 900 && now < og);
        }

        if (mChip != null) {
            float ci = Overlays.eo(Overlays.r(now, r + 1150, r + 1500));
            mChip.setAlpha(ci * (1f - Overlays.io(Overlays.r(now, og, og + 250))));
            mChip.setTranslationY(8f * dp * (1f - ci));
            if (mChipCount != null) {
                mChipCount.setText(SearchStyle.count(Math.round(
                        mR.total * Overlays.eo(Overlays.r(now, r + 1600, r + 2500)))));
            }
            if (mChip.getWidth() > 0) mChip.setX(mFanX - mChip.getWidth() / 2f);
        }

        if (mCta != null) {
            float ct = Overlays.eo(Overlays.r(now, r + 1300, r + 1650));
            mCta.setAlpha(ct * (1f - Overlays.io(Overlays.r(now, og + 200, og + 450))));
            mCta.setTranslationY(10f * dp * (1f - ct));
            mCta.setClickable(now > r + 1300 && now < og + 200);
            if (mCta.getWidth() > 0) mCta.setX(mFanX - mCta.getWidth() / 2f);
        }

        // The button: squash-and-pop at R+720, the gulp at OG+380, a burst ring with each.
        float g1 = r + 720;
        float g2 = og + 380;
        if (now > g2 && now < g2 + 520) {
            mPill.setBob(gulpAt(now, g2));
        } else if (now > g1 && now < g1 + 520) {
            mPill.setBob(gulpAt(now, g1));
        } else if (now < g2 + 900) {
            mPill.setBob(1f);
        }
        float bu1 = Overlays.r(now, r + 900, r + 1440);
        float bu2 = Overlays.r(now, og + 560, og + 1100);
        float bb = bu1 > 0f && bu1 < 1f ? bu1 : bu2;
        if (mBurst != null) {
            mBurst.setAlpha(bb > 0f && bb < 1f ? 1f - bb : 0f);
            mBurst.setScaleX(1f + .35f * Overlays.eo(bb));
            mBurst.setScaleY(1f + .35f * Overlays.eo(bb));
        }

        if (!mLiveSent && now >= og + 560) {
            mLiveSent = true;
            mListener.onLive();
        }
        if (now >= og + 1100) {
            stopClock();
            mPill.setHomeAlpha(1f);
            Overlays.remove(mUnder);
            Overlays.remove(mTop);
            mUnder = null;
            mTop = null;
            end(true);
        }
    }

    private static float gulpAt(float now, float g0) {
        return now < g0 + 180 ? 1f - .15f * Overlays.r(now, g0, g0 + 180)
                              : .85f + .15f * Overlays.ob(Overlays.r(now, g0 + 180, g0 + 520));
    }

    private static final class Card {
        final int slot;
        FrameLayout view;
        /** A video card's still and progress fill; null for photos and text. */
        @Nullable View still;
        @Nullable View fill;

        Card(int slot) {
            this.slot = slot;
        }
    }

    /** The lower-screen scrim: clear to 22%, then darker towards the bottom. */
    private static final class ScrimDrawable extends android.graphics.drawable.Drawable {
        private final Paint mPaint = new Paint();
        private final boolean mDark;

        ScrimDrawable(boolean dark) {
            mDark = dark;
        }

        @Override
        protected void onBoundsChange(android.graphics.Rect bounds) {
            int mid = mDark ? 0x99000000 : 0x80080A0E;
            int end = mDark ? 0xC7000000 : 0xAD080A0E;
            int clear = mDark ? 0x00000000 : 0x00080A0E;
            mPaint.setShader(new LinearGradient(0, bounds.top, 0, bounds.bottom,
                    new int[] {clear, clear, mid, end}, new float[] {0f, .22f, .62f, 1f},
                    Shader.TileMode.CLAMP));
        }

        @Override
        public void draw(Canvas canvas) {
            canvas.drawRect(getBounds(), mPaint);
        }

        @Override
        public void setAlpha(int alpha) {
            mPaint.setAlpha(alpha);
        }

        @Override
        public void setColorFilter(@Nullable android.graphics.ColorFilter filter) {
            mPaint.setColorFilter(filter);
        }

        @Override
        public int getOpacity() {
            return android.graphics.PixelFormat.TRANSLUCENT;
        }
    }

    /**
     * The glow round the held icon: clear inside the 46dp square's reach, wasabi at its edge
     * fading out over 22dp (the reference's box-shadow, which never covers the icon).
     */
    private static final class HaloView extends View {
        private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);

        HaloView(Context context) {
            super(context);
        }

        @Override
        protected void onSizeChanged(int w, int h, int oldw, int oldh) {
            float radius = Math.min(w, h) / 2f;
            float edge = SearchStyle.dpf(getContext(), 23) / Math.max(1f, radius);
            mPaint.setShader(new RadialGradient(w / 2f, h / 2f, Math.max(1f, radius),
                    new int[] {0x00C4F032, 0x00C4F032, 0xA6C4F032, 0x00C4F032},
                    new float[] {0f, Math.max(0f, edge - .02f), Math.min(1f, edge), 1f},
                    Shader.TileMode.CLAMP));
        }

        @Override
        protected void onDraw(Canvas canvas) {
            canvas.drawCircle(getWidth() / 2f, getHeight() / 2f, Math.min(getWidth(), getHeight()) / 2f,
                    mPaint);
        }
    }

    /** The soft wasabi beam from the button up to the fan, and the glow at its foot. */
    private static final class BeamView extends View {
        private final Paint mBeam = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mGlow = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path mPath = new Path();
        private final float mBx;
        private final float mBy;
        private final float mFanX;

        BeamView(Context context, float bx, float by, float fanX) {
            super(context);
            mBx = bx;
            mBy = by;
            mFanX = fanX;
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                float blur = SearchStyle.dpf(context, 5);
                setRenderEffect(RenderEffect.createBlurEffect(blur, blur, Shader.TileMode.DECAL));
            }
            float dp = SearchStyle.dpf(context, 1);
            float top = mBy - 197 * dp;
            float foot = mBy - 17 * dp;
            mPath.moveTo(mFanX - 160 * dp, top);
            mPath.lineTo(mFanX + 160 * dp, top);
            mPath.lineTo(mBx + 14 * dp, foot);
            mPath.lineTo(mBx - 14 * dp, foot);
            mPath.close();
            mBeam.setShader(new LinearGradient(0, top, 0, foot,
                    new int[] {0x00C4F032, 0x29C4F032, 0x8CC4F032}, new float[] {0f, .55f, 1f},
                    Shader.TileMode.CLAMP));
            mGlow.setShader(new RadialGradient(mBx, foot, 46 * dp,
                    new int[] {0xB3C4F032, 0x00C4F032}, null, Shader.TileMode.CLAMP));
        }

        @Override
        protected void onDraw(Canvas canvas) {
            canvas.drawPath(mPath, mBeam);
            float dp = SearchStyle.dpf(getContext(), 1);
            float foot = mBy - 17 * dp;
            canvas.save();
            canvas.scale(1f, 22f / 46f, mBx, foot);
            canvas.drawCircle(mBx, foot, 46 * dp, mGlow);
            canvas.restore();
        }
    }
}
