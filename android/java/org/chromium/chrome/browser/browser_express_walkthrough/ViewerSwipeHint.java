/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_walkthrough;

import android.animation.Animator;
import android.animation.AnimatorListenerAdapter;
import android.animation.ValueAnimator;
import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.RectF;
import android.os.Handler;
import android.os.Looper;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.view.animation.LinearInterpolator;
import android.widget.FrameLayout;
import android.widget.TextView;

import androidx.annotation.Nullable;

import org.chromium.base.ContextUtils;
import org.chromium.chrome.R;
import org.chromium.chrome.browser.settings.PostHogEventKeys;
import org.chromium.chrome.browser.settings.PostHogUtil;

/**
 * Shows that a post's full-screen video (PostVideoViewerFragment) swipes away to the post's
 * takes. A moment after the video starts, a label says so while the video lifts to show what is
 * under it and a ghost finger swipes up. This is step 4's nudge, played {@link #CYCLES} times.
 *
 * <p>It comes on the first {@link #TIMES} viewers a reader opens, on any install, and no more
 * once they have swiped a viewer away themselves. A touch anywhere ends it at once, so it never
 * fights the reader's own swipe. It doesn't show in landscape full screen.
 */
public final class ViewerSwipeHint {
    /** How many viewers get the hint. */
    static final int TIMES = 3;
    /** Nudges per viewer before the hint goes. */
    private static final int CYCLES = 3;
    /** How long the video plays before the hint comes; a touch starts the wait over. */
    private static final long SHOW_DELAY_MS = 1200;
    /** How long the still hint stays under reduced motion. */
    private static final long STILL_HOLD_MS = 4000;
    /** Where the finger's swipe starts, as a share of the viewer's height. */
    private static final float FINGER_BOTTOM_FRACTION = 0.68f;

    private static final String KEY_SHOWN = "browser_express_viewer_swipe_hint_shown";
    private static final String KEY_LEARNED = "browser_express_viewer_swipe_hint_learned";

    private static final int ARMED = 0;
    private static final int SHOWING = 1;
    /** Shown, or cut short, in this viewer. */
    private static final int DONE = 2;

    private final FrameLayout mRoot;
    private final Context mContext;
    private final @Nullable String mPostId;
    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private final WalkthroughOverlay mLayer;
    private int mState = ARMED;
    private boolean mPlaying;
    private boolean mSuppressed;
    private @Nullable View mLabel;
    private @Nullable View mFinger;
    private @Nullable View mTrail;
    private @Nullable ValueAnimator mNudge;

    private final Runnable mShow = this::show;
    private final Runnable mFinish = () -> stop(true);

    /**
     * @param root the viewer's root, which the hint lifts as the reader's swipe would.
     * @param postId the post, for the analytics event.
     */
    public ViewerSwipeHint(FrameLayout root, @Nullable String postId) {
        mRoot = root;
        mContext = root.getContext();
        mPostId = postId;
        // Over everything in the viewer. It keeps no touch, only notes one going by.
        mLayer = new WalkthroughOverlay(mContext, false);
        mLayer.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        mLayer.addTapZone(new RectF(-Float.MAX_VALUE, -Float.MAX_VALUE, Float.MAX_VALUE,
                Float.MAX_VALUE), this::onReaderTouch);
        if (!isDue()) {
            mState = DONE;
            return;
        }
        root.addView(mLayer, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
    }

    private static SharedPreferences prefs() {
        return ContextUtils.getAppSharedPreferences();
    }

    /** Whether the next viewer gets the hint. */
    private static boolean isDue() {
        return !prefs().getBoolean(KEY_LEARNED, false) && prefs().getInt(KEY_SHOWN, 0) < TIMES;
    }

    /** The reader swiped a viewer away to the takes: they know, so no more hints. */
    public static void onSwipedAway() {
        prefs().edit().putBoolean(KEY_LEARNED, true).apply();
    }

    /** QA replay of the walkthrough brings the hint back too. */
    static void resetForQa() {
        prefs().edit().remove(KEY_SHOWN).remove(KEY_LEARNED).apply();
    }

    /** Whether the video is playing; the hint comes a moment after it starts. */
    public void setPlaying(boolean playing) {
        mPlaying = playing;
        if (mState != ARMED) return;
        if (playing) {
            schedule();
        } else {
            mHandler.removeCallbacks(mShow);
        }
    }

    /** Landscape full screen (true) has no hint; one showing goes at once. */
    public void setSuppressed(boolean suppressed) {
        mSuppressed = suppressed;
        if (suppressed) {
            if (mState == SHOWING) stop(false);
            mHandler.removeCallbacks(mShow);
        } else if (mState == ARMED && mPlaying) {
            schedule();
        }
    }

    /** A finger came down anywhere in the viewer. */
    public void onReaderTouch() {
        if (mState == SHOWING) {
            // Let go before the reader's drag reads the page's position.
            stop(false);
        } else if (mState == ARMED && mPlaying) {
            // Busy with the video (a tap, the timeline): the hint waits until they stop.
            schedule();
        }
    }

    /**
     * The viewer went out of sight (the app went away). A hint showing goes for good; one still
     * waiting comes once the video plays again.
     */
    public void pause() {
        mPlaying = false;
        stop(false);
    }

    /** The viewer's view is going: the hint goes, and this viewer doesn't get it again. */
    public void destroy() {
        stop(false);
        mState = DONE;
        mHandler.removeCallbacksAndMessages(null);
        if (mLayer.getParent() == mRoot) mRoot.removeView(mLayer);
    }

    private void schedule() {
        mHandler.removeCallbacks(mShow);
        if (!mSuppressed) mHandler.postDelayed(mShow, SHOW_DELAY_MS);
    }

    private void show() {
        if (mState != ARMED || mSuppressed || !mPlaying || !isDue()) return;
        if (!mLayer.isAttachedToWindow() || !mRoot.hasWindowFocus() || mLayer.getHeight() == 0) {
            // Something is over the viewer (a menu, the share sheet), or it isn't laid out yet.
            schedule();
            return;
        }
        mState = SHOWING;
        int shown = prefs().getInt(KEY_SHOWN, 0) + 1;
        prefs().edit().putInt(KEY_SHOWN, shown).apply();
        PostHogUtil.capture(PostHogEventKeys.VIEWER_SWIPE_HINT_SHOWN, "count", shown, "post_id",
                mPostId == null ? "" : mPostId);

        float width = mLayer.getWidth();
        float height = mLayer.getHeight();
        float fingerSize = dp(36);
        float travel = dp(WalkthroughMotion.S4_FINGER_TRAVEL_DP);
        float drift = dp(10);
        float x = (width - fingerSize) / 2f;
        float fingerBottom = height * FINGER_BOTTOM_FRACTION;

        // As in step 4: the trail grows up from the finger's start as it swipes.
        mTrail = WalkthroughShapes.newFingerTrail(mContext, 120f);
        mFinger = WalkthroughShapes.newTouchDot(mContext, 36f, 0.7f);
        mLayer.place(mTrail, x + (fingerSize - dp(4)) / 2f, fingerBottom - dp(18) - dp(120),
                Math.round(dp(4)), Math.round(dp(120)));
        mLayer.place(mFinger, x, fingerBottom - fingerSize, Math.round(fingerSize),
                Math.round(fingerSize));
        mTrail.setPivotY(dp(120));
        mTrail.setPivotX(dp(2));

        // The label sits above where the swipe ends, centred.
        View label = LayoutInflater.from(mContext)
                             .inflate(R.layout.browser_express_walkthrough_label, mLayer, false);
        WalkthroughCardFrame frame = (WalkthroughCardFrame) label;
        frame.configure(false, true, 16f, 0);
        // Nothing above it to point at.
        label.findViewById(R.id.walkthrough_caret).setVisibility(View.GONE);
        TextView title = label.findViewById(R.id.walkthrough_title);
        TextView line = label.findViewById(R.id.walkthrough_line);
        title.setText(R.string.browser_express_viewer_swipe_hint_title);
        line.setText(R.string.browser_express_viewer_swipe_hint_line);
        frame.measure(
                View.MeasureSpec.makeMeasureSpec(Math.round(width), View.MeasureSpec.AT_MOST),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED));
        float cardBottom = fingerBottom - fingerSize - travel - drift - dp(24);
        float frameTop = cardBottom - (frame.getMeasuredHeight() - frame.getPaddingBottom());
        mLayer.place(label, (width - frame.getMeasuredWidth()) / 2f, frameTop,
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        mLabel = label;
        View card = label.findViewById(R.id.walkthrough_card);
        card.setContentDescription(title.getText() + ". " + line.getText());
        card.announceForAccessibility(card.getContentDescription());
        WalkthroughMotion.fadeIn(label, 0, WalkthroughMotion.S4_LABEL_IN_MS, dp(6));

        if (WalkthroughMotion.reducedMotion()) {
            // A still hint: the finger part-way up its swipe, its trail drawn below it.
            mFinger.setAlpha(0.95f);
            mFinger.setTranslationY(-travel / 2f);
            mTrail.setScaleY(0.5f);
            mTrail.setAlpha(1f);
            mHandler.postDelayed(mFinish, STILL_HOLD_MS);
            return;
        }
        mFinger.setAlpha(0f);
        mTrail.setScaleY(0f);
        float lift = dp(WalkthroughMotion.S4_LIFT_DP);
        float overshoot = dp(WalkthroughMotion.S4_OVERSHOOT_DP);
        ValueAnimator nudge = ValueAnimator.ofFloat(0f, 1f);
        nudge.setDuration(WalkthroughMotion.S4_NUDGE_MS);
        nudge.setRepeatCount(CYCLES - 1);
        nudge.setInterpolator(new LinearInterpolator());
        nudge.setStartDelay(WalkthroughMotion.S4_LABEL_IN_MS);
        nudge.addUpdateListener(a -> {
            float t = (float) a.getAnimatedValue();
            applyLift(WalkthroughMotion.nudgeLift(t, lift, overshoot));
            if (mFinger == null || mTrail == null) return;
            WalkthroughMotion.nudgeFinger(mFinger, mTrail, t, travel, drift);
        });
        nudge.addListener(new AnimatorListenerAdapter() {
            private boolean mCancelled;

            @Override
            public void onAnimationCancel(Animator animation) {
                mCancelled = true;
            }

            @Override
            public void onAnimationEnd(Animator animation) {
                if (mNudge == animation) mNudge = null;
                if (!mCancelled) stop(true);
            }
        });
        mNudge = nudge;
        nudge.start();
    }

    /**
     * Lifts the viewer by {@code y} (negative is up) to show what is under it, as the reader's
     * swipe does, while the hint's own pieces stay where they are on screen.
     */
    private void applyLift(float y) {
        mRoot.setTranslationY(y);
        mLayer.setTranslationY(-y);
    }

    /** Ends the hint in this viewer: faded out once it has run, at once when cut short. */
    private void stop(boolean animated) {
        mHandler.removeCallbacks(mShow);
        mHandler.removeCallbacks(mFinish);
        if (mState != SHOWING) return;
        mState = DONE;
        ValueAnimator nudge = mNudge;
        mNudge = null;
        if (nudge != null) nudge.cancel();
        applyLift(0f);
        removeSoon(mLabel, animated);
        removeSoon(mFinger, animated);
        removeSoon(mTrail, animated);
        mLabel = null;
        mFinger = null;
        mTrail = null;
    }

    private void removeSoon(@Nullable View view, boolean animated) {
        if (view == null) return;
        Runnable remove = () -> {
            if (view.getParent() instanceof ViewGroup) {
                ((ViewGroup) view.getParent()).removeView(view);
            }
        };
        if (animated) {
            WalkthroughMotion.fadeOut(view, WalkthroughMotion.S4_END_FADE_MS, remove);
        } else {
            view.animate().cancel();
            remove.run();
        }
    }

    private float dp(float value) {
        return WalkthroughMotion.dp(mContext, value);
    }
}
