/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.TimeAnimator;
import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.LinearGradient;
import android.graphics.Matrix;
import android.graphics.Outline;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.PorterDuff;
import android.graphics.PorterDuffXfermode;
import android.graphics.RadialGradient;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.text.Layout;
import android.text.SpannableString;
import android.text.Spanned;
import android.text.StaticLayout;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.animation.Interpolator;
import android.view.animation.PathInterpolator;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.Nullable;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.app.BraveActivity;
import org.chromium.chrome.browser.app.helpers.ProfileAvatar;

import java.util.ArrayList;
import java.util.List;

/**
 * The hero of cases 3 (spec/05, "Nothing exact yet") and 4 (spec/06, "0 UGC results"): one ink
 * card inviting the user to start the conversation on their search. The whole card, and its
 * "Start conversation" pill, open the composer (SearchConversation, spec/07).
 *
 * <p>Case 3 tints the card's glow from the partial matches' {@code topTint}, scans the title once,
 * underlines the matched words and lets curious emojis rise in bursts. Case 4 is neutral grey,
 * with an empty speech bubble holding a blinking cursor, a peeking ghost, the "0" bumping and one
 * pill bump.
 *
 * <p>Every timed part runs off one clock started by {@link #arrive}, as the reference does: values
 * are worked out from the time since arrival on each frame. With reduced motion the card
 * crossfades in at its final state and nothing loops.
 */
public final class NoMatchHero implements SearchResultsPage.Case {
    // Card (05/06 · Hero card).
    private static final float CARD_TALL_DP = 160f;
    private static final float CARD_SHORT_DP = 136f;
    private static final float CARD_RADIUS_DP = 20f;
    private static final float TITLE_RIGHT_INSET_DP = 96f;

    // Case 4's neutral glow; case 3 takes topTint at 100% and 60%.
    private static final int NONE_GLOW_INNER = 0xD95C6870; // rgba(92,104,112,.85)
    private static final int NONE_GLOW_MID = 0x733E484E; // rgba(62,72,78,.45)

    /** Case 3's curious emojis: {emoji, size dp, right dp, dx dp, delay ms}. */
    private static final Object[][] BURSTS = {
        {"🤔", 24f, 0f, -12f, 1200L},
        {"👀", 22f, 96f, 14f, 1800L},
        {"🧐", 22f, 48f, -6f, 2400L},
        {"🤷", 22f, 70f, 10f, 3000L},
    };
    private static final long BURST_CYCLE_MS = 7000;

    /** After this the one-shot arrival is over; only the loops still move. */
    private static final long ARRIVAL_MS = 1700;

    private static final Interpolator BURST_EASE = new PathInterpolator(0.25f, 0.7f, 0.35f, 1f);
    private static final Interpolator CSS_EASE = new PathInterpolator(0.25f, 0.1f, 0.25f, 1f);
    private static final Interpolator CSS_EASE_IN_OUT = new PathInterpolator(0.42f, 0f, 0.58f, 1f);

    private final SearchResultsPage mPage;
    private final boolean mPartial;
    private final Context mContext;

    private final FrameLayout mRoot;
    private final CardLayout mCard;
    private final LinearLayout mEyebrow;
    private final ImageView mGlyph;
    private final TextView mTitle;
    private final TextView mPill;
    private final List<SearchStyle.UnderlineSpan> mUnderlines = new ArrayList<>();

    // Case 3.
    private @Nullable ScanBand mScan;
    private final List<TextView> mBursts = new ArrayList<>();

    // Case 4.
    private @Nullable TextView mZero;
    private @Nullable View mBubble;
    private @Nullable View mCursor;
    private @Nullable TextView mGhost;
    private @Nullable PillHalo mHalo;

    private @Nullable TimeAnimator mClock;

    /** The hero for {@code result}: case 3 when it is {@code partial}, else case 4. */
    public static SearchResultsPage.Case create(SearchResultsPage page, SearchUgc result) {
        return new NoMatchHero(page, result);
    }

    private NoMatchHero(SearchResultsPage page, SearchUgc result) {
        mPage = page;
        mPartial = SearchUgc.PARTIAL.equals(result.searchCase);
        mContext = page.getContext();
        Context context = mContext;
        String query = page.query();

        // Ink container: padding 14 12 44; the sheet overlaps the bottom 24 of it.
        mRoot = new FrameLayout(context);
        mRoot.setBackgroundColor(SearchStyle.INK);
        mRoot.setPadding(dp(12), dp(14), dp(12), dp(44));

        mCard = new CardLayout(context);
        int glowInner = mPartial ? SearchStyle.withAlpha(result.topTint, 1f) : NONE_GLOW_INNER;
        int glowMid = mPartial ? SearchStyle.withAlpha(result.topTint, 0.6f) : NONE_GLOW_MID;
        mCard.setBackground(new CoverDrawable(dpf(CARD_RADIUS_DP), dpf(0.5f), glowInner, glowMid));
        mCard.setClipToOutline(true);
        mCard.setForeground(new RippleDrawable(ColorStateList.valueOf(0x24FFFFFF), null,
                SearchStyle.round(SearchStyle.WHITE, dpf(CARD_RADIUS_DP))));
        mRoot.addView(mCard, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT));

        // Case 3: the emojis rise in the right ~40% of the card, clear of the title. Container
        // right 22, bottom 58; each emoji's own right offset within it.
        if (mPartial) {
            for (Object[] burst : BURSTS) {
                TextView emoji = new TextView(context);
                float size = (float) burst[1];
                emoji.setText((String) burst[0]);
                SearchStyle.type(emoji, 400, size, size, 0f);
                emoji.setShadowLayer(dpf(4f), 0f, dpf(2f), 0x4D000000);
                emoji.setAlpha(0f);
                emoji.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
                FrameLayout.LayoutParams params = new FrameLayout.LayoutParams(
                        FrameLayout.LayoutParams.WRAP_CONTENT,
                        FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM | Gravity.END);
                params.setMarginEnd(dp(22f + (float) burst[2]));
                params.bottomMargin = dp(58);
                mCard.addView(emoji, params);
                mBursts.add(emoji);
            }
        } else {
            addBubble(context);
        }

        // Eyebrow at (16, 14): the grey glyph and the label.
        mEyebrow = new LinearLayout(context);
        mEyebrow.setOrientation(LinearLayout.HORIZONTAL);
        mEyebrow.setGravity(Gravity.CENTER_VERTICAL);
        mEyebrow.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
        mGlyph = new ImageView(context);
        mGlyph.setImageDrawable(new SearchGlyph(dp(12), SearchStyle.GREY_EYEBROW, 3f));
        mEyebrow.addView(mGlyph, new LinearLayout.LayoutParams(dp(12), dp(12)));
        String eyebrowText;
        if (mPartial) {
            eyebrowText = context.getString(R.string.browser_express_search_nothing_exact);
            TextView label = eyebrowLabel(context, eyebrowText);
            mEyebrow.addView(label, gapParams());
        } else {
            eyebrowText = "0 " + context.getString(R.string.browser_express_search_zero_label);
            mZero = eyebrowLabel(context, "0");
            mZero.setFontFeatureSettings("tnum");
            mEyebrow.addView(mZero, gapParams());
            TextView label = eyebrowLabel(context,
                    " " + context.getString(R.string.browser_express_search_zero_label));
            mEyebrow.addView(label, new LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT));
        }
        FrameLayout.LayoutParams eyebrowParams = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT);
        eyebrowParams.leftMargin = dp(16);
        eyebrowParams.topMargin = dp(14);
        mCard.addView(mEyebrow, eyebrowParams);

        // Title at (16, 36), right inset 96: the quoted search, two lines at most.
        mTitle = new TextView(context);
        SearchStyle.heroTitle(mTitle, true);
        mTitle.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        String quoted = SearchStyle.quoted(query);
        if (mPartial) {
            SpannableString title = new SpannableString(quoted);
            for (int[] span : page.queryMatches()) {
                // The spans are in the bare search; the title opens with a quote.
                int start = span[0] + 1;
                int end = Math.min(span[1] + 1, quoted.length() - 1);
                if (start < 1 || start >= end) continue;
                SearchStyle.UnderlineSpan underline = new SearchStyle.UnderlineSpan(context);
                underline.setProgress(0f);
                title.setSpan(underline, start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
                mUnderlines.add(underline);
            }
            mTitle.setText(title);
        } else {
            mTitle.setText(quoted);
        }
        FrameLayout.LayoutParams titleParams = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT);
        titleParams.leftMargin = dp(16);
        titleParams.rightMargin = dp(TITLE_RIGHT_INSET_DP);
        titleParams.topMargin = dp(36);
        mCard.addView(mTitle, titleParams);
        mCard.setTitle(mTitle, !mPartial);

        // Case 3: a soft wasabi band scans once across the title (left 0, top 30, 150 × 64).
        if (mPartial) {
            mScan = new ScanBand(context);
            FrameLayout.LayoutParams scanParams =
                    new FrameLayout.LayoutParams(dp(150), dp(64));
            scanParams.topMargin = dp(30);
            mCard.addView(mScan, scanParams);
        }

        // Bottom row (left 16, bottom 14): the user's avatar, "Be the first", the pill.
        LinearLayout row = new LinearLayout(context);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setClipChildren(false);
        row.setClipToPadding(false);
        row.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
        ImageView avatar = new ImageView(context);
        // 28 with the 1.5 white ring around it.
        GradientDrawable ring = new GradientDrawable();
        ring.setShape(GradientDrawable.OVAL);
        ring.setColor(0xE6FFFFFF);
        avatar.setBackground(ring);
        int ringWidth = Math.round(dpf(1.5f));
        avatar.setPadding(ringWidth, ringWidth, ringWidth, ringWidth);
        avatar.setScaleType(ImageView.ScaleType.CENTER_CROP);
        ProfileAvatar.loadSelf(avatar, accessToken());
        int avatarSize = dp(28) + 2 * ringWidth;
        row.addView(avatar, new LinearLayout.LayoutParams(avatarSize, avatarSize));
        TextView beFirst = new TextView(context);
        SearchStyle.type(beFirst, 600, 13f, 16f, 0f);
        beFirst.setTextColor(SearchStyle.WARM_WHITE);
        beFirst.setSingleLine(true);
        beFirst.setEllipsize(TextUtils.TruncateAt.END);
        beFirst.setText(R.string.browser_express_search_be_the_first);
        LinearLayout.LayoutParams beFirstParams =
                new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        beFirstParams.setMarginStart(dp(10));
        beFirstParams.setMarginEnd(dp(10));
        row.addView(beFirst, beFirstParams);
        mPill = new TextView(context);
        SearchStyle.pill(mPill, false);
        mPill.setText(R.string.browser_express_search_start_conversation);
        if (!mPartial) {
            // Case 4's one bump draws its ring and glow around the pill.
            mHalo = new PillHalo(dpf(18f));
            mPill.setBackground(mHalo);
        }
        row.addView(mPill, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, dp(36)));
        FrameLayout.LayoutParams rowParams = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM);
        rowParams.leftMargin = dp(16);
        rowParams.rightMargin = dp(16);
        rowParams.bottomMargin = dp(14);
        mCard.addView(row, rowParams);

        // The whole card is the one button (the pill is part of it): Start conversation.
        mCard.setClickable(true);
        mCard.setFocusable(true);
        mCard.setContentDescription(eyebrowText + ". " + quoted + ". "
                + context.getString(R.string.browser_express_search_start_description, quoted));
        mCard.setOnClickListener(v -> {
            if (!mPage.isClosing()) SearchConversation.open(mPage);
        });

        // Hidden until the page has opened and arrive() runs.
        mCard.setAlpha(0f);
    }

    /** Case 4's empty speech bubble (cursor inside) and the ghost peeking from behind it. */
    private void addBubble(Context context) {
        // The ghost goes first: the bubble covers all but its head.
        mGhost = new TextView(context);
        mGhost.setText("👻");
        SearchStyle.type(mGhost, 400, 22f, 22f, 0f);
        mGhost.setAlpha(0f);
        mGhost.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        FrameLayout.LayoutParams ghostParams = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.TOP | Gravity.END);
        ghostParams.setMarginEnd(dp(24));
        ghostParams.topMargin = dp(6);
        mCard.addView(mGhost, ghostParams);

        FrameLayout bubble = new FrameLayout(context);
        bubble.setBackground(new BubbleDrawable(context));
        bubble.setClipChildren(false);
        bubble.setAlpha(0f);
        bubble.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
        View cursor = new View(context);
        cursor.setBackground(SearchStyle.round(SearchStyle.WASABI, dpf(1.5f)));
        FrameLayout.LayoutParams cursorParams = new FrameLayout.LayoutParams(dp(3), dp(24));
        cursorParams.leftMargin = dp(20);
        cursorParams.topMargin = dp(15);
        bubble.addView(cursor, cursorParams);
        FrameLayout.LayoutParams bubbleParams = new FrameLayout.LayoutParams(dp(80), dp(54),
                Gravity.TOP | Gravity.END);
        bubbleParams.setMarginEnd(dp(16));
        bubbleParams.topMargin = dp(18);
        mCard.setClipChildren(false);
        mCard.addView(bubble, bubbleParams);
        mBubble = bubble;
        mCursor = cursor;
    }

    private TextView eyebrowLabel(Context context, String text) {
        TextView label = new TextView(context);
        SearchStyle.eyebrow(label, SearchStyle.GREY_EYEBROW);
        label.setText(text);
        return label;
    }

    private LinearLayout.LayoutParams gapParams() {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        params.setMarginStart(dp(6));
        return params;
    }

    // -------------------------------------------------------------------------------------------
    // SearchResultsPage.Case
    // -------------------------------------------------------------------------------------------

    @Override
    public View view() {
        return mRoot;
    }

    @Override
    public void arrive() {
        stopClock();
        if (!SearchStyle.motion()) {
            // Reduced motion: everything at its final state, crossfaded; nothing loops.
            tick(ARRIVAL_MS, false);
            if (mScan != null) mScan.setOpacity(0f);
            mCard.setAlpha(0f);
            mCard.animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS).start();
            for (TextView emoji : mBursts) emoji.setAlpha(0f);
            if (mCursor != null) mCursor.setVisibility(View.VISIBLE);
            if (mGhost != null) {
                mGhost.setAlpha(0.88f);
                mGhost.setTranslationY(0f);
                mGhost.setRotation(0f);
            }
            mPage.sheetArrive(0);
            return;
        }
        tick(0, true);
        mClock = new TimeAnimator();
        mClock.setTimeListener((animation, totalTime, deltaTime) -> tick(totalTime, true));
        mClock.start();
        // Posts rise together, staggered 110, 520 ease-out over 36 (05 · Arrival 4).
        mPage.sheetArrive(520);
    }

    @Override
    public void release() {
        stopClock();
    }

    private void stopClock() {
        if (mClock != null) {
            mClock.cancel();
            mClock = null;
        }
    }

    /** Everything timed, at {@code el} ms since arrival; {@code loops}: the endless parts too. */
    private void tick(long el, boolean loops) {
        if (el <= ARRIVAL_MS + 100) {
            // 1. The card fades in (60–300) and rises 14 (60–440).
            mCard.setAlpha(clamp((el - 60) / 240f));
            mCard.setTranslationY((1f - easeOut((el - 60) / 380f)) * dpf(14));
            mEyebrow.setAlpha(clamp(el / 220f));
            // 2. The glyph shakes ±22°, decaying (260–820).
            float shake = clamp((el - 260) / 560f);
            mGlyph.setRotation(
                    (float) (-22 * Math.sin(Math.PI * 2 * shake) * (1 - shake)));
            if (mPartial) {
                // The band scans across the title while the glyph shakes.
                if (mScan != null) {
                    mScan.setTranslationX(dpf(-120f + 360f * shake));
                    mScan.setOpacity((float) Math.sin(Math.PI * shake));
                }
                // 3. Matched words get their underline (300 ms fade, from 800).
                float lit = clamp((el - 800) / 300f);
                for (SearchStyle.UnderlineSpan underline : mUnderlines) underline.setProgress(lit);
                if (!mUnderlines.isEmpty()) mTitle.invalidate();
            } else {
                // The "0" bumps 1 → 1.35 → 1 (420–740).
                if (mZero != null) {
                    float bump = 1f + 0.35f * (float) Math.sin(Math.PI * clamp((el - 420) / 320f));
                    mZero.setScaleX(bump);
                    mZero.setScaleY(bump);
                }
                // The bubble enters at 0.9 s: fade, rise 6, .92 → 1, 500 ms ease-out.
                if (mBubble != null) {
                    float in = SearchStyle.EASE_OUT.getInterpolation(clamp((el - 900) / 500f));
                    mBubble.setAlpha(in);
                    mBubble.setTranslationY((1f - in) * dpf(6));
                    mBubble.setScaleX(0.92f + 0.08f * in);
                    mBubble.setScaleY(0.92f + 0.08f * in);
                }
                // One pill bump at ~1 s: a ring 0 → 10 and a glow fading over 700 ms.
                if (mHalo != null) {
                    float p = clamp((el - 900) / 700f);
                    float b = (float) Math.sin(Math.PI * clamp((el - 900) / 260f));
                    float scale = 1f + 0.06f * b;
                    mPill.setScaleX(scale);
                    mPill.setScaleY(scale);
                    boolean on = el >= 900;
                    mHalo.set(dpf(10f * easeOut(p)), on ? 0.4f * (1f - p) : 0f,
                            dpf(18f * (1f - p)), on ? 0.35f * (1f - p) : 0f);
                }
            }
        }
        if (!loops) return;
        if (mPartial) {
            for (int i = 0; i < mBursts.size(); i++) burst(mBursts.get(i), BURSTS[i], el);
        } else {
            // The cursor blinks forever, slowly: 1.6 s, shown ~70% of it (from 1.4 s).
            if (mCursor != null) {
                boolean shown = el < 1400 || (el - 1400) % 1600 < 1120;
                mCursor.setVisibility(shown ? View.VISIBLE : View.INVISIBLE);
            }
            // The ghost fades in from 1.6 s (1 s, to .88) and bobs on a 4.5 s loop.
            if (mGhost != null && el >= 1600) {
                mGhost.setAlpha(0.88f * CSS_EASE.getInterpolation(clamp((el - 1600) / 1000f)));
                float f = ((el - 1600) % 4500) / 4500f;
                float toward; // 0 at rest (down 4, +6°), 1 up (−3, −4°).
                if (f < 0.45f) {
                    toward = CSS_EASE_IN_OUT.getInterpolation(f / 0.45f);
                } else if (f < 0.60f) {
                    toward = 1f;
                } else {
                    toward = 1f - CSS_EASE_IN_OUT.getInterpolation((f - 0.60f) / 0.40f);
                }
                mGhost.setTranslationY(dpf(4f - 7f * toward));
                mGhost.setRotation(6f - 10f * toward);
            }
        }
    }

    /**
     * One emoji of case 3's bursts: on a 7 s cycle after its delay it appears (.7 scale), rises
     * 58 with a sideways drift and fades out by 30% of the cycle, then rests.
     */
    private void burst(TextView emoji, Object[] spec, long el) {
        long local = el - (long) spec[4];
        if (local < 0) {
            emoji.setAlpha(0f);
            return;
        }
        float f = (local % BURST_CYCLE_MS) / (float) BURST_CYCLE_MS;
        if (f >= 0.30f) {
            if (emoji.getAlpha() != 0f) emoji.setAlpha(0f);
            return;
        }
        float move = BURST_EASE.getInterpolation(f / 0.30f);
        emoji.setTranslationX(dpf((float) spec[3] * move));
        emoji.setTranslationY(-dpf(58f) * move);
        float scale = 0.7f + 0.3f * move;
        emoji.setScaleX(scale);
        emoji.setScaleY(scale);
        float alpha;
        if (f < 0.04f) {
            alpha = BURST_EASE.getInterpolation(f / 0.04f);
        } else if (f < 0.24f) {
            alpha = 1f - 0.15f * BURST_EASE.getInterpolation((f - 0.04f) / 0.20f);
        } else {
            alpha = 0.85f * (1f - BURST_EASE.getInterpolation((f - 0.24f) / 0.06f));
        }
        emoji.setAlpha(alpha);
    }

    // -------------------------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------------------------

    private static float clamp(float x) {
        return Math.max(0f, Math.min(1f, x));
    }

    /** The reference's ease-out: 1 − (1 − x)³. */
    private static float easeOut(float x) {
        float c = 1f - clamp(x);
        return 1f - c * c * c;
    }

    private int dp(float value) {
        return SearchStyle.dp(mContext, value);
    }

    private float dpf(float value) {
        return SearchStyle.dpf(mContext, value);
    }

    private static @Nullable String accessToken() {
        try {
            return BraveActivity.getBraveActivity().getAccessToken();
        } catch (BraveActivity.BraveActivityNotFoundException e) {
            return null;
        }
    }

    /**
     * The card: 160 tall for case 3. Case 4 is 136 for a one-line title and 160 when it wraps,
     * measured against the title's real width rather than guessed from its length.
     */
    private static final class CardLayout extends FrameLayout {
        private @Nullable TextView mTitle;
        private boolean mFitsTitle;

        CardLayout(Context context) {
            super(context);
        }

        void setTitle(TextView title, boolean fitsTitle) {
            mTitle = title;
            mFitsTitle = fitsTitle;
            requestLayout();
        }

        @Override
        protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
            Context context = getContext();
            float heightDp = CARD_TALL_DP;
            int width = MeasureSpec.getSize(widthMeasureSpec);
            if (mFitsTitle && mTitle != null && width > 0) {
                int titleWidth = width - SearchStyle.dp(context, 16)
                        - SearchStyle.dp(context, TITLE_RIGHT_INSET_DP);
                CharSequence text = mTitle.getText();
                if (titleWidth > 0 && text != null) {
                    StaticLayout layout = StaticLayout.Builder
                            .obtain(text, 0, text.length(), mTitle.getPaint(), titleWidth)
                            .setBreakStrategy(Layout.BREAK_STRATEGY_BALANCED)
                            .setIncludePad(false)
                            .build();
                    heightDp = layout.getLineCount() > 1 ? CARD_TALL_DP : CARD_SHORT_DP;
                }
            }
            super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(
                    SearchStyle.dp(context, heightDp), MeasureSpec.EXACTLY));
        }
    }

    /**
     * The card's cover: ink with one soft glow top-right
     * ({@code radial-gradient(80% 125% at 92% 10%, inner 0%, mid 40%, transparent 76%)}), the
     * bottom shade ({@code transparent 45% → rgba(21,26,24,.92)}), and the .5 inset hairline.
     */
    private static final class CoverDrawable extends Drawable {
        private final float mRadius;
        private final float mHairline;
        private final int mInner;
        private final int mMid;
        private final Paint mFill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mGlow = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mShade = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mLine = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF mRect = new RectF();

        CoverDrawable(float radius, float hairline, int inner, int mid) {
            mRadius = radius;
            mHairline = hairline;
            mInner = inner;
            mMid = mid;
            mFill.setColor(SearchStyle.INK);
            mLine.setStyle(Paint.Style.STROKE);
            mLine.setStrokeWidth(hairline);
            mLine.setColor(0x24FFFFFF);
        }

        @Override
        protected void onBoundsChange(Rect bounds) {
            float w = bounds.width();
            float h = bounds.height();
            if (w <= 0 || h <= 0) return;
            float cx = bounds.left + 0.92f * w;
            float cy = bounds.top + 0.10f * h;
            float rx = 0.80f * w;
            float ry = 1.25f * h;
            int clear = SearchStyle.INK & 0x00FFFFFF;
            RadialGradient glow = new RadialGradient(cx, cy, rx,
                    new int[] {mInner, mMid, clear, clear}, new float[] {0f, 0.40f, 0.76f, 1f},
                    Shader.TileMode.CLAMP);
            Matrix ellipse = new Matrix();
            ellipse.setScale(1f, ry / rx, cx, cy);
            glow.setLocalMatrix(ellipse);
            mGlow.setShader(glow);
            mShade.setShader(new LinearGradient(0, bounds.top, 0, bounds.bottom,
                    new int[] {clear, clear, 0xEB151A18}, new float[] {0f, 0.45f, 1f},
                    Shader.TileMode.CLAMP));
        }

        @Override
        public void draw(Canvas canvas) {
            Rect b = getBounds();
            mRect.set(b);
            canvas.drawRoundRect(mRect, mRadius, mRadius, mFill);
            canvas.drawRoundRect(mRect, mRadius, mRadius, mGlow);
            canvas.drawRoundRect(mRect, mRadius, mRadius, mShade);
            float inset = mHairline / 2f;
            mRect.inset(inset, inset);
            canvas.drawRoundRect(mRect, mRadius - inset, mRadius - inset, mLine);
        }

        @Override
        public void getOutline(Outline outline) {
            outline.setRoundRect(getBounds(), mRadius);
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

    /**
     * Case 3's scan: a 150 × 64 band, wasabi .42 at its middle and clear at its edges, screened
     * over the title so it brightens rather than tints it.
     */
    private static final class ScanBand extends View {
        private final Paint mPaint = new Paint();
        private float mOpacity;

        ScanBand(Context context) {
            super(context);
            mPaint.setXfermode(new PorterDuffXfermode(PorterDuff.Mode.SCREEN));
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
            setWillNotDraw(false);
        }

        void setOpacity(float opacity) {
            if (opacity == mOpacity) return;
            mOpacity = opacity;
            invalidate();
        }

        @Override
        protected void onSizeChanged(int w, int h, int oldw, int oldh) {
            mPaint.setShader(new LinearGradient(0, 0, w, 0,
                    new int[] {0x00C4F032, 0x6BC4F032, 0x00C4F032}, new float[] {0f, 0.5f, 1f},
                    Shader.TileMode.CLAMP));
        }

        @Override
        protected void onDraw(Canvas canvas) {
            if (mOpacity <= 0f) return;
            mPaint.setAlpha(Math.round(255 * Math.min(1f, mOpacity)));
            canvas.drawRect(0, 0, getWidth(), getHeight(), mPaint);
        }

        @Override
        public boolean hasOverlappingRendering() {
            // No offscreen layer: the band must blend with the title under it.
            return false;
        }
    }

    /**
     * Case 4's empty speech bubble: 80 × 54, radius 18, a 1.5 warm-white (55%) border on
     * #1A201E, with its tail at the bottom-left (left 12, an 11 square skewed and turned −20°)
     * pointing down-left toward "Be the first".
     */
    private static final class BubbleDrawable extends Drawable {
        private final float mDp;
        private final Paint mFill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mBorder = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Matrix mTail = new Matrix();
        private final RectF mRect = new RectF();

        BubbleDrawable(Context context) {
            mDp = SearchStyle.dpf(context, 1f);
            mFill.setColor(SearchStyle.INK_COMPOSER);
            mBorder.setColor(0x8CFAF9F2);
            // CSS "skewY(-20deg) rotate(-20deg)": turned first, then skewed.
            mTail.setRotate(-20f);
            mTail.postSkew(0f, (float) Math.tan(Math.toRadians(-20)));
        }

        @Override
        public void draw(Canvas canvas) {
            Rect b = getBounds();
            float border = 1.5f * mDp;
            float radius = 18f * mDp;
            // The bubble: the border, then the fill inside it.
            mRect.set(b);
            canvas.drawRoundRect(mRect, radius, radius, mBorder);
            mRect.inset(border, border);
            canvas.drawRoundRect(mRect, radius - border, radius - border, mFill);
            // The tail, over the bubble's edge: an 11 box at left 12, bottom −6, its own left
            // and bottom borders only, transformed about its centre.
            float half = 5.5f * mDp;
            float cx = b.left + 12f * mDp + half;
            float cy = b.bottom + 6f * mDp - half;
            canvas.save();
            canvas.translate(cx, cy);
            canvas.concat(mTail);
            canvas.drawRect(-half, -half, half, half, mFill);
            canvas.drawRect(-half, -half, -half + border, half, mBorder);
            canvas.drawRect(-half, half - border, half, half, mBorder);
            canvas.restore();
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

    /**
     * The wasabi pill with case 4's bump drawn around it: a solid wasabi ring {@code ring} wide at
     * {@code ringAlpha} and a soft glow {@code glow} wide at {@code glowAlpha}, outside the pill's
     * bounds (its row doesn't clip).
     */
    private static final class PillHalo extends Drawable {
        private static final int GLOW_STEPS = 6;
        private final float mRadius;
        private final Paint mPill = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint mHalo = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF mRect = new RectF();
        private float mRing;
        private float mRingAlpha;
        private float mGlow;
        private float mGlowAlpha;

        PillHalo(float radius) {
            mRadius = radius;
            mPill.setColor(SearchStyle.WASABI);
        }

        void set(float ring, float ringAlpha, float glow, float glowAlpha) {
            mRing = ring;
            mRingAlpha = ringAlpha;
            mGlow = glow;
            mGlowAlpha = glowAlpha;
            invalidateSelf();
        }

        @Override
        public void draw(Canvas canvas) {
            Rect b = getBounds();
            if (mGlowAlpha > 0f && mGlow > 0f) {
                // A blur's falloff, as stacked rings each adding a little.
                for (int i = GLOW_STEPS; i >= 1; i--) {
                    float spread = mGlow * i / GLOW_STEPS;
                    mHalo.setColor(SearchStyle.withAlpha(SearchStyle.WASABI,
                            mGlowAlpha / GLOW_STEPS));
                    mRect.set(b);
                    mRect.inset(-spread, -spread);
                    canvas.drawRoundRect(mRect, mRadius + spread, mRadius + spread, mHalo);
                }
            }
            if (mRingAlpha > 0f && mRing > 0f) {
                mHalo.setColor(SearchStyle.withAlpha(SearchStyle.WASABI, mRingAlpha));
                mRect.set(b);
                mRect.inset(-mRing, -mRing);
                canvas.drawRoundRect(mRect, mRadius + mRing, mRadius + mRing, mHalo);
            }
            mRect.set(b);
            canvas.drawRoundRect(mRect, mRadius, mRadius, mPill);
        }

        @Override
        public void getOutline(Outline outline) {
            outline.setRoundRect(getBounds(), mRadius);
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
}
