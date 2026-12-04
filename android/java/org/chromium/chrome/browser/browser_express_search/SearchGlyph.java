/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PathMeasure;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.drawable.Drawable;

import androidx.annotation.Nullable;

/**
 * The search glyph (00 · top bar and eyebrows): a lens and handle drawn with round caps in the
 * spec's colour and stroke. Case 2's "FOUND IT" morphs it into a check that draws itself
 * ({@link #setCheck}). Strokes are given in the 24-unit box of the reference SVG and scale with
 * the bounds.
 */
public final class SearchGlyph extends Drawable {
    private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final int mSize;
    /** Stroke in the 24-unit box (2.4 wasabi, 2.2 grey in the top bar). */
    private final float mStroke;
    private float mCheck;
    private final Path mCheckPath = new Path();
    private final Path mCheckPart = new Path();
    private final PathMeasure mMeasure = new PathMeasure();

    public SearchGlyph(int sizePx, int color, float strokeIn24) {
        mSize = sizePx;
        mStroke = strokeIn24;
        mPaint.setStyle(Paint.Style.STROKE);
        mPaint.setStrokeCap(Paint.Cap.ROUND);
        mPaint.setStrokeJoin(Paint.Join.ROUND);
        mPaint.setColor(color);
    }

    public void setColor(int color) {
        mPaint.setColor(color);
        invalidateSelf();
    }

    /** 0: the lens; 1: a finished check. In between the lens fades as the check draws. */
    public void setCheck(float progress) {
        mCheck = Math.max(0f, Math.min(1f, progress));
        invalidateSelf();
    }

    @Override
    public void draw(Canvas canvas) {
        Rect b = getBounds();
        float s = b.width() / 24f;
        mPaint.setStrokeWidth(mStroke * s);
        int alpha = mPaint.getAlpha();
        if (mCheck < 1f) {
            // Lens: circle at (11,11) r 7; handle from (16.2,16.2) to (21,21).
            mPaint.setAlpha(Math.round(alpha * (1f - Math.min(1f, mCheck * 2f))));
            canvas.save();
            float shrink = 1f - 0.3f * mCheck;
            canvas.scale(shrink, shrink, b.exactCenterX(), b.exactCenterY());
            canvas.drawCircle(b.left + 11 * s, b.top + 11 * s, 7 * s, mPaint);
            canvas.drawLine(b.left + 16.2f * s, b.top + 16.2f * s, b.left + 21 * s, b.top + 21 * s,
                    mPaint);
            canvas.restore();
            mPaint.setAlpha(alpha);
        }
        if (mCheck > 0f) {
            mCheckPath.reset();
            mCheckPath.moveTo(b.left + 5 * s, b.top + 12.5f * s);
            mCheckPath.lineTo(b.left + 10 * s, b.top + 17.5f * s);
            mCheckPath.lineTo(b.left + 19.5f * s, b.top + 7 * s);
            mMeasure.setPath(mCheckPath, false);
            mCheckPart.reset();
            mMeasure.getSegment(0, mMeasure.getLength() * mCheck, mCheckPart, true);
            canvas.drawPath(mCheckPart, mPaint);
        }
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
        invalidateSelf();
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
