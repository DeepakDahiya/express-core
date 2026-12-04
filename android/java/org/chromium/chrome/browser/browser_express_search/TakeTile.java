/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.LinearGradient;
import android.graphics.Outline;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.Shader;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewOutlineProvider;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.bumptech.glide.Glide;
import com.bumptech.glide.load.DataSource;
import com.bumptech.glide.load.engine.GlideException;
import com.bumptech.glide.request.RequestListener;
import com.bumptech.glide.request.target.Target;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.app.helpers.ProfileAvatar;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.browser_express_comments.CommentVideoFrames;

import java.util.List;

/**
 * One take as a preview tile (03 "Video tile" / "Text tile", 04 take tiles). A video or picture
 * take shows its real still with a play glyph, the face, a quiet handle and the duration, nothing
 * else; a text take is a warm-white quote tile with a large opening quote mark and the matched
 * words under the wasabi marker. The tile's size comes from its parent. A still that fails to load
 * keeps the frame and the play glyph, so the tile never collapses.
 */
public final class TakeTile extends FrameLayout {
    /** Case 1: play 34 / triangle 11, face + handle + duration, inset 9. */
    public static final int STYLE_COMPILED = 0;
    /** Case 2's static tiles: play 32 / triangle 10, face + duration, inset 8. */
    public static final int STYLE_POST = 1;

    private static final int HANDLE_GREY = 0xFF5A5F5C;
    private static final int PLAY_SCRIM = 0x61000000; // rgba(0,0,0,.38)
    private static final int PLUS_RING = 0x24FFFFFF; // rgba(255,255,255,.14)

    private final Comment mTake;
    private final boolean mText;
    private @Nullable View mPlay;
    private @Nullable TextView mBody;
    private @Nullable TextView mPlus;
    private int mTextClamp = 4;

    public TakeTile(Context context, Comment take, @Nullable List<String> matchedWords, int style) {
        super(context);
        mTake = take;
        mText = SearchUgc.isText(take);
        float radius = SearchStyle.dpf(context, 12);
        clipRounded(this, radius);
        if (mText) {
            buildText(context, matchedWords);
        } else {
            buildVisual(context, style);
        }
        setContentDescription(describe(context, take));
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        hideChildrenFromAccessibility(this);
    }

    /** {@code parent} speaks for itself (its content description); its pieces stay silent. */
    public static void hideChildrenFromAccessibility(android.view.ViewGroup parent) {
        for (int i = 0; i < parent.getChildCount(); i++) {
            parent.getChildAt(i).setImportantForAccessibility(
                    IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
        }
    }

    public Comment take() {
        return mTake;
    }

    public boolean isTextTile() {
        return mText;
    }

    /** Text tiles: at most this many lines of the take (4; 12 when the tile fills the column). */
    public void setTextClamp(int lines) {
        mTextClamp = Math.max(1, lines);
        if (mBody != null) mBody.requestLayout();
    }

    /**
     * The ink "+N" pill in the top-right corner (03: inset 8, 24 tall, radius 12, padding 0 9,
     * wasabi 700 12.5); 0 removes it. The tile's preview stays visible under it.
     */
    public void setPlusCount(int more) {
        Context context = getContext();
        if (more <= 0) {
            if (mPlus != null) mPlus.setVisibility(GONE);
            return;
        }
        if (mPlus == null) {
            mPlus = new TextView(context);
            SearchStyle.type(mPlus, 700, 12.5f, 0, 0f);
            mPlus.setFontFeatureSettings("tnum");
            mPlus.setTextColor(SearchStyle.WASABI);
            mPlus.setGravity(Gravity.CENTER);
            mPlus.setSingleLine(true);
            GradientDrawable bg = SearchStyle.round(SearchStyle.INK, SearchStyle.dpf(context, 12));
            bg.setStroke(Math.max(1, SearchStyle.dp(context, 1)), PLUS_RING);
            mPlus.setBackground(bg);
            int pad = SearchStyle.dp(context, 9);
            mPlus.setPadding(pad, 0, pad, 0);
            mPlus.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
            LayoutParams params = new LayoutParams(LayoutParams.WRAP_CONTENT,
                    SearchStyle.dp(context, 24), Gravity.TOP | Gravity.END);
            int inset = SearchStyle.dp(context, 8);
            params.topMargin = inset;
            params.setMarginEnd(inset);
            addView(mPlus, params);
        }
        mPlus.setText(context.getString(R.string.browser_express_search_more_count,
                SearchStyle.count(more)));
        mPlus.setVisibility(VISIBLE);
    }

    @Override
    protected void onSizeChanged(int w, int h, int oldw, int oldh) {
        super.onSizeChanged(w, h, oldw, oldh);
        // The play glyph's centre sits at 46% of the tile's height.
        if (mPlay != null) mPlay.setTranslationY(-0.04f * h);
    }

    // ---------------------------------------------------------------------------------------------
    // Video / picture tile
    // ---------------------------------------------------------------------------------------------

    private void buildVisual(Context context, int style) {
        boolean post = style == STYLE_POST;
        setBackgroundColor(SearchStyle.INK_RAISED);

        ImageView still = new ImageView(context);
        still.setScaleType(ImageView.ScaleType.CENTER_CROP);
        still.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        addView(still, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));
        loadStill(still, mTake, null);

        // linear-gradient(180deg, rgba(0,0,0,0) 55%, rgba(0,0,0,.7) 100%)
        View scrim = new View(context);
        scrim.setBackground(new Scrim(new int[] {0x00000000, 0x00000000, 0xB3000000},
                new float[] {0f, 0.55f, 1f}));
        addView(scrim, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));

        boolean video = SearchUgc.isVideo(mTake);
        if (video) {
            int size = SearchStyle.dp(context, post ? 32 : 34);
            mPlay = playCircle(context, size, SearchStyle.dp(context, post ? 10 : 11));
            addView(mPlay, new LayoutParams(size, size, Gravity.CENTER));
        }

        LinearLayout row = new LinearLayout(context);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        int inset = SearchStyle.dp(context, post ? 8 : 9);
        LayoutParams rowParams = new LayoutParams(LayoutParams.MATCH_PARENT,
                LayoutParams.WRAP_CONTENT, Gravity.BOTTOM);
        rowParams.setMargins(inset, 0, inset, inset);
        addView(row, rowParams);

        ImageView face = face(context, mTake, 20, true);
        row.addView(face, faceParams(context, 20, true));
        if (!post) {
            TextView handle = new TextView(context);
            SearchStyle.type(handle, 500, 11f, 14f, 0f);
            handle.setTextColor(SearchStyle.CAPTION_ON_VIDEO);
            handle.setSingleLine(true);
            handle.setEllipsize(TextUtils.TruncateAt.END);
            handle.setText(SearchUgc.handleOf(mTake));
            LinearLayout.LayoutParams handleParams =
                    new LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f);
            handleParams.setMarginStart(SearchStyle.dp(context, 5));
            handleParams.setMarginEnd(SearchStyle.dp(context, 5));
            row.addView(handle, handleParams);
        } else {
            row.addView(new View(context), new LinearLayout.LayoutParams(0, 1, 1f));
        }
        String duration = video ? SearchUgc.durationOf(mTake) : null;
        if (duration != null) {
            TextView time = new TextView(context);
            SearchStyle.type(time, 600, 11f, 0, 0f);
            time.setFontFeatureSettings("tnum");
            time.setTextColor(SearchStyle.WHITE);
            time.setSingleLine(true);
            time.setText(duration);
            row.addView(time, new LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT,
                    LayoutParams.WRAP_CONTENT));
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Text tile
    // ---------------------------------------------------------------------------------------------

    private void buildText(Context context, @Nullable List<String> matchedWords) {
        setBackgroundColor(SearchStyle.WARM_WHITE);
        LinearLayout column = new LinearLayout(context);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setClipChildren(false);
        column.setPadding(SearchStyle.dp(context, 12), SearchStyle.dp(context, 11),
                SearchStyle.dp(context, 12), SearchStyle.dp(context, 10));
        addView(column, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));

        // The large opening quote mark: Inter 700 26/1, in a 15-tall slot (the glyph sits high).
        FrameLayout quoteSlot = new FrameLayout(context);
        quoteSlot.setClipChildren(false);
        TextView quote = new TextView(context);
        SearchStyle.type(quote, 700, 26f, 0, 0f);
        quote.setTextColor(SearchStyle.INK);
        quote.setText("“");
        quote.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        quote.setTranslationY(-SearchStyle.dpf(context, 3));
        quoteSlot.addView(quote, new LayoutParams(LayoutParams.WRAP_CONTENT,
                LayoutParams.WRAP_CONTENT));
        column.addView(quoteSlot, new LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT,
                SearchStyle.dp(context, 15)));

        mBody = new TextView(context);
        SearchStyle.type(mBody, 600, 13.5f, 18f, 0f);
        mBody.setTextColor(SearchStyle.INK);
        mBody.setEllipsize(TextUtils.TruncateAt.END);
        String text = mTake.getContent() != null ? mTake.getContent().trim() : "";
        mBody.setText(matchedWords != null && !matchedWords.isEmpty()
                        ? SearchStyle.marked(text, matchedWords, SearchStyle.WASABI_MARKER)
                        : text);
        mBody.setMaxLines(mTextClamp);
        LinearLayout.LayoutParams bodyParams =
                new LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f);
        bodyParams.topMargin = SearchStyle.dp(context, 5);
        column.addView(mBody, bodyParams);
        // Only whole lines: as many as the tile has room for, up to the clamp, then "…".
        mBody.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            int lineHeight = Math.max(1, mBody.getLineHeight());
            int fit = Math.max(1, (b - t) / lineHeight);
            int lines = Math.min(mTextClamp, fit);
            if (mBody.getMaxLines() != lines) mBody.post(() -> mBody.setMaxLines(lines));
        });

        LinearLayout row = new LinearLayout(context);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.addView(face(context, mTake, 20, false), faceParams(context, 20, false));
        TextView handle = new TextView(context);
        SearchStyle.type(handle, 500, 11.5f, 14f, 0f);
        handle.setTextColor(HANDLE_GREY);
        handle.setSingleLine(true);
        handle.setEllipsize(TextUtils.TruncateAt.END);
        handle.setText(SearchUgc.handleOf(mTake));
        LinearLayout.LayoutParams handleParams =
                new LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f);
        handleParams.setMarginStart(SearchStyle.dp(context, 6));
        row.addView(handle, handleParams);
        LinearLayout.LayoutParams rowParams = new LinearLayout.LayoutParams(
                LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT);
        rowParams.topMargin = SearchStyle.dp(context, 5);
        column.addView(row, rowParams);
    }

    // ---------------------------------------------------------------------------------------------
    // Shared pieces (the case 1 lead, case 2's intro)
    // ---------------------------------------------------------------------------------------------

    /** "<handle>'s video take, 0:18" / "<handle>: <text>". */
    public static String describe(Context context, Comment take) {
        String handle = SearchUgc.handleOf(take);
        if (SearchUgc.isText(take)) {
            String text = take.getContent() != null ? take.getContent().trim() : "";
            return context.getString(R.string.browser_express_search_tile_text_description, handle,
                    text);
        }
        String duration = SearchUgc.isVideo(take) ? SearchUgc.durationOf(take) : null;
        return duration != null
                ? context.getString(
                        R.string.browser_express_search_tile_video_description, handle, duration)
                : context.getString(
                        R.string.browser_express_search_tile_video_description_no_duration,
                        handle);
    }

    /**
     * Shows {@code take}'s real still in {@code view}: its picture or poster, else a frame pulled
     * from the video. {@code onReady} (optional) runs once it is showing; nothing happens on a
     * failure, so the frame and whatever sits on it stay.
     */
    public static void loadStill(ImageView view, Comment take, @Nullable Runnable onReady) {
        String image = present(take.getDisplayImageUrl());
        String video = SearchUgc.isVideo(take) ? present(take.getMediaVideoUrl()) : null;
        if (image != null) {
            Glide.with(view)
                    .load(image)
                    .centerCrop()
                    .listener(new RequestListener<Drawable>() {
                        @Override
                        public boolean onLoadFailed(GlideException glideException, Object model,
                                Target<Drawable> target, boolean isFirstResource) {
                            if (video != null) view.post(() -> loadFrame(view, video, onReady));
                            return false;
                        }

                        @Override
                        public boolean onResourceReady(Drawable resource, Object model,
                                Target<Drawable> target, DataSource dataSource,
                                boolean isFirstResource) {
                            if (onReady != null) view.post(onReady);
                            return false;
                        }
                    })
                    .into(view);
        } else if (video != null) {
            loadFrame(view, video, onReady);
        }
    }

    private static void loadFrame(ImageView view, String video, @Nullable Runnable onReady) {
        // Tiles are never recycled, so a late frame always belongs to this view.
        Bitmap frame = CommentVideoFrames.requestFrame(view.getContext(), video, (url, bitmap) -> {
            if (bitmap == null) return;
            view.setImageBitmap(bitmap);
            if (onReady != null) onReady.run();
        });
        if (frame != null) {
            view.setImageBitmap(frame);
            if (onReady != null) view.post(onReady);
        }
    }

    private static @Nullable String present(@Nullable String url) {
        return url == null || url.isEmpty() || "null".equals(url) ? null : url;
    }

    /**
     * The take's author face, round; {@code ring} adds the 1.5 white ring the video surfaces use
     * (the view is then 3dp larger than {@code sizeDp}).
     */
    public static ImageView face(Context context, Comment take, int sizeDp, boolean ring) {
        ImageView face = new ImageView(context);
        face.setScaleType(ImageView.ScaleType.CENTER_CROP);
        face.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        if (ring) {
            GradientDrawable bg = new GradientDrawable();
            bg.setShape(GradientDrawable.OVAL);
            bg.setColor(0xE6FFFFFF);
            face.setBackground(bg);
            int pad = Math.round(SearchStyle.dpf(context, 1.5f));
            face.setPadding(pad, pad, pad, pad);
        }
        String id = take.getUser() != null ? take.getUser().getId() : take.getYoutubeId();
        ProfileAvatar.load(face, SearchUgc.faceOf(take), id);
        return face;
    }

    public static LinearLayout.LayoutParams faceParams(Context context, int sizeDp, boolean ring) {
        int size = Math.round(SearchStyle.dpf(context, sizeDp + (ring ? 3f : 0f)));
        return new LinearLayout.LayoutParams(size, size);
    }

    /** A {@code sizePx} circle at rgba(0,0,0,.38) with a white play triangle. */
    public static View playCircle(Context context, int sizePx, int trianglePx) {
        ImageView play = new ImageView(context);
        GradientDrawable bg = new GradientDrawable();
        bg.setShape(GradientDrawable.OVAL);
        bg.setColor(PLAY_SCRIM);
        play.setBackground(bg);
        play.setImageDrawable(new SearchStyle.PlayTriangle(trianglePx, SearchStyle.WHITE));
        play.setScaleType(ImageView.ScaleType.CENTER);
        play.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        return play;
    }

    /** Clips {@code view} and its children to a rounded rectangle of {@code radiusPx}. */
    public static void clipRounded(View view, float radiusPx) {
        view.setOutlineProvider(new ViewOutlineProvider() {
            @Override
            public void getOutline(View v, Outline outline) {
                outline.setRoundRect(0, 0, v.getWidth(), v.getHeight(), radiusPx);
            }
        });
        view.setClipToOutline(true);
    }

    /** A top-to-bottom gradient with stops (CSS linear-gradient(180deg, …)). */
    public static final class Scrim extends Drawable {
        private final int[] mColors;
        private final float[] mStops;
        private final Paint mPaint = new Paint();

        public Scrim(int[] colors, float[] stops) {
            mColors = colors;
            mStops = stops;
        }

        @Override
        protected void onBoundsChange(@NonNull Rect bounds) {
            mPaint.setShader(new LinearGradient(0, bounds.top, 0, bounds.bottom, mColors, mStops,
                    Shader.TileMode.CLAMP));
        }

        @Override
        public void draw(@NonNull Canvas canvas) {
            canvas.drawRect(getBounds(), mPaint);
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
