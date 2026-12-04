/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.text.Layout;
import android.text.Spannable;
import android.text.SpannableString;
import android.text.Spanned;
import android.text.TextPaint;
import android.text.TextUtils;
import android.text.style.ForegroundColorSpan;
import android.text.style.LineBackgroundSpan;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.animation.Interpolator;
import android.view.animation.OvershootInterpolator;
import android.view.animation.PathInterpolator;
import android.widget.TextView;

import androidx.annotation.Nullable;
import androidx.core.content.res.ResourcesCompat;
import androidx.core.graphics.ColorUtils;

import org.chromium.chrome.R;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Social search's look (design_handoff_search_results tokens.json and spec/00-shared.md): the
 * colours, Inter at the spec's weights, the hero type, the wasabi pill, matched-word marks and
 * the motion curves. Every value here is the spec's; units are dp at the 402 × 893 reference.
 */
public final class SearchStyle {
    private SearchStyle() {}

    // Colours (tokens.json "color").
    public static final int INK = 0xFF151A18;
    public static final int INK_RAISED = 0xFF232927;
    public static final int INK_COMPOSER = 0xFF1A201E;
    public static final int WARM_WHITE = 0xFFFAF9F2;
    public static final int WHITE = 0xFFFFFFFF;
    public static final int WASABI = 0xFFC4F032;
    /** The marker behind matched words on light surfaces. */
    public static final int WASABI_MARKER = 0x99C4F032;
    /** Matched words as text colour on dark surfaces. */
    public static final int WASABI_ON_DARK = 0xCCC4F032;
    /** Case 3's underline under matched title words. */
    public static final int WASABI_UNDERLINE = 0xD9C4F032;
    public static final int GREY_EYEBROW = 0xFF9AA09D;
    public static final int CAPTION_ON_VIDEO = 0xB8FFFFFF;
    public static final int HAIRLINE_ON_INK = 0x24FFFFFF;
    public static final int FEED_BORDER = 0xFFECEBE4;
    /** Muted ink for the sheet's eyebrow. */
    public static final int SHEET_EYEBROW = 0xFF6F726F;

    /** Default ease-out, cubic-bezier(.2,.9,.3,1). */
    public static final Interpolator EASE_OUT = new PathInterpolator(0.2f, 0.9f, 0.3f, 1f);
    /** The reference's ease-in-out (cubic) for reveals and closes. */
    public static final Interpolator EASE_IN_OUT = new PathInterpolator(0.65f, 0f, 0.35f, 1f);
    /** Bumps: ease-out-back, overshoot ≈ 1.7. */
    public static final Interpolator EASE_OUT_BACK = new OvershootInterpolator(1.7f);

    /** The results pages open from, and close into, the Comments button over this long. */
    public static final long REVEAL_MS = 450;
    /** Reduced motion: everything is a crossfade this long. */
    public static final long REDUCED_MS = 200;

    private static @Nullable Typeface sInter;

    /** Whether to animate at all (system "Remove animations" off). */
    public static boolean motion() {
        return ValueAnimator.areAnimatorsEnabled();
    }

    public static int dp(Context context, float dp) {
        return Math.round(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, dp, context.getResources().getDisplayMetrics()));
    }

    public static float dpf(Context context, float dp) {
        return TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, dp, context.getResources().getDisplayMetrics());
    }

    /** The variable Inter the app ships (res/font), or the system sans when it fails to load. */
    public static Typeface inter(Context context) {
        if (sInter == null) {
            try {
                sInter = ResourcesCompat.getFont(context, R.font.browser_express_inter_variable);
            } catch (RuntimeException e) {
                sInter = null;
            }
            if (sInter == null) sInter = Typeface.SANS_SERIF;
        }
        return sInter;
    }

    /**
     * Inter at {@code weight} (400–800), {@code sizeDp} with the line box the spec gives
     * ({@code lineHeightDp}, 0 to keep the font's own), and letter spacing in em.
     */
    public static void type(TextView view, int weight, float sizeDp, float lineHeightDp,
            float letterSpacingEm) {
        Context context = view.getContext();
        view.setTypeface(inter(context));
        view.setFontVariationSettings("'wght' " + weight);
        view.setTextSize(TypedValue.COMPLEX_UNIT_DIP, sizeDp);
        view.setLetterSpacing(letterSpacingEm);
        view.setIncludeFontPadding(false);
        if (lineHeightDp > 0) setLineHeight(view, lineHeightDp);
    }

    /** Sets the line height exactly, as CSS line-height does. */
    public static void setLineHeight(TextView view, float lineHeightDp) {
        int lineHeight = dp(view.getContext(), lineHeightDp);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            view.setLineHeight(lineHeight);
        } else {
            int fontHeight = view.getPaint().getFontMetricsInt(null);
            view.setLineSpacing(lineHeight - fontHeight, 1f);
        }
    }

    /** A Paint for drawing Inter on a canvas. */
    public static TextPaint textPaint(Context context, int weight, float sizeDp, int color) {
        TextPaint paint = new TextPaint(Paint.ANTI_ALIAS_FLAG);
        paint.setTypeface(inter(context));
        paint.setFontVariationSettings("'wght' " + weight);
        paint.setTextSize(dpf(context, sizeDp));
        paint.setColor(color);
        return paint;
    }

    // -------------------------------------------------------------------------------------------
    // The hero pattern (00 · "Hero pattern")
    // -------------------------------------------------------------------------------------------

    /** The user's search inside curly quotes, as every title shows it. */
    public static String quoted(String query) {
        return "“" + query + "”";
    }

    /** Eyebrow: Inter 600 11.5/14, .08em, uppercase. */
    public static void eyebrow(TextView view, int color) {
        type(view, 600, 11.5f, 14f, 0.08f);
        view.setAllCaps(true);
        view.setTextColor(color);
        view.setSingleLine(true);
    }

    /**
     * Title: Inter 800 22/1.15, −.03em, two lines at most with balanced wrapping and an ellipsis.
     * Cases 3 and 4 ({@code onCard}) are pure white with a soft shadow.
     */
    public static void heroTitle(TextView view, boolean onCard) {
        type(view, 800, 22f, 22f * 1.15f, -0.03f);
        view.setMaxLines(2);
        view.setEllipsize(TextUtils.TruncateAt.END);
        view.setBreakStrategy(Layout.BREAK_STRATEGY_BALANCED);
        view.setHyphenationFrequency(Layout.HYPHENATION_FREQUENCY_NONE);
        if (onCard) {
            view.setTextColor(WHITE);
            view.setShadowLayer(dpf(view.getContext(), 16f), 0f, dpf(view.getContext(), 2f),
                    0x4D000000);
        } else {
            view.setTextColor(WARM_WHITE);
        }
    }

    /** The title would wrap: the case 1 media row and case 4 card get shorter or taller by it. */
    public static boolean titleWraps(String query) {
        // The spec's rule of thumb for the reference phone: more than 26 characters wraps.
        return quoted(query).length() > 28;
    }

    /** Sheet title: Inter 700 20, ink. */
    public static void sheetTitle(TextView view) {
        type(view, 700, 20f, 24f, -0.01f);
        view.setTextColor(INK);
    }

    // -------------------------------------------------------------------------------------------
    // The primary pill (00 · "Primary pill")
    // -------------------------------------------------------------------------------------------

    /**
     * Makes {@code label} the wasabi pill: 36 tall, radius 18, padding 0 14 0 12, Inter 600 13.5
     * ink with tabular numbers; {@code play} adds the 11dp play triangle before the label.
     */
    public static void pill(TextView label, boolean play) {
        Context context = label.getContext();
        type(label, 600, 13.5f, 0, 0f);
        label.setFontFeatureSettings("tnum");
        label.setTextColor(INK);
        label.setSingleLine(true);
        label.setGravity(Gravity.CENTER_VERTICAL);
        label.setMinHeight(dp(context, 36));
        label.setBackground(round(WASABI, dpf(context, 18)));
        label.setPadding(dp(context, play ? 12 : 14), 0, dp(context, 14), 0);
        if (play) {
            label.setCompoundDrawablesRelativeWithIntrinsicBounds(
                    new PlayTriangle(dp(context, 11), INK), null, null, null);
            label.setCompoundDrawablePadding(dp(context, 6));
        } else {
            label.setCompoundDrawablesRelativeWithIntrinsicBounds(null, null, null, null);
        }
    }

    public static GradientDrawable round(int color, float radiusPx) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(color);
        drawable.setCornerRadius(radiusPx);
        return drawable;
    }

    /** Pads a view's touch area to 44dp without changing how it looks (08 · hit targets). */
    public static void minTouch(View view) {
        Context context = view.getContext();
        view.setMinimumWidth(dp(context, 44));
        view.setMinimumHeight(dp(context, 44));
    }

    /** The 11dp ink play triangle on pills and tiles. */
    public static final class PlayTriangle extends android.graphics.drawable.Drawable {
        private final int mSize;
        private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final android.graphics.Path mPath = new android.graphics.Path();

        public PlayTriangle(int sizePx, int color) {
            mSize = sizePx;
            mPaint.setColor(color);
        }

        @Override
        public void draw(Canvas canvas) {
            android.graphics.Rect b = getBounds();
            // The reference's "M7 4.5v15l12.5-7.5z" in a 24 box.
            float s = b.width() / 24f;
            mPath.reset();
            mPath.moveTo(b.left + 7 * s, b.top + 4.5f * s);
            mPath.lineTo(b.left + 7 * s, b.top + 19.5f * s);
            mPath.lineTo(b.left + 19.5f * s, b.top + 12 * s);
            mPath.close();
            canvas.drawPath(mPath, mPaint);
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
        public void setColorFilter(@Nullable android.graphics.ColorFilter filter) {
            mPaint.setColorFilter(filter);
        }

        @Override
        public int getOpacity() {
            return android.graphics.PixelFormat.TRANSLUCENT;
        }
    }

    // -------------------------------------------------------------------------------------------
    // Matched words (00 · "Matched words")
    // -------------------------------------------------------------------------------------------

    /**
     * Where {@code words} (the search words the results are about) occur in {@code text}: whole
     * words, case-insensitive, a plural "s" either way, merged where they touch. UTF-16 offsets,
     * the same rule as the server's findSpans.
     */
    public static List<int[]> findMatches(@Nullable CharSequence text, @Nullable List<String> words) {
        List<int[]> spans = new ArrayList<>();
        if (text == null || words == null || words.isEmpty()) return spans;
        String lower = text.toString().toLowerCase(Locale.ROOT);
        for (String raw : words) {
            if (raw == null) continue;
            String word = raw.trim().toLowerCase(Locale.ROOT);
            if (word.isEmpty()) continue;
            String stem = word.length() > 3 && word.endsWith("s") ? word.substring(0, word.length() - 1) : word;
            int from = 0;
            while (from < lower.length()) {
                int at = lower.indexOf(stem, from);
                if (at < 0) break;
                int end = at + stem.length();
                if (end < lower.length() && lower.charAt(end) == 's') {
                    if (end + 1 >= lower.length() || !isWordChar(lower.charAt(end + 1))) end++;
                }
                boolean startOk = at == 0 || !isWordChar(lower.charAt(at - 1));
                boolean endOk = end >= lower.length() || !isWordChar(lower.charAt(end));
                if (startOk && endOk) spans.add(new int[] {at, end});
                from = at + Math.max(1, stem.length());
            }
        }
        if (spans.isEmpty()) return spans;
        spans.sort((a, b) -> a[0] != b[0] ? a[0] - b[0] : b[1] - a[1]);
        List<int[]> merged = new ArrayList<>();
        for (int[] span : spans) {
            int[] last = merged.isEmpty() ? null : merged.get(merged.size() - 1);
            if (last != null && span[0] <= last[1] + 1 && isGapBlank(lower, last[1], span[0])) {
                last[1] = Math.max(last[1], span[1]);
            } else {
                merged.add(new int[] {span[0], span[1]});
            }
        }
        return merged;
    }

    private static boolean isGapBlank(String text, int from, int to) {
        for (int i = from; i < to; i++) {
            if (!Character.isWhitespace(text.charAt(i))) return false;
        }
        return true;
    }

    private static boolean isWordChar(char c) {
        return Character.isLetterOrDigit(c);
    }

    /** {@code text} with matched words in soft wasabi (dark surfaces: video captions, titles). */
    public static CharSequence softWasabi(CharSequence text, List<String> words) {
        SpannableString out = new SpannableString(text);
        for (int[] span : findMatches(text, words)) {
            out.setSpan(new ForegroundColorSpan(WASABI_ON_DARK), span[0], span[1],
                    Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        }
        return out;
    }

    /**
     * {@code text} with a wasabi marker behind matched words (light surfaces). The marker sweeps in
     * left to right as {@link MarkerSpan#setProgress} goes 0 → 1; it starts fully drawn.
     */
    public static Spannable marked(CharSequence text, List<String> words, int color) {
        SpannableString out = new SpannableString(text);
        for (int[] span : findMatches(text, words)) {
            out.setSpan(new MarkerSpan(color), span[0], span[1], Spanned.SPAN_EXCLUSIVE_EXCLUSIVE);
        }
        return out;
    }

    /** Sweeps every marker in {@code view}'s text from 0 to full over {@code durationMs}. */
    public static void sweepMarkers(TextView view, long delayMs, long durationMs) {
        CharSequence text = view.getText();
        if (!(text instanceof Spanned)) return;
        MarkerSpan[] markers = ((Spanned) text).getSpans(0, text.length(), MarkerSpan.class);
        if (markers.length == 0) return;
        if (!motion()) {
            for (MarkerSpan marker : markers) marker.setProgress(1f);
            view.invalidate();
            return;
        }
        for (MarkerSpan marker : markers) marker.setProgress(0f);
        view.invalidate();
        ValueAnimator sweep = ValueAnimator.ofFloat(0f, 1f);
        sweep.setStartDelay(delayMs);
        sweep.setDuration(durationMs);
        sweep.setInterpolator(EASE_OUT);
        sweep.addUpdateListener(a -> {
            float p = (float) a.getAnimatedValue();
            for (MarkerSpan marker : markers) marker.setProgress(p);
            view.invalidate();
        });
        sweep.start();
    }

    /**
     * A highlighter stroke behind a run of text, drawn per line, revealed left to right by its
     * progress. It does not change layout, so text never reflows as it animates.
     */
    public static final class MarkerSpan implements LineBackgroundSpan {
        private final int mColor;
        private float mProgress = 1f;
        private final RectF mRect = new RectF();
        private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);

        public MarkerSpan(int color) {
            mColor = color;
        }

        public void setProgress(float progress) {
            mProgress = Math.max(0f, Math.min(1f, progress));
        }

        @Override
        public void drawBackground(Canvas canvas, Paint paint, int left, int right, int top,
                int baseline, int bottom, CharSequence text, int start, int end, int lineNumber) {
            if (mProgress <= 0f || !(text instanceof Spanned)) return;
            Spanned spanned = (Spanned) text;
            int spanStart = Math.max(start, spanned.getSpanStart(this));
            int spanEnd = Math.min(end, spanned.getSpanEnd(this));
            if (spanStart >= spanEnd) return;
            // Trailing spaces and line breaks of this line are not marked.
            while (spanEnd > spanStart && Character.isWhitespace(text.charAt(spanEnd - 1))) spanEnd--;
            if (spanStart >= spanEnd) return;
            float x0 = left + paint.measureText(text, start, spanStart);
            float x1 = x0 + paint.measureText(text, spanStart, spanEnd);
            Paint.FontMetrics fm = paint.getFontMetrics();
            // The reference paints the word's whole inline box (background-size: n% 100%).
            mRect.set(x0, baseline + fm.ascent, x0 + (x1 - x0) * mProgress, baseline + fm.descent);
            mPaint.setColor(mColor);
            canvas.drawRect(mRect, mPaint);
        }
    }

    /** Case 3's matched-word underline: 2dp, soft wasabi, fading in with its progress. */
    public static final class UnderlineSpan implements LineBackgroundSpan {
        private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final float mThickness;
        private float mProgress = 1f;

        public UnderlineSpan(Context context) {
            mThickness = dpf(context, 2f);
            mPaint.setColor(WASABI_UNDERLINE);
        }

        public void setProgress(float progress) {
            mProgress = Math.max(0f, Math.min(1f, progress));
        }

        @Override
        public void drawBackground(Canvas canvas, Paint paint, int left, int right, int top,
                int baseline, int bottom, CharSequence text, int start, int end, int lineNumber) {
            if (mProgress <= 0f || !(text instanceof Spanned)) return;
            Spanned spanned = (Spanned) text;
            int spanStart = Math.max(start, spanned.getSpanStart(this));
            int spanEnd = Math.min(end, spanned.getSpanEnd(this));
            while (spanEnd > spanStart && Character.isWhitespace(text.charAt(spanEnd - 1))) spanEnd--;
            if (spanStart >= spanEnd) return;
            float x0 = left + paint.measureText(text, start, spanStart);
            float x1 = x0 + paint.measureText(text, spanStart, spanEnd);
            float y = baseline + paint.getFontMetrics().descent * 0.55f;
            mPaint.setAlpha(Math.round(0xD9 * mProgress));
            canvas.drawRect(x0, y, x1, y + mThickness, mPaint);
        }
    }

    // -------------------------------------------------------------------------------------------
    // Colour helpers
    // -------------------------------------------------------------------------------------------

    /** {@code color} at {@code alpha} (0–1). */
    public static int withAlpha(int color, float alpha) {
        return ColorUtils.setAlphaComponent(color, Math.round(255 * Math.max(0f, Math.min(1f, alpha))));
    }

    /**
     * Case 3's glow tint: the server's {@code topTint} clamped to a minimum lightness so the glow
     * stays visible on ink (01 · "topTint").
     */
    public static int clampTint(@Nullable String hex) {
        int color;
        try {
            color = hex != null ? Color.parseColor(hex) : 0xFF3E5A78;
        } catch (IllegalArgumentException e) {
            color = 0xFF3E5A78;
        }
        float[] hsl = new float[3];
        ColorUtils.colorToHSL(color, hsl);
        hsl[2] = Math.max(hsl[2], 0.42f);
        hsl[1] = Math.max(hsl[1], 0.25f);
        return ColorUtils.HSLToColor(hsl);
    }

    /** Compact counts on pills ("2,431", "12.4K" past 99,999). */
    public static String count(int n) {
        if (n < 100_000) return String.format(Locale.US, "%,d", n);
        return android.icu.text.CompactDecimalFormat
                .getInstance(Locale.getDefault(), android.icu.text.CompactDecimalFormat.CompactStyle.SHORT)
                .format(n);
    }
}
