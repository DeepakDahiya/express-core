/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.animation.ValueAnimator;
import android.app.Activity;
import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Outline;
import android.graphics.drawable.GradientDrawable;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.HapticFeedbackConstants;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewOutlineProvider;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.Nullable;

import org.chromium.base.ContextUtils;
import org.chromium.chrome.R;
import org.chromium.chrome.browser.browser_express_config.BrowserExpressConfigUtil;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.browser_express_comments.CommentVideoFrames;
import org.chromium.chrome.browser.settings.PostHogUtil;
import org.chromium.chrome.browser.tab.Tab;
import org.chromium.ui.widget.Toast;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The floating bar's Comments button on a web search results page (handoff spec/02, 07 §2, 08).
 *
 * <p>On a default search engine's results page (not incognito) the pill switches to its search
 * form: 190dp wide with Home | divider | the Comments icon centred right of the divider, growing
 * to 222dp while it shows a number. What it shows comes from the search's answer
 * ({@link SearchUgcClient}):
 *
 * <ul>
 *   <li>case 1 or 2, fewer than 2 taps through the first-search fan: 3a ({@link SearchFanOverlay}),
 *       then the 6a settle counting from 0;
 *   <li>case 1 or 2 with new takes since the last visit: 6a, the count rolling up from where it
 *       was while takes fly in from the edges; a wasabi dot for the unseen ones;
 *   <li>case 1 or 2, a small topic or nothing new: quiet, the icon and number only;
 *   <li>case 3: a static count;
 *   <li>case 4 (and no answer at all): the app's own "add comment" state.
 * </ul>
 *
 * Animations start only once the page has painted and the answer is in; an answer later than
 * ~3 s after the paint shows the final state without animating. Tapping opens the results as a
 * {@link SearchResultsPage} growing out of the button; after a new conversation is started there
 * the button plays "your reaction lives here" ({@link LivesHereOverlay}).
 */
public final class SearchButtonController implements SearchResultsPage.Host {
    /** What the controller borrows from the toolbar's own pill logic. */
    public interface NormalBar {
        /** The pill's ordinary count badge for {@code count}; 0 is the "add comment" state. */
        void showNormalCount(int count);

        /** Hides the ordinary badge and "+" and stops the icon's wiggle. */
        void hideNormalBadges();

        /** Fetches the current page's own comment count, as on any other page. */
        void refreshPageCount();
    }

    /** An answer later than this after the first paint shows the final state, unanimated. */
    private static final long PAINT_WAIT_MS = 3000;
    /** No paint signal at all (a restored page, say): treat this long after entering as the paint. */
    private static final long PAINT_FALLBACK_MS = 3000;
    /** Fewer takes than this is a small topic: quiet, never the fan. */
    private static final int SMALL_TOPIC = 3;
    private static final int MAX_QUERY_CHARS = 200;
    private static final float BASE_WIDTH_DP = 190;
    private static final float GROWN_WIDTH_DP = 222;
    private static final long GLINT_EVERY_MS = 5000;
    private static final long GLINT_MS = 700;

    /** What the pill is showing. */
    private enum Look { NORMAL, ADD, PLAIN, NUMBER }

    private final Pill mPill;
    private final NormalBar mNormal;
    private final Handler mHandler = new Handler(Looper.getMainLooper());

    // The search on screen.
    private @Nullable String mQuery;
    private @Nullable SearchUgc mResult;
    private boolean mPainted;
    private long mPaintedAt;
    private boolean mDecided;
    private boolean mFanStarted;
    private boolean mEngagedReported;
    private final Runnable mPaintFallback = () -> onPaint(true);

    // What the pill shows.
    private Look mLook = Look.NORMAL;
    private int mShownCount;
    private int mShownNew;
    private boolean mShownWasabi;
    private boolean mShownDot;
    private boolean mGlintOn;
    private final Runnable mGlintTick = this::glintOnce;

    private @Nullable SearchFanOverlay mFan;
    private @Nullable Settle mSettle;
    private @Nullable LivesHereOverlay mLives;
    private @Nullable ValueAnimator mWidthAnimator;

    /** Conversations started here (search key → takes), shown until the server answers exact. */
    private final Map<String, Integer> mStarted = new HashMap<>();
    private @Nullable String mConversationQuery;
    private @Nullable LookState mBeforeLives;

    public SearchButtonController(View toolbarRoot, NormalBar normalBar) {
        mPill = new Pill(toolbarRoot);
        mNormal = normalBar;
        // The number beside the icon is part of the button.
        mPill.group.setOnClickListener(v -> mPill.section.performClick());
        mPill.group.setClickable(false);
    }

    // ---------------------------------------------------------------------------------------------
    // From the toolbar
    // ---------------------------------------------------------------------------------------------

    /** Search mode is on: the toolbar must not put its own page count on the pill. */
    public boolean isActive() {
        return mQuery != null;
    }

    /**
     * The tab or its URL changed (navigation, same-document update, tab switch, load end).
     * {@code painted}: the page is already on screen (not loading), so nothing waits for a paint.
     */
    public void onUrlChanged(@Nullable Tab tab, boolean painted) {
        String query = searchQueryOf(tab);
        if (query == null) {
            leaveSearch();
            return;
        }
        if (mQuery != null && SearchUgcClient.key(mQuery).equals(SearchUgcClient.key(query))) {
            // The same search (another results tab, a same-document update): nothing replays.
            return;
        }
        enterSearch(query);
        if (painted) onPaint(false);
    }

    /** The page reached its first visually non-empty paint (or finished loading). */
    public void onPaint(@Nullable Tab tab) {
        if (tab != null && searchQueryOf(tab) == null) return;
        onPaint(false);
    }

    /** The Comments button was tapped. Returns whether it opened the search results. */
    public boolean handleClick() {
        if (mQuery == null) return false;
        if (!BrowserExpressConfigUtil.isAiSearchEnabled()) {
            // Switched off since this search opened: the page's own comments, as anywhere else.
            switchOff();
            return false;
        }
        Activity activity = ContextUtils.activityFromContext(mPill.bar.getContext());
        if (activity == null) return false;
        if (mFanStarted && !mEngagedReported) {
            mEngagedReported = true;
            SearchUgcClient.get().reportEngaged();
        }
        if (mFan != null) {
            mFan.cutForOpen();
            mFan = null;
            // The fan's hand-over never comes: show where it would have settled, minus the dot.
            if (mResult != null) showNumber(mResult.total, 0, true, false, true);
        }
        if (mSettle != null) mSettle.finish();
        if (mLook == Look.NUMBER && mShownDot) {
            // The dot is "takes you haven't seen yet": opening the results sees them.
            showNumber(mShownCount, 0, mShownWasabi, false, mGlintOn);
        }
        String key = SearchUgcClient.key(mQuery);
        SearchUgc result = mResult;
        if (mStarted.containsKey(key)) {
            // A conversation started here: ask again, it may be the post's page by now.
            SearchUgcClient.get().invalidate(mQuery);
            result = null;
        }
        SearchResultsPage.open(activity, this, mQuery, result);
        return true;
    }

    public void destroy() {
        mHandler.removeCallbacksAndMessages(null);
        if (mFan != null) mFan.cancel();
        mFan = null;
        if (mSettle != null) mSettle.cancel();
        mSettle = null;
        if (mLives != null) mLives.cancel();
        mLives = null;
    }

    // ---------------------------------------------------------------------------------------------
    // SearchResultsPage.Host
    // ---------------------------------------------------------------------------------------------

    @Override
    public int[] buttonCenter() {
        int[] loc = new int[2];
        mPill.tile.getLocationInWindow(loc);
        return new int[] {loc[0] + mPill.tile.getWidth() / 2, loc[1] + mPill.tile.getHeight() / 2};
    }

    @Override
    public void onResultsClosed() {
        // Lives-here times itself from the send; nothing else waits for the page.
    }

    @Override
    public void onConversationSent(SearchResultsPage.TakePreview take) {
        SearchResultsPage page = SearchResultsPage.current();
        String query = page != null ? page.query() : mQuery;
        if (query == null) return;
        Activity activity = ContextUtils.activityFromContext(mPill.bar.getContext());
        if (activity == null) return;
        mConversationQuery = query;
        mStarted.put(SearchUgcClient.key(query), 1);
        mBeforeLives = snapshot();
        stopAnimations();
        if (mLives != null) mLives.cancel();
        mLives = new LivesHereOverlay(activity, this, mPill, take);
        mLives.start();
    }

    @Override
    public void onConversationFailed(Runnable retry) {
        if (mConversationQuery != null) mStarted.remove(SearchUgcClient.key(mConversationQuery));
        if (mLives != null) mLives.cancel();
        mLives = null;
        if (!BrowserExpressConfigUtil.isAiSearchEnabled()) {
            // Switched off on the server mid-post: Retry would only fail again.
            Context context = mPill.bar.getContext();
            Toast.makeText(context, R.string.browser_express_search_post_failed,
                    Toast.LENGTH_SHORT).show();
            switchOff();
            return;
        }
        // The button goes back to what it showed before the send.
        LookState before = mBeforeLives;
        if (before != null && isCurrentQuery(mConversationQuery)) restore(before);
        Activity activity = ContextUtils.activityFromContext(mPill.bar.getContext());
        if (activity == null) return;
        LivesHereOverlay.showFailure(activity, mPill, () -> {
            if (mConversationQuery != null) mStarted.put(SearchUgcClient.key(mConversationQuery), 1);
            if (isCurrentQuery(mConversationQuery)) showNumber(1, 0, true, false, false);
            retry.run();
        });
    }

    @Override
    public void onConversationPosted(String postId) {
        if (mConversationQuery != null) SearchUgcClient.get().invalidate(mConversationQuery);
    }

    /** Lives-here reached the button: it now shows "1" with the dot and a glint. */
    void onLivesHereLanded() {
        stopAnimations();
        mNormal.hideNormalBadges();
        mPill.setLive(true);
        mPill.group.setClickable(true);
        mLook = Look.NUMBER;
        mShownCount = 1;
        mShownNew = 1;
        mShownWasabi = true;
        mShownDot = true;
        applyDescription();
    }

    void onLivesHereDone() {
        mLives = null;
    }

    // ---------------------------------------------------------------------------------------------
    // The search's state
    // ---------------------------------------------------------------------------------------------

    private static @Nullable String searchQueryOf(@Nullable Tab tab) {
        // Switched off on the server (GET /v1/public/config enableAiSearch): no search mode.
        if (!BrowserExpressConfigUtil.isAiSearchEnabled()) return null;
        if (tab == null || tab.isIncognito() || tab.isNativePage() || tab.getUrl() == null
                || tab.getUrl().isEmpty()) {
            return null;
        }
        String query = PostHogUtil.defaultEngineSearchQuery(tab.getUrl());
        if (query == null) return null;
        query = query.trim().replaceAll("\\s+", " ");
        if (query.isEmpty()) return null;
        return query.length() > MAX_QUERY_CHARS ? query.substring(0, MAX_QUERY_CHARS) : query;
    }

    private boolean isCurrentQuery(@Nullable String query) {
        return query != null && mQuery != null
                && SearchUgcClient.key(query).equals(SearchUgcClient.key(mQuery));
    }

    private void enterSearch(String query) {
        stopAnimations();
        LivesHereOverlay.hideFailure();
        mQuery = query;
        mResult = null;
        mPainted = false;
        mDecided = false;
        mFanStarted = false;
        mEngagedReported = false;
        mHandler.removeCallbacks(mPaintFallback);
        mHandler.postDelayed(mPaintFallback, PAINT_FALLBACK_MS);
        mPill.enterSearchGeometry(BASE_WIDTH_DP);
        // Until the answer is in (and if it never comes) the button is "add comment".
        showAdd();
        SearchUgcClient.get().load(query, new SearchUgcClient.LoadCallback() {
            @Override
            public void onLoaded(SearchUgc result) {
                if (!isCurrentQuery(query)) return;
                mResult = result;
                maybeDecide();
            }

            @Override
            public void onFailed(boolean offline) {
                // Stays "add comment"; a tap opens the page, which retries.
            }

            @Override
            public void onDisabled() {
                if (isCurrentQuery(query)) switchOff();
            }
        });
    }

    /**
     * AI search is switched off (the server said so, or the config changed while on a search):
     * the button becomes the page's own comments with its own count.
     */
    private void switchOff() {
        if (mQuery == null) return;
        leaveSearch();
        mNormal.refreshPageCount();
    }

    private void leaveSearch() {
        if (mQuery == null) return;
        stopAnimations();
        LivesHereOverlay.hideFailure();
        if (mLives != null) mLives.cancel();
        mLives = null;
        mHandler.removeCallbacksAndMessages(null);
        mQuery = null;
        mResult = null;
        mGlintOn = false;
        mPill.showCount(false);
        mPill.setLive(false);
        mPill.setBob(1f);
        mPill.setHomeAlpha(1f);
        mPill.countGroup.animate().cancel();
        mPill.countGroup.setAlpha(1f);
        mPill.setCountReveal(1f);
        mPill.group.setClickable(false);
        mPill.exitSearchGeometry();
        mLook = Look.NORMAL;
        // The ordinary bar, "add comment" until the toolbar's fetch for the new page (no longer
        // gated) reports its count.
        mNormal.showNormalCount(0);
    }

    private void onPaint(boolean fallback) {
        if (mQuery == null || mPainted) return;
        mPainted = true;
        mPaintedAt = SystemClock.elapsedRealtime();
        mHandler.removeCallbacks(mPaintFallback);
        maybeDecide();
    }

    /** Paint and answer both in: animate, or show the final state if the answer came late. */
    private void maybeDecide() {
        if (mDecided || mResult == null || !mPainted) return;
        mDecided = true;
        boolean late = sincePaint() > PAINT_WAIT_MS;
        apply(mResult, !late && SearchStyle.motion() && mPill.isOnScreen());
    }

    private long sincePaint() {
        return SystemClock.elapsedRealtime() - mPaintedAt;
    }

    private void apply(SearchUgc r, boolean animate) {
        String key = SearchUgcClient.key(r.query.isEmpty() ? mQuery : r.query);
        Integer started = mStarted.get(key);
        if (started == null && mQuery != null) started = mStarted.get(SearchUgcClient.key(mQuery));
        if (started != null) {
            if (SearchUgc.EXACT.equals(r.searchCase) && r.total >= started) {
                mStarted.remove(key);
                if (mQuery != null) mStarted.remove(SearchUgcClient.key(mQuery));
            } else {
                // A small new conversation: its count, static.
                showNumber(started, 0, true, false, false);
                return;
            }
        }
        switch (r.searchCase) {
            case SearchUgc.NONE:
                showAdd();
                return;
            case SearchUgc.PARTIAL:
                if (r.total > 0) {
                    showNumber(r.total, 0, false, false, false);
                } else {
                    showAdd();
                }
                return;
            default:
                break;
        }
        if (r.total <= 0) {
            showAdd();
            return;
        }
        boolean small = r.total < SMALL_TOPIC;
        boolean hasNew = r.newSinceLastVisit > 0;
        if (small || !hasNew) {
            // Quiet: static icon and number, no dot, no glint.
            showNumber(r.total, 0, true, false, false);
            return;
        }
        if (!animate) {
            // Late or reduced motion: the final number and the dot, nothing moving.
            showNumber(r.total, r.newSinceLastVisit, true, true, false);
            return;
        }
        if (r.firstSearchEngagements < 2 && r.fanTakes.size() >= 3) {
            playFan(r);
        } else {
            // The reference's 6a goes live 300 ms after R (the results shown + 800 ms).
            playSettle(r, r.lastSeenTotal, Math.max(0, 800 - sincePaint()) + 300);
        }
    }

    private void playFan(SearchUgc r) {
        Activity activity = ContextUtils.activityFromContext(mPill.bar.getContext());
        if (activity == null) {
            showNumber(r.total, r.newSinceLastVisit, true, true, true);
            return;
        }
        mFanStarted = true;
        showPlain();
        mFan = new SearchFanOverlay(activity, mPill, r, new SearchFanOverlay.Listener() {
            @Override
            public void onOpenTapped() {
                mPill.section.performClick();
            }

            @Override
            public void onLive() {
                // The cards are gulped: settle into 6a, counting from 0.
                playSettle(r, 0, 0);
            }

            @Override
            public void onDone() {
                mFan = null;
            }
        });
        mFan.start(sincePaint());
    }

    private void playSettle(SearchUgc r, int from, long delayMs) {
        Activity activity = ContextUtils.activityFromContext(mPill.bar.getContext());
        if (activity == null || !SearchStyle.motion()) {
            showNumber(r.total, r.newSinceLastVisit, true, true, false);
            return;
        }
        if (mSettle != null) mSettle.cancel();
        mSettle = new Settle(activity, r, from, Math.max(0, r.newSinceLastVisit));
        mSettle.start(delayMs);
    }

    private void stopAnimations() {
        if (mFan != null) mFan.cancel();
        mFan = null;
        if (mSettle != null) mSettle.cancel();
        mSettle = null;
        if (mWidthAnimator != null) mWidthAnimator.cancel();
        mWidthAnimator = null;
        stopGlint();
        mPill.setBob(1f);
        mPill.setHomeAlpha(1f);
    }

    // ---------------------------------------------------------------------------------------------
    // What the pill shows
    // ---------------------------------------------------------------------------------------------

    /** The app's "add comment" state, in the search geometry (190dp). */
    private void showAdd() {
        stopGlint();
        mLook = Look.ADD;
        mShownCount = 0;
        mShownDot = false;
        mShownWasabi = false;
        mPill.showCount(false);
        mPill.setLive(false);
        mPill.group.setClickable(false);
        animateWidth(BASE_WIDTH_DP, SearchStyle.REDUCED_MS);
        mNormal.showNormalCount(0);
    }

    /** The plain icon before the fan: no badge, no number. */
    private void showPlain() {
        stopGlint();
        mLook = Look.PLAIN;
        mNormal.hideNormalBadges();
        mPill.showCount(false);
        mPill.setLive(false);
        animateWidth(BASE_WIDTH_DP, SearchStyle.REDUCED_MS);
    }

    /**
     * The icon and {@code count}: wasabi-filled when {@code wasabi} (a hit), with the unseen dot
     * and the 5 s glint when asked. Static: no count-up.
     */
    private void showNumber(int count, int unseen, boolean wasabi, boolean dot, boolean glint) {
        mLook = Look.NUMBER;
        mShownCount = count;
        mShownNew = dot ? unseen : 0;
        mShownWasabi = wasabi;
        mShownDot = dot;
        mNormal.hideNormalBadges();
        mPill.setLive(wasabi);
        mPill.count.setText(SearchStyle.count(count));
        mPill.count.setAlpha(1f);
        mPill.count.setTranslationX(0f);
        mPill.dot.setVisibility(dot ? View.VISIBLE : View.GONE);
        mPill.dot.setScaleX(1f);
        mPill.dot.setScaleY(1f);
        mPill.dot.setAlpha(1f);
        boolean wasShown = mPill.countGroup.getVisibility() == View.VISIBLE;
        mPill.showCount(true);
        mPill.setCountReveal(1f);
        if (!wasShown) {
            // A static number crossfades in (200 ms); nothing counts.
            mPill.countGroup.setAlpha(0f);
            mPill.countGroup.animate().alpha(1f).setDuration(SearchStyle.REDUCED_MS).start();
        }
        mPill.group.setClickable(true);
        animateWidth(GROWN_WIDTH_DP, SearchStyle.REDUCED_MS);
        applyDescription();
        if (glint) {
            startGlint(0);
        } else {
            stopGlint();
        }
    }

    private void applyDescription() {
        Context context = mPill.section.getContext();
        String takes = SearchStyle.count(mShownCount);
        mPill.section.setContentDescription(mShownDot && mShownNew > 0
                        ? context.getString(R.string.browser_express_search_button_description,
                                takes, SearchStyle.count(mShownNew))
                        : context.getString(R.string.browser_express_search_button_description_static,
                                takes));
    }

    private void animateWidth(float targetDp, long durationMs) {
        if (mWidthAnimator != null) mWidthAnimator.cancel();
        mWidthAnimator = null;
        float from = mPill.widthDp();
        if (!SearchStyle.motion() || Math.abs(from - targetDp) < 0.5f
                || !mPill.bar.isLaidOut()) {
            mPill.setWidthDp(targetDp);
            return;
        }
        ValueAnimator grow = ValueAnimator.ofFloat(from, targetDp);
        grow.setDuration(durationMs);
        grow.setInterpolator(SearchStyle.EASE_OUT);
        grow.addUpdateListener(a -> mPill.setWidthDp((float) a.getAnimatedValue()));
        grow.start();
        mWidthAnimator = grow;
    }

    /** Widens the bar to its number width; used by lives-here. */
    void growBar(long durationMs) {
        if (mWidthAnimator != null) mWidthAnimator.cancel();
        ValueAnimator grow = ValueAnimator.ofFloat(mPill.widthDp(), GROWN_WIDTH_DP);
        grow.setDuration(durationMs);
        grow.setInterpolator(SearchStyle.EASE_OUT);
        grow.addUpdateListener(a -> mPill.setWidthDp((float) a.getAnimatedValue()));
        grow.start();
        mWidthAnimator = grow;
    }

    /** A soft glint over the icon now (after {@code delayMs}) and every 5 s after. */
    void startGlint(long delayMs) {
        mGlintOn = true;
        mHandler.removeCallbacks(mGlintTick);
        if (!SearchStyle.motion()) return;
        mHandler.postDelayed(mGlintTick, delayMs);
    }

    private void stopGlint() {
        mGlintOn = false;
        mHandler.removeCallbacks(mGlintTick);
        mPill.glint.animate().cancel();
        mPill.glintClip.setVisibility(View.GONE);
    }

    private void glintOnce() {
        if (!mGlintOn || !mPill.bar.isAttachedToWindow()) return;
        // Keep the beat but skip the pass while the bar is scrolled away or covered.
        if (mPill.bar.isShown() && SearchResultsPage.current() == null) mPill.glintOnce(GLINT_MS);
        mHandler.postDelayed(mGlintTick, GLINT_EVERY_MS);
    }

    /** What the button showed, to put back after a failed send. */
    private static final class LookState {
        final Look look;
        final int count;
        final int unseen;
        final boolean wasabi;
        final boolean dot;
        final boolean glint;

        LookState(Look look, int count, int unseen, boolean wasabi, boolean dot, boolean glint) {
            this.look = look;
            this.count = count;
            this.unseen = unseen;
            this.wasabi = wasabi;
            this.dot = dot;
            this.glint = glint;
        }
    }

    private LookState snapshot() {
        return new LookState(mLook, mShownCount, mShownNew, mShownWasabi, mShownDot, mGlintOn);
    }

    private void restore(LookState state) {
        mPill.setBob(1f);
        switch (state.look) {
            case NUMBER:
                showNumber(state.count, state.unseen, state.wasabi, state.dot, state.glint);
                break;
            case PLAIN:
                showPlain();
                break;
            case ADD:
                showAdd();
                break;
            default:
                break;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // 6a · the settle: count-up, fly-ins, bumps, dot, glint
    // ---------------------------------------------------------------------------------------------

    /**
     * The reference's 6a: from "live" the bar widens 190 → 222 over 900 ms while the number fades
     * in from 8dp right; the number counts from {@code from} to the total between 300 and 1390 ms;
     * six real takes, faces and emoji fly in from the screen edges (one every 150 ms, 560 ms each,
     * arcing up 34dp and shrinking), each bumping the icon (8%, the last 15% with a haptic tick);
     * the glint starts when the last has landed and repeats every 5 s.
     */
    private final class Settle {
        private static final long LIVE_TO_COUNT_MS = 300;
        private static final long COUNT_MS = 1090;
        private static final long GROW_MS = 900;
        private static final long FLY_FIRST_MS = 80;
        private static final long FLY_EVERY_MS = 150;
        private static final long FLY_MS = 560;

        private final Activity mActivity;
        private final SearchUgc mR;
        private final int mFrom;
        private final int mUnseen;
        private final List<View> mParticles = new ArrayList<>();
        private final List<float[]> mStarts = new ArrayList<>();
        private @Nullable FrameLayout mLayer;
        private @Nullable ValueAnimator mClock;
        private boolean mHapticDone;
        private boolean mBumping;
        private final float mStartWidth;

        Settle(Activity activity, SearchUgc r, int from, int unseen) {
            mActivity = activity;
            mR = r;
            mFrom = Math.max(0, Math.min(from, r.total));
            mUnseen = unseen;
            mStartWidth = mPill.widthDp();
        }

        void start(long delayMs) {
            if (mWidthAnimator != null) mWidthAnimator.cancel();
            mWidthAnimator = null;
            mLook = Look.NUMBER;
            mShownCount = mR.total;
            mShownNew = mUnseen;
            mShownWasabi = true;
            mShownDot = mUnseen > 0;
            mNormal.hideNormalBadges();
            mPill.setLive(true);
            mPill.count.setText(SearchStyle.count(mFrom));
            mPill.count.setAlpha(0f);
            mPill.dot.setVisibility(mShownDot ? View.VISIBLE : View.GONE);
            mPill.dot.setAlpha(0f);
            mPill.countGroup.animate().cancel();
            mPill.countGroup.setAlpha(1f);
            mPill.showCount(true);
            mPill.setCountReveal(0f);
            mPill.group.setClickable(true);
            applyDescription();
            mLayer = Overlays.topLayer(mActivity);
            buildParticles();
            long total = FLY_FIRST_MS + 5 * FLY_EVERY_MS + FLY_MS + 260;
            ValueAnimator clock = ValueAnimator.ofFloat(0f, total);
            clock.setDuration(total);
            clock.setStartDelay(delayMs);
            clock.setInterpolator(null);
            clock.addUpdateListener(a -> frame((float) a.getAnimatedValue()));
            clock.addListener(new android.animation.AnimatorListenerAdapter() {
                @Override
                public void onAnimationEnd(android.animation.Animator animation) {
                    if (mSettle == Settle.this) finish();
                }
            });
            mClock = clock;
            clock.start();
        }

        private void buildParticles() {
            if (mLayer == null) return;
            Context context = mActivity;
            int[] center = Overlays.centerIn(mLayer, mPill.tile);
            float w = mLayer.getWidth() > 0 ? mLayer.getWidth()
                                              : context.getResources().getDisplayMetrics().widthPixels;
            float edge = SearchStyle.dpf(context, 14);
            // The reference's six: thumb, emoji, face, thumb, emoji, face; alternating edges, at
            // these heights above the button.
            float[] rise = {157, 197, 77, 107, 217, 47};
            List<Comment> media = new ArrayList<>();
            for (Comment take : mR.fanTakes) if (take.hasVisualMedia()) media.add(take);
            for (Comment take : mR.streamTakes()) {
                if (media.size() >= 2) break;
                if (take.hasVisualMedia() && !media.contains(take)) media.add(take);
            }
            List<String> faces = new ArrayList<>();
            for (SearchUgc.Avatar a : mR.buttonAvatars) faces.add(a.face());
            for (Comment take : mR.fanTakes) {
                String face = SearchUgc.faceOf(take);
                if (face != null && !faces.contains(face)) faces.add(face);
            }
            List<String> emoji = Overlays.emojiOf(mR.fanTakes.isEmpty() ? mR.streamTakes()
                                                                        : mR.fanTakes);
            for (int i = 0; i < 6; i++) {
                View particle;
                int kind = i % 3; // 0 thumb, 1 emoji, 2 face
                if (kind == 0 && i / 3 < media.size()) {
                    particle = Overlays.thumb(context, media.get(i / 3), 18, 24);
                } else if (kind == 2 && i / 3 < faces.size()) {
                    particle = Overlays.face(context, faces.get(i / 3), 20, true);
                } else {
                    particle = Overlays.emoji(context, emoji.get(i % emoji.size()), 22);
                }
                particle.setAlpha(0f);
                mLayer.addView(particle);
                mParticles.add(particle);
                boolean left = i % 2 == 0;
                mStarts.add(new float[] {left ? -edge : w + edge,
                        center[1] - SearchStyle.dpf(context, rise[i])});
            }
        }

        private void frame(float t) {
            // Grow and number.
            float sh = Overlays.io(Overlays.cl(t / GROW_MS));
            mPill.setWidthDp(mStartWidth + (GROWN_WIDTH_DP - mStartWidth) * sh);
            mPill.setCountReveal(sh);
            mPill.count.setAlpha(Overlays.cl(sh * 1.5f));
            mPill.dot.setAlpha(Overlays.cl(sh * 1.5f));
            mPill.count.setTranslationX(SearchStyle.dpf(mPill.count.getContext(), 8) * (1 - sh));
            float c = Overlays.eo(Overlays.cl((t - LIVE_TO_COUNT_MS) / COUNT_MS));
            mPill.count.setText(SearchStyle.count(Math.round(mFrom + (mR.total - mFrom) * c)));
            // Fly-ins.
            float bump = 0f;
            if (mLayer != null) {
                int[] center = Overlays.centerIn(mLayer, mPill.tile);
                for (int i = 0; i < mParticles.size(); i++) {
                    View v = mParticles.get(i);
                    float st = FLY_FIRST_MS + i * FLY_EVERY_MS;
                    float p = Overlays.cl((t - st) / FLY_MS);
                    float since = t - (st + FLY_MS);
                    boolean big = i == mParticles.size() - 1;
                    long bumpMs = big ? 260 : 180;
                    if (since > 0 && since < bumpMs) {
                        bump = Math.max(bump, (big ? .15f : .08f) * (1 - since / bumpMs));
                    }
                    if (big && since >= 0 && !mHapticDone) {
                        mHapticDone = true;
                        mPill.section.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);
                    }
                    if (p <= 0f || p >= 1f) {
                        v.setAlpha(0f);
                        continue;
                    }
                    float[] s = mStarts.get(i);
                    float x = s[0] + (center[0] - s[0]) * Overlays.eo(p);
                    float y = s[1] + (center[1] - s[1]) * Overlays.io(p)
                            - SearchStyle.dpf(v.getContext(), 34) * (float) Math.sin(Math.PI * p);
                    float sc = 1 - .65f * Overlays.io(p);
                    v.setTranslationX(x - v.getWidth() / 2f);
                    v.setTranslationY(y - v.getHeight() / 2f);
                    v.setScaleX(sc);
                    v.setScaleY(sc);
                    v.setAlpha(Overlays.cl(p * 6) * (1 - Overlays.cl((p - .86f) / .14f)));
                }
            }
            // Only the arrivals move the icon; between them it rests (and the fan's gulp, which
            // overlaps the settle's start, keeps its own scale).
            if (bump > 0f) {
                mPill.setBob(1f + bump);
                mBumping = true;
            } else if (mBumping) {
                mPill.setBob(1f);
                mBumping = false;
            }
        }

        /** Jumps to the end: final number, glint running. */
        void finish() {
            if (mClock != null) {
                mClock.removeAllUpdateListeners();
                mClock.cancel();
            }
            mClock = null;
            removeLayer();
            mPill.setBob(1f);
            mPill.setWidthDp(GROWN_WIDTH_DP);
            mPill.setCountReveal(1f);
            mPill.count.setAlpha(1f);
            mPill.dot.setAlpha(1f);
            mPill.count.setTranslationX(0f);
            mPill.count.setText(SearchStyle.count(mR.total));
            if (mSettle == this) mSettle = null;
            startGlint(0);
        }

        void cancel() {
            if (mClock != null) {
                mClock.removeAllUpdateListeners();
                mClock.removeAllListeners();
                mClock.cancel();
            }
            mClock = null;
            removeLayer();
            mPill.setBob(1f);
            mPill.setCountReveal(1f);
            mPill.count.setAlpha(1f);
            mPill.dot.setAlpha(1f);
            mPill.count.setTranslationX(0f);
        }

        private void removeLayer() {
            if (mLayer != null) Overlays.remove(mLayer);
            mLayer = null;
            mParticles.clear();
        }
    }

    // ---------------------------------------------------------------------------------------------
    // The pill's views
    // ---------------------------------------------------------------------------------------------

    /** The floating pill's views and its search geometry. */
    static final class Pill {
        final LinearLayout bar;
        final View home;
        final View divider;
        final LinearLayout group;
        final FrameLayout section;
        final View tile;
        final ViewGroup iconMotion;
        final LinearLayout countGroup;
        final TextView count;
        final View dot;
        final FrameLayout glintClip;
        final View glint;
        /** The glow and ring drawn round the icon (3a hold, lives-here ping), in the overlays. */
        private boolean mSearchGeometry;
        private int mPadStart;
        private int mPadEnd;
        private int mDivStart;
        private int mDivEnd;
        private float mWidthDp = -1;

        Pill(View root) {
            bar = root.findViewById(R.id.bottom_bar_pill);
            home = root.findViewById(R.id.home_button_section);
            divider = root.findViewById(R.id.comments_bar_divider);
            group = root.findViewById(R.id.comments_search_group);
            section = root.findViewById(R.id.comments_button_section);
            tile = root.findViewById(R.id.comments_button);
            iconMotion = root.findViewById(R.id.comments_bar_icon_motion);
            countGroup = root.findViewById(R.id.comments_search_count_group);
            count = root.findViewById(R.id.comments_search_count);
            dot = root.findViewById(R.id.comments_search_dot);
            glintClip = root.findViewById(R.id.comments_search_glint_clip);
            glint = root.findViewById(R.id.comments_search_glint);
            style();
        }

        private void style() {
            Context context = bar.getContext();
            // The number: Inter 700 14/20, −.01em, white, tabular, a soft shadow.
            SearchStyle.type(count, 700, 14f, 20f, -0.01f);
            count.setFontFeatureSettings("tnum");
            count.setTextColor(SearchStyle.WHITE);
            count.setShadowLayer(SearchStyle.dpf(context, 3), 0, SearchStyle.dpf(context, 1),
                    0x73000000);
            // The unseen dot: 8dp wasabi with a 1.5dp ink ring outside it.
            GradientDrawable dotBg = new GradientDrawable();
            dotBg.setShape(GradientDrawable.OVAL);
            dotBg.setColor(SearchStyle.WASABI);
            dotBg.setStroke(Math.max(1, SearchStyle.dp(context, 1.5f)), SearchStyle.INK);
            dot.setBackground(dotBg);
            // The glint: a white sheen 60% of the tile wide, clipped to the tile.
            GradientDrawable sheen = new GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT,
                    new int[] {0x00FFFFFF, 0xBFFFFFFF, 0x00FFFFFF});
            glint.setBackground(sheen);
            glint.setRotation(10f);
            final float radius = SearchStyle.dpf(context, 8);
            glintClip.setOutlineProvider(new ViewOutlineProvider() {
                @Override
                public void getOutline(View view, Outline outline) {
                    outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), radius);
                }
            });
            glintClip.setClipToOutline(true);
        }

        void enterSearchGeometry(float widthDp) {
            Context context = bar.getContext();
            if (!mSearchGeometry) {
                mSearchGeometry = true;
                mPadStart = bar.getPaddingStart();
                mPadEnd = bar.getPaddingEnd();
                ViewGroup.MarginLayoutParams d = (ViewGroup.MarginLayoutParams) divider.getLayoutParams();
                mDivStart = d.getMarginStart();
                mDivEnd = d.getMarginEnd();
            }
            // Home centred 47dp in, the divider at 95dp, the comments group centred in the rest
            // (the reference's 190dp bar).
            bar.setPaddingRelative(SearchStyle.dp(context, 23), 0, 0, 0);
            ViewGroup.MarginLayoutParams d = (ViewGroup.MarginLayoutParams) divider.getLayoutParams();
            d.setMarginStart(SearchStyle.dp(context, 24));
            d.setMarginEnd(0);
            divider.setLayoutParams(d);
            LinearLayout.LayoutParams g = (LinearLayout.LayoutParams) group.getLayoutParams();
            g.width = 0;
            g.weight = 1f;
            group.setLayoutParams(g);
            group.setGravity(android.view.Gravity.CENTER);
            setWidthDp(widthDp);
        }

        void exitSearchGeometry() {
            if (!mSearchGeometry) return;
            mSearchGeometry = false;
            bar.setPaddingRelative(mPadStart, 0, mPadEnd, 0);
            ViewGroup.MarginLayoutParams d = (ViewGroup.MarginLayoutParams) divider.getLayoutParams();
            d.setMarginStart(mDivStart);
            d.setMarginEnd(mDivEnd);
            divider.setLayoutParams(d);
            LinearLayout.LayoutParams g = (LinearLayout.LayoutParams) group.getLayoutParams();
            g.width = ViewGroup.LayoutParams.WRAP_CONTENT;
            g.weight = 0f;
            group.setLayoutParams(g);
            group.setPaddingRelative(0, 0, 0, 0);
            ViewGroup.LayoutParams b = bar.getLayoutParams();
            b.width = ViewGroup.LayoutParams.WRAP_CONTENT;
            bar.setLayoutParams(b);
            mWidthDp = -1;
        }

        float widthDp() {
            if (mWidthDp > 0) return mWidthDp;
            float density = bar.getResources().getDisplayMetrics().density;
            return bar.getWidth() > 0 ? bar.getWidth() / density : BASE_WIDTH_DP;
        }

        void setWidthDp(float widthDp) {
            mWidthDp = widthDp;
            ViewGroup.LayoutParams b = bar.getLayoutParams();
            int px = Math.round(SearchStyle.dpf(bar.getContext(), widthDp));
            if (b.width != px) {
                b.width = px;
                bar.setLayoutParams(b);
            }
        }

        /** The number group beside the icon; the group's inner end padding balances the icon's. */
        void showCount(boolean shown) {
            countGroup.setVisibility(shown ? View.VISIBLE : View.GONE);
            // The icon's 48dp target leaves 8dp of air left of the tile; match it on the right
            // so the visible icon + number is what's centred.
            group.setPaddingRelative(0, 0, shown ? SearchStyle.dp(group.getContext(), 8) : 0, 0);
            if (!shown) glintClip.setVisibility(View.GONE);
        }

        /**
         * How much of the number group's width the bar gives it, 0–1: the icon slides aside as
         * the number arrives instead of jumping.
         */
        void setCountReveal(float fraction) {
            ViewGroup.LayoutParams lp = countGroup.getLayoutParams();
            int want;
            if (fraction >= 1f) {
                want = ViewGroup.LayoutParams.WRAP_CONTENT;
            } else {
                countGroup.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED);
                want = Math.round(countGroup.getMeasuredWidth() * Math.max(0f, fraction));
            }
            if (lp.width != want) {
                lp.width = want;
                countGroup.setLayoutParams(lp);
            }
        }

        /** Live: the icon tile filled wasabi with ink line work; otherwise the app's white tile. */
        void setLive(boolean live) {
            tile.setBackgroundTintList(live ? ColorStateList.valueOf(SearchStyle.WASABI) : null);
            for (int i = 0; i < iconMotion.getChildCount(); i++) {
                View child = iconMotion.getChildAt(i);
                if (!(child instanceof ImageView)) continue;
                if (live) {
                    ((ImageView) child).setColorFilter(SearchStyle.INK);
                } else {
                    ((ImageView) child).clearColorFilter();
                }
            }
        }

        /** Scales the icon (squash, pop, gulp, bumps). */
        void setBob(float scale) {
            tile.setScaleX(scale);
            tile.setScaleY(scale);
            iconMotion.setScaleX(scale);
            iconMotion.setScaleY(scale);
            glintClip.setScaleX(scale);
            glintClip.setScaleY(scale);
        }

        void setHomeAlpha(float alpha) {
            home.setAlpha(alpha);
        }

        /** One pass of the glint over the icon. */
        void glintOnce(long durationMs) {
            glintClip.setVisibility(View.VISIBLE);
            float w = SearchStyle.dpf(glint.getContext(), 18);
            glint.animate().cancel();
            glint.setTranslationX(-1.2f * w);
            glint.animate().translationX(2.2f * w).setDuration(durationMs)
                    .setInterpolator(SearchStyle.EASE_IN_OUT)
                    .withEndAction(() -> glint.setTranslationX(-1.2f * w))
                    .start();
        }

        /** Whether the pill is on screen to be animated (not scrolled away or hidden). */
        boolean isOnScreen() {
            if (!bar.isShown() || bar.getWidth() == 0) return false;
            android.graphics.Rect r = new android.graphics.Rect();
            return bar.getGlobalVisibleRect(r) && r.height() > bar.getHeight() / 2;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Overlay helpers shared by the settle, the fan and lives-here
    // ---------------------------------------------------------------------------------------------

    /** Easings (the reference's), layers over the page, and the small take visuals. */
    static final class Overlays {
        private Overlays() {}

        static float cl(float x) {
            return Math.max(0f, Math.min(1f, x));
        }

        /** Cubic ease-out. */
        static float eo(float x) {
            return 1f - (float) Math.pow(1f - cl(x), 3);
        }

        /** Cubic ease-in-out. */
        static float io(float x) {
            x = cl(x);
            return x < .5f ? 4f * x * x * x : 1f - (float) Math.pow(-2f * x + 2f, 3) / 2f;
        }

        /** Back-out (overshoots ~10% and settles), 0 before it starts. */
        static float ob(float x) {
            x = cl(x);
            if (x <= 0f) return 0f;
            float c1 = 1.70158f;
            float c3 = c1 + 1f;
            return 1f + c3 * (float) Math.pow(x - 1f, 3) + c1 * (float) Math.pow(x - 1f, 2);
        }

        /** Steep ease-in (the lives-here card's dive). */
        static float ei(float x) {
            return (float) Math.pow(cl(x), 2.4);
        }

        /** Progress of {@code now} through [{@code a}, {@code b}]. */
        static float r(float now, float a, float b) {
            return cl((now - a) / (b - a));
        }

        /** A pass-through layer over the whole window, above the bar and any results page. */
        static FrameLayout topLayer(Activity activity) {
            FrameLayout layer = new FrameLayout(activity);
            layer.setClipChildren(false);
            layer.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            ViewGroup content = activity.findViewById(android.R.id.content);
            content.addView(layer, new ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
            return layer;
        }

        /**
         * A layer over the page but under the floating bar: inserted into the browser's
         * coordinator just below the bottom controls that hold {@code anchor}.
         */
        static FrameLayout underLayer(Activity activity, View anchor) {
            FrameLayout layer = new FrameLayout(activity);
            layer.setClipChildren(false);
            View child = anchor;
            android.view.ViewParent parent = anchor.getParent();
            while (parent instanceof ViewGroup && ((ViewGroup) parent).getId() != R.id.coordinator) {
                child = (View) parent;
                parent = parent.getParent();
            }
            ViewGroup.LayoutParams match = new ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
            if (parent instanceof ViewGroup) {
                ViewGroup coordinator = (ViewGroup) parent;
                coordinator.addView(layer, Math.max(0, coordinator.indexOfChild(child)), match);
            } else {
                ViewGroup content = activity.findViewById(android.R.id.content);
                content.addView(layer, match);
            }
            return layer;
        }

        static void remove(@Nullable View layer) {
            if (layer == null) return;
            layer.animate().cancel();
            if (layer.getParent() instanceof ViewGroup) {
                ((ViewGroup) layer.getParent()).removeView(layer);
            }
        }

        /** {@code target}'s centre in {@code layer}'s coordinates. */
        static int[] centerIn(View layer, View target) {
            int[] t = new int[2];
            int[] l = new int[2];
            target.getLocationInWindow(t);
            layer.getLocationInWindow(l);
            return new int[] {t[0] - l[0] + target.getWidth() / 2, t[1] - l[1] + target.getHeight() / 2};
        }

        /** The emoji people reacted to these takes with, most used first; the reference's if none. */
        static List<String> emojiOf(List<Comment> takes) {
            Map<String, Integer> totals = new HashMap<>();
            for (Comment take : takes) {
                List<Comment.ReactionCount> reactions = take.getReactions();
                if (reactions == null) continue;
                for (Comment.ReactionCount reaction : reactions) {
                    String emoji = reaction.getEmoji();
                    if (emoji == null || emoji.isEmpty()) continue;
                    Integer was = totals.get(emoji);
                    totals.put(emoji, (was != null ? was : 0) + Math.max(1, reaction.getCount()));
                }
            }
            List<String> out = new ArrayList<>(totals.keySet());
            java.util.Collections.sort(out, (a, b) -> totals.get(b) - totals.get(a));
            for (String fallback : new String[] {"🔥", "😂", "😍"}) {
                if (out.size() >= 2) break;
                if (!out.contains(fallback)) out.add(fallback);
            }
            return out;
        }

        /** A small rounded still of {@code take} with a 1.5dp white ring and a soft shadow. */
        static View thumb(Context context, Comment take, float wDp, float hDp) {
            FrameLayout frame = new FrameLayout(context);
            float ring = SearchStyle.dpf(context, 1.5f);
            float radius = SearchStyle.dpf(context, 4);
            frame.setBackground(SearchStyle.round(SearchStyle.WHITE, radius + ring));
            frame.setElevation(SearchStyle.dpf(context, 3));
            ImageView still = new ImageView(context);
            still.setScaleType(ImageView.ScaleType.CENTER_CROP);
            still.setBackgroundColor(SearchStyle.INK);
            clipRound(still, radius);
            FrameLayout.LayoutParams in = new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
            in.setMargins(Math.round(ring), Math.round(ring), Math.round(ring), Math.round(ring));
            frame.addView(still, in);
            loadStill(still, take);
            frame.setLayoutParams(new FrameLayout.LayoutParams(
                    SearchStyle.dp(context, wDp), SearchStyle.dp(context, hDp)));
            return frame;
        }

        /** A round face, with a 1.5dp white ring and a soft shadow when {@code ring}. */
        static View face(Context context, @Nullable String url, float sizeDp, boolean ring) {
            FrameLayout frame = new FrameLayout(context);
            float ringPx = ring ? SearchStyle.dpf(context, 1.5f) : 0f;
            GradientDrawable bg = new GradientDrawable();
            bg.setShape(GradientDrawable.OVAL);
            bg.setColor(ring ? SearchStyle.WHITE : SearchStyle.INK_RAISED);
            frame.setBackground(bg);
            if (ring) frame.setElevation(SearchStyle.dpf(context, 3));
            ImageView image = new ImageView(context);
            GradientDrawable inner = new GradientDrawable();
            inner.setShape(GradientDrawable.OVAL);
            inner.setColor(SearchStyle.INK_RAISED);
            image.setBackground(inner);
            image.setScaleType(ImageView.ScaleType.CENTER_CROP);
            FrameLayout.LayoutParams in = new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT);
            int m = Math.round(ringPx);
            in.setMargins(m, m, m, m);
            frame.addView(image, in);
            loadFace(image, url);
            int size = SearchStyle.dp(context, sizeDp);
            frame.setLayoutParams(new FrameLayout.LayoutParams(size, size));
            return frame;
        }

        /** An emoji on a white disc with a soft shadow (the 6a fly-ins). */
        static View emoji(Context context, String emoji, float sizeDp) {
            TextView disc = new TextView(context);
            GradientDrawable bg = new GradientDrawable();
            bg.setShape(GradientDrawable.OVAL);
            bg.setColor(SearchStyle.WHITE);
            disc.setBackground(bg);
            disc.setElevation(SearchStyle.dpf(context, 3));
            disc.setGravity(android.view.Gravity.CENTER);
            disc.setIncludeFontPadding(false);
            disc.setTextSize(android.util.TypedValue.COMPLEX_UNIT_DIP, sizeDp * 12f / 22f);
            disc.setText(emoji);
            int size = SearchStyle.dp(context, sizeDp);
            disc.setLayoutParams(new FrameLayout.LayoutParams(size, size));
            return disc;
        }

        static void loadFace(ImageView view, @Nullable String url) {
            if (url == null) return;
            try {
                com.bumptech.glide.Glide.with(view)
                        .load(url)
                        .diskCacheStrategy(com.bumptech.glide.load.engine.DiskCacheStrategy.ALL)
                        .circleCrop()
                        .into(view);
            } catch (IllegalArgumentException e) {
                // The activity is going away.
            }
        }

        /**
         * The take's picture, or its video's first frame; the ink frame stays when neither loads
         * (08 · media fails: keep the frame).
         */
        static void loadStill(ImageView view, Comment take) {
            if (take.hasVideoMedia()) {
                android.graphics.Bitmap frame = CommentVideoFrames.requestFrame(
                        view.getContext(), take.getMediaVideoUrl(), (u, bitmap) -> {
                            if (bitmap != null) view.setImageBitmap(bitmap);
                        });
                if (frame != null) view.setImageBitmap(frame);
                return;
            }
            String url = take.getDisplayImageUrl();
            if (url == null || url.isEmpty()) return;
            try {
                com.bumptech.glide.Glide.with(view)
                        .load(url)
                        .diskCacheStrategy(com.bumptech.glide.load.engine.DiskCacheStrategy.ALL)
                        .centerCrop()
                        .into(view);
            } catch (IllegalArgumentException e) {
                // The activity is going away.
            }
        }

        static void clipRound(View view, float radiusPx) {
            view.setOutlineProvider(new ViewOutlineProvider() {
                @Override
                public void getOutline(View v, Outline outline) {
                    outline.setRoundRect(0, 0, v.getWidth(), v.getHeight(), radiusPx);
                }
            });
            view.setClipToOutline(true);
        }

        /** Whether the app (and so the website's chrome) is in its dark theme. */
        static boolean dark(Context context) {
            int mode = context.getResources().getConfiguration().uiMode
                    & android.content.res.Configuration.UI_MODE_NIGHT_MASK;
            return mode == android.content.res.Configuration.UI_MODE_NIGHT_YES;
        }
    }
}
