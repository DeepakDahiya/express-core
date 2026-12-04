/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.Animator;
import android.animation.AnimatorListenerAdapter;
import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.RenderEffect;
import android.graphics.Shader;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewAnimationUtils;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.activity.ComponentActivity;
import androidx.activity.OnBackPressedCallback;
import androidx.annotation.Nullable;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import androidx.core.widget.NestedScrollView;

import org.chromium.chrome.R;
import org.chromium.chrome.browser.app.BraveActivity;

import java.lang.ref.WeakReference;
import java.util.List;

/**
 * A social search results page (handoff spec/00–06): a full-screen UGC surface over the website
 * that opens from the floating Comments button as an expanding circle and closes back into it.
 *
 * <p>Layout: the fixed 96dp ink top bar (Back + the read-only search field) over a scroll of the
 * case's hero on ink and the warm-white sheet of Home cards. Which hero is shown comes from the
 * answer's {@code searchCase}: {@link NoMatchHero} (cases 3 and 4), {@link CompiledHero} (case
 * 1) or {@link ExactPostHero} (case 2, which plays its intro first).
 *
 * <p>Before the answer is in, the page shows the quoted search and fades the content in when it
 * lands; after 8 s it offers "Couldn't load reactions" (or "You're offline") and Retry (08).
 */
public final class SearchResultsPage extends FrameLayout {
    /** What the page tells the website side (the Comments button). */
    public interface Host {
        /** The Comments button's centre in window pixels: the circle opens and closes there. */
        int[] buttonCenter();

        /** The page is gone (Back, or after a send). */
        void onResultsClosed();

        /**
         * The user sent the first take of a new conversation on this search. The composer is gone
         * and the page is closing into the button; play "your reaction lives here" with
         * {@code take}.
         */
        void onConversationSent(TakePreview take);

        /** That take didn't post: revert the button and offer Retry on the website. */
        void onConversationFailed(Runnable retry);

        /** The server has that take: the search now resolves to its post. */
        void onConversationPosted(String postId);
    }

    /** The take the lives-here card shows (07 · 2). */
    public static final class TakePreview {
        public final String handle;
        public final @Nullable String face;
        public final String text;
        /** A picked photo or video's still, local; null for text and voice notes. */
        public final @Nullable String mediaUri;

        public TakePreview(String handle, @Nullable String face, String text,
                @Nullable String mediaUri) {
            this.handle = handle;
            this.face = face;
            this.text = text;
            this.mediaUri = mediaUri;
        }
    }

    /** One case's hero, built for a page. */
    public interface Case {
        View view();

        /** Plays the case's arrival once the page has opened (or at once with reduced motion). */
        void arrive();

        /** The page is closing: stop loops and players. */
        default void release() {}
    }

    private static final long LOAD_TIMEOUT_MS = 8000;
    private static WeakReference<SearchResultsPage> sOpen = new WeakReference<>(null);

    private final Activity mActivity;
    private final Host mHost;
    private final String mQuery;
    private @Nullable SearchUgc mResult;
    private @Nullable Case mCase;

    private final FrameLayout mTopBar;
    private final LinearLayout mTopRow;
    private final ImageView mBack;
    private final SearchGlyph mBarGlyph;
    private final ImageView mBarGlyphView;
    private final NestedScrollView mScroll;
    private final LinearLayout mColumn;
    private final FrameLayout mHeroSlot;
    private final SearchSheet mSheet;
    private final FrameLayout mOverlays;
    private @Nullable View mWaiting;

    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private final Runnable mLoadTimeout = this::showLoadFailure;
    private final OnBackPressedCallback mBackCallback;
    private int mTopInset;
    private boolean mClosing;
    private boolean mOpened;
    private @Nullable Boolean mLightStatusBarsBefore;

    // ---------------------------------------------------------------------------------------------
    // Opening and closing
    // ---------------------------------------------------------------------------------------------

    /**
     * Opens the page for {@code query} over {@code activity}'s content. {@code result} is the
     * answer when the button already has it; otherwise the page loads it.
     */
    public static SearchResultsPage open(
            Activity activity, Host host, String query, @Nullable SearchUgc result) {
        SearchResultsPage open = sOpen.get();
        if (open != null) open.removeNow();
        SearchResultsPage page = new SearchResultsPage(activity, host, query);
        ViewGroup content = activity.findViewById(android.R.id.content);
        content.addView(page, new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        sOpen = new WeakReference<>(page);
        page.reveal();
        if (result != null) {
            page.setResult(result);
        } else {
            page.load();
        }
        return page;
    }

    /** The page on screen, if any. */
    public static @Nullable SearchResultsPage current() {
        return sOpen.get();
    }

    private SearchResultsPage(Activity activity, Host host, String query) {
        super(activity);
        mActivity = activity;
        mHost = host;
        mQuery = query;
        Context context = activity;
        setBackgroundColor(SearchStyle.INK);
        setClickable(true);
        setFocusable(true);

        // The scroll: hero on ink, then the sheet. Its top padding is the top bar's height.
        mScroll = new NestedScrollView(context);
        mScroll.setFillViewport(true);
        mScroll.setClipToPadding(false);
        mColumn = new LinearLayout(context);
        mColumn.setOrientation(LinearLayout.VERTICAL);
        mHeroSlot = new FrameLayout(context);
        mColumn.addView(mHeroSlot, new LinearLayout.LayoutParams(
                LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT));
        mSheet = new SearchSheet(context);
        mSheet.setVisibility(GONE);
        mColumn.addView(mSheet, SearchSheet.overlapParams(context));
        // The sheet's warm white runs to the bottom of short pages.
        View filler = new View(context);
        filler.setBackgroundColor(SearchStyle.WARM_WHITE);
        mColumn.addView(filler, new LinearLayout.LayoutParams(LayoutParams.MATCH_PARENT, 0, 1f));
        mScroll.addView(mColumn, new LayoutParams(LayoutParams.MATCH_PARENT,
                LayoutParams.WRAP_CONTENT));
        addView(mScroll, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));

        // Top bar: 96 tall on the reference phone (status bar + 52), children bottom-aligned,
        // padding 0 12 8 4, gap 4.
        mTopBar = new FrameLayout(context);
        mTopBar.setBackgroundColor(SearchStyle.INK);
        mTopRow = new LinearLayout(context);
        mTopRow.setOrientation(LinearLayout.HORIZONTAL);
        mTopRow.setGravity(Gravity.CENTER_VERTICAL);
        mTopRow.setPadding(SearchStyle.dp(context, 4), 0, SearchStyle.dp(context, 12),
                SearchStyle.dp(context, 8));
        mBack = new ImageView(context);
        mBack.setImageDrawable(new BackArrow(SearchStyle.dp(context, 24)));
        mBack.setScaleType(ImageView.ScaleType.CENTER);
        mBack.setContentDescription(context.getString(R.string.browser_express_search_back));
        mBack.setBackground(new android.graphics.drawable.RippleDrawable(
                android.content.res.ColorStateList.valueOf(0x33FFFFFF), null, null));
        mBack.setOnClickListener(v -> close());
        int s44 = SearchStyle.dp(context, 44);
        mTopRow.addView(mBack, new LinearLayout.LayoutParams(s44, s44));

        LinearLayout field = new LinearLayout(context);
        field.setOrientation(LinearLayout.HORIZONTAL);
        field.setGravity(Gravity.CENTER_VERTICAL);
        field.setBackground(SearchStyle.round(SearchStyle.INK_RAISED, SearchStyle.dpf(context, 22)));
        field.setPadding(SearchStyle.dp(context, 14), 0, SearchStyle.dp(context, 14), 0);
        mBarGlyph = new SearchGlyph(SearchStyle.dp(context, 18), SearchStyle.GREY_EYEBROW, 2.2f);
        mBarGlyphView = new ImageView(context);
        mBarGlyphView.setImageDrawable(mBarGlyph);
        mBarGlyphView.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        int s18 = SearchStyle.dp(context, 18);
        field.addView(mBarGlyphView, new LinearLayout.LayoutParams(s18, s18));
        TextView queryView = new TextView(context);
        SearchStyle.type(queryView, 500, 15f, 20f, 0f);
        queryView.setTextColor(SearchStyle.WARM_WHITE);
        queryView.setSingleLine(true);
        queryView.setEllipsize(TextUtils.TruncateAt.END);
        queryView.setText(query);
        LinearLayout.LayoutParams queryParams =
                new LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f);
        queryParams.setMarginStart(SearchStyle.dp(context, 10));
        field.addView(queryView, queryParams);
        LinearLayout.LayoutParams fieldParams =
                new LinearLayout.LayoutParams(0, SearchStyle.dp(context, 44), 1f);
        fieldParams.setMarginStart(SearchStyle.dp(context, 4));
        mTopRow.addView(field, fieldParams);
        mTopBar.addView(mTopRow, new LayoutParams(LayoutParams.MATCH_PARENT,
                LayoutParams.WRAP_CONTENT, Gravity.BOTTOM));
        addView(mTopBar, new LayoutParams(LayoutParams.MATCH_PARENT, SearchStyle.dp(context, 96)));

        mOverlays = new FrameLayout(context);
        addView(mOverlays, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));

        mBackCallback = new OnBackPressedCallback(true) {
            @Override
            public void handleOnBackPressed() {
                close();
            }
        };
        if (activity instanceof ComponentActivity) {
            ((ComponentActivity) activity).getOnBackPressedDispatcher().addCallback(mBackCallback);
        }
        ViewCompat.setOnApplyWindowInsetsListener(this, (v, insets) -> {
            applyTopInset(insets.getInsets(WindowInsetsCompat.Type.statusBars()).top);
            return insets;
        });
        showWaiting();
    }

    private void applyTopInset(int top) {
        mTopInset = top;
        Context context = getContext();
        // 44 field + 8 below it; the reference's 96 is a 44dp status bar plus that. Without a
        // status bar under the page, keep 12dp above the field.
        int height = Math.max(top + SearchStyle.dp(context, 52), SearchStyle.dp(context, 64));
        ViewGroup.LayoutParams params = mTopBar.getLayoutParams();
        if (params.height != height) {
            params.height = height;
            mTopBar.setLayoutParams(params);
        }
        mScroll.setPadding(0, height, 0, 0);
    }

    /** The top bar's height: where content under it starts. */
    public int topBarHeight() {
        return mTopBar.getLayoutParams().height;
    }

    private void reveal() {
        setStatusBarsLight(false);
        if (!SearchStyle.motion()) {
            setAlpha(0f);
            animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS).withEndAction(this::onOpened);
            return;
        }
        setVisibility(INVISIBLE);
        post(() -> {
            if (!isAttachedToWindow()) return;
            int[] center = centerInPage();
            float end = (float) Math.hypot(Math.max(center[0], getWidth() - center[0]),
                    Math.max(center[1], getHeight() - center[1]));
            Animator circle = ViewAnimationUtils.createCircularReveal(
                    this, center[0], center[1], SearchStyle.dpf(getContext(), 24), end);
            circle.setDuration(SearchStyle.REVEAL_MS);
            circle.setInterpolator(SearchStyle.EASE_IN_OUT);
            circle.addListener(new AnimatorListenerAdapter() {
                @Override
                public void onAnimationEnd(Animator animation) {
                    onOpened();
                }
            });
            setVisibility(VISIBLE);
            circle.start();
        });
    }

    private void onOpened() {
        mOpened = true;
        if (mCase != null) mCase.arrive();
    }

    private int[] centerInPage() {
        int[] button = mHost.buttonCenter();
        int[] page = new int[2];
        getLocationInWindow(page);
        if (button == null) return new int[] {getWidth() / 2, getHeight()};
        return new int[] {button[0] - page[0], button[1] - page[1]};
    }

    /** Back: closes into the Comments button, back to the website. */
    public void close() {
        closeIntoButton(null);
    }

    /** Closes into the button (reverse circle), then runs {@code after}. */
    public void closeIntoButton(@Nullable Runnable after) {
        if (mClosing) return;
        mClosing = true;
        mBackCallback.remove();
        mHandler.removeCallbacksAndMessages(null);
        if (mCase != null) mCase.release();
        if (!SearchStyle.motion() || !isAttachedToWindow()) {
            animate().alpha(0f).setDuration(SearchStyle.REDUCED_MS)
                    .withEndAction(() -> finishClose(after));
            return;
        }
        int[] center = centerInPage();
        float start = (float) Math.hypot(Math.max(center[0], getWidth() - center[0]),
                Math.max(center[1], getHeight() - center[1]));
        Animator circle = ViewAnimationUtils.createCircularReveal(
                this, center[0], center[1], start, SearchStyle.dpf(getContext(), 24));
        circle.setDuration(SearchStyle.REVEAL_MS);
        circle.setInterpolator(SearchStyle.EASE_IN_OUT);
        circle.addListener(new AnimatorListenerAdapter() {
            @Override
            public void onAnimationEnd(Animator animation) {
                setVisibility(INVISIBLE);
                finishClose(after);
            }
        });
        circle.start();
    }

    private void finishClose(@Nullable Runnable after) {
        removeNow();
        if (after != null) after.run();
    }

    private void removeNow() {
        mBackCallback.remove();
        mHandler.removeCallbacksAndMessages(null);
        if (mCase != null && !mClosing) mCase.release();
        restoreStatusBars();
        ViewGroup parent = (ViewGroup) getParent();
        if (parent != null) parent.removeView(this);
        if (sOpen.get() == this) sOpen.clear();
        mHost.onResultsClosed();
    }

    private void setStatusBarsLight(boolean light) {
        WindowInsetsControllerCompat controller = WindowCompat.getInsetsController(
                mActivity.getWindow(), mActivity.getWindow().getDecorView());
        if (mLightStatusBarsBefore == null) {
            mLightStatusBarsBefore = controller.isAppearanceLightStatusBars();
        }
        controller.setAppearanceLightStatusBars(light);
    }

    private void restoreStatusBars() {
        if (mLightStatusBarsBefore == null) return;
        WindowCompat.getInsetsController(mActivity.getWindow(), mActivity.getWindow().getDecorView())
                .setAppearanceLightStatusBars(mLightStatusBarsBefore);
        mLightStatusBarsBefore = null;
    }

    // ---------------------------------------------------------------------------------------------
    // Data
    // ---------------------------------------------------------------------------------------------

    private void load() {
        showWaiting();
        mHandler.removeCallbacks(mLoadTimeout);
        mHandler.postDelayed(mLoadTimeout, LOAD_TIMEOUT_MS);
        SearchUgcClient.get().load(mQuery, new SearchUgcClient.LoadCallback() {
            @Override
            public void onLoaded(SearchUgc result) {
                if (mClosing || !isAttachedToWindow()) return;
                mHandler.removeCallbacks(mLoadTimeout);
                setResult(result);
            }

            @Override
            public void onFailed(boolean offline) {
                if (mClosing) return;
                mHandler.removeCallbacks(mLoadTimeout);
                showFailure(offline);
            }

            @Override
            public void onDisabled() {
                if (mClosing) return;
                mHandler.removeCallbacks(mLoadTimeout);
                // AI search was switched off: back to the website, then the page's own comments.
                closeIntoButton(SearchResultsPage::openPageComments);
            }
        });
    }

    private static void openPageComments() {
        try {
            BraveActivity.getBraveActivity().showCommentsBottomSheet();
        } catch (BraveActivity.BraveActivityNotFoundException e) {
            // No activity to show them in.
        }
    }

    /** Builds the page for {@code result}: the case's hero, then its sheet. */
    public void setResult(SearchUgc result) {
        mResult = result;
        mHandler.removeCallbacks(mLoadTimeout);
        boolean hit = result.isHit();
        mBarGlyph.setColor(hit ? SearchStyle.WASABI : SearchStyle.GREY_EYEBROW);
        mHeroSlot.removeAllViews();
        mWaiting = null;
        Context context = getContext();
        switch (result.searchCase) {
            case SearchUgc.EXACT:
                mCase = ExactPostHero.create(this, result);
                mSheet.bind(context.getString(R.string.browser_express_search_more_on),
                        hashtagTitle(result.exactPost != null
                                        ? result.exactPost.getHashtag() : null),
                        result.morePosts, null);
                break;
            case SearchUgc.COMPILED:
                mCase = CompiledHero.create(this, result);
                mSheet.bind(context.getString(R.string.browser_express_search_more_on),
                        hashtagTitle(result.topicHashtag), result.morePosts, null);
                break;
            case SearchUgc.PARTIAL:
                mCase = NoMatchHero.create(this, result);
                mSheet.bind(null,
                        context.getString(result.partialPosts.size() == 1
                                        ? R.string.browser_express_search_partial_one
                                        : R.string.browser_express_search_partial_many),
                        result.partialPosts, result.matchedWords);
                break;
            default:
                mCase = NoMatchHero.create(this, result);
                mSheet.bind(context.getString(R.string.browser_express_search_something_else),
                        context.getString(R.string.browser_express_search_hot_on_ugc),
                        result.trending, null);
                break;
        }
        mHeroSlot.addView(mCase.view());
        mSheet.setVisibility(VISIBLE);
        if (result.isHit()) {
            // Opening the results clears the unseen dot; the next count-up starts from here.
            SearchUgcClient.get().reportSeen(mQuery, result.total,
                    result.exactPost != null ? result.exactPost.getId() : null, 0);
        }
        if (mOpened) {
            mCase.view().setAlpha(0f);
            mCase.view().animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS);
            mCase.arrive();
        }
    }

    /** The sheet's cards rise in; each case says when (see SearchSheet#arrive). */
    public void sheetArrive(long delayMs) {
        mSheet.arrive(delayMs, 110, 520, 36);
    }

    private String hashtagTitle(@Nullable String hashtag) {
        if (hashtag == null || hashtag.isEmpty()) return "";
        return hashtag.startsWith("#") ? hashtag : "#" + hashtag;
    }

    /** Before the answer: the ink page with the quoted search, content fading in when it lands. */
    private void showWaiting() {
        mHeroSlot.removeAllViews();
        Context context = getContext();
        LinearLayout box = new LinearLayout(context);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(SearchStyle.dp(context, 18), SearchStyle.dp(context, 18),
                SearchStyle.dp(context, 18), SearchStyle.dp(context, 48));
        TextView title = new TextView(context);
        SearchStyle.heroTitle(title, false);
        title.setText(SearchStyle.quoted(mQuery));
        box.addView(title);
        mHeroSlot.addView(box);
        mWaiting = box;
        mSheet.setVisibility(GONE);
    }

    private void showLoadFailure() {
        showFailure(!Boolean.TRUE.equals(org.chromium.chrome.browser.InternetConnection
                .isNetworkAvailable(getContext())));
    }

    /** "Couldn't load reactions" (or "You're offline") and a Retry pill in the hero (08). */
    private void showFailure(boolean offline) {
        if (mResult != null) return;
        if (mWaiting == null) showWaiting();
        LinearLayout box = (LinearLayout) mWaiting;
        Context context = getContext();
        // Only one message at a time.
        while (box.getChildCount() > 1) box.removeViewAt(1);
        TextView message = new TextView(context);
        SearchStyle.type(message, 500, 14f, 19f, 0f);
        message.setTextColor(SearchStyle.GREY_EYEBROW);
        message.setText(offline ? R.string.browser_express_search_offline
                                : R.string.browser_express_search_load_failed);
        LinearLayout.LayoutParams messageParams = new LinearLayout.LayoutParams(
                LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT);
        messageParams.topMargin = SearchStyle.dp(context, 14);
        box.addView(message, messageParams);
        TextView retry = new TextView(context);
        SearchStyle.pill(retry, false);
        retry.setText(R.string.browser_express_search_retry);
        retry.setOnClickListener(v -> load());
        LinearLayout.LayoutParams retryParams = new LinearLayout.LayoutParams(
                LayoutParams.WRAP_CONTENT, SearchStyle.dp(context, 36));
        retryParams.topMargin = SearchStyle.dp(context, 14);
        box.addView(retry, retryParams);
        message.setAlpha(0f);
        retry.setAlpha(0f);
        message.animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS);
        retry.animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS);
    }

    // ---------------------------------------------------------------------------------------------
    // For the cases
    // ---------------------------------------------------------------------------------------------

    public Activity activity() {
        return mActivity;
    }

    public Host host() {
        return mHost;
    }

    public String query() {
        return mQuery;
    }

    public @Nullable SearchUgc result() {
        return mResult;
    }

    public SearchSheet sheet() {
        return mSheet;
    }

    public NestedScrollView scroll() {
        return mScroll;
    }

    public View topBar() {
        return mTopBar;
    }

    public ImageView backButton() {
        return mBack;
    }

    /** Adds a full-page layer above everything on the page (case 2's intro, a tile expanding). */
    public void addOverlay(View view) {
        mOverlays.addView(view, new LayoutParams(LayoutParams.MATCH_PARENT,
                LayoutParams.MATCH_PARENT));
    }

    public void removeOverlay(View view) {
        mOverlays.removeView(view);
    }

    /** Blurs the page (up to 10dp) under a composer; a no-op before Android 12. */
    public void setBlurred(boolean blurred) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return;
        float radius = SearchStyle.dpf(getContext(), 10);
        View content = mScroll;
        content.setRenderEffect(blurred
                        ? RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP)
                        : null);
        mTopBar.setRenderEffect(blurred
                        ? RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP)
                        : null);
    }

    public boolean isClosing() {
        return mClosing;
    }

    /** The match spans of the query (case 3's title), from the server, else found here. */
    public List<int[]> queryMatches() {
        if (mResult != null && !mResult.queryMatches.isEmpty()) return mResult.queryMatches;
        return SearchStyle.findMatches(mQuery, mResult != null ? mResult.matchedWords : null);
    }

    /** The top bar's back arrow: 24dp, warm white, 2dp stroke with round caps. */
    private static final class BackArrow extends android.graphics.drawable.Drawable {
        private final int mSize;
        private final Paint mPaint = new Paint(Paint.ANTI_ALIAS_FLAG);

        BackArrow(int size) {
            mSize = size;
            mPaint.setStyle(Paint.Style.STROKE);
            mPaint.setStrokeCap(Paint.Cap.ROUND);
            mPaint.setStrokeJoin(Paint.Join.ROUND);
            mPaint.setColor(SearchStyle.WARM_WHITE);
        }

        @Override
        public void draw(Canvas canvas) {
            android.graphics.Rect b = getBounds();
            float s = b.width() / 24f;
            mPaint.setStrokeWidth(2f * s);
            canvas.drawLine(b.left + 19 * s, b.top + 12 * s, b.left + 5 * s, b.top + 12 * s, mPaint);
            canvas.drawLine(b.left + 12 * s, b.top + 5 * s, b.left + 5 * s, b.top + 12 * s, mPaint);
            canvas.drawLine(b.left + 12 * s, b.top + 19 * s, b.left + 5 * s, b.top + 12 * s, mPaint);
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
}
