/* Copyright (c) 2024 The Brave Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.youtube_premium;

import android.animation.ObjectAnimator;
import android.content.DialogInterface;
import android.content.Intent;
import android.content.res.Configuration;
import android.os.Bundle;
import android.os.CountDownTimer;
import android.view.LayoutInflater;
import android.view.View;
import android.view.ViewGroup;
import android.view.animation.LinearInterpolator;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.LinearLayout;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.fragment.app.FragmentManager;

import com.google.android.material.bottomsheet.BottomSheetBehavior;
import com.google.android.material.bottomsheet.BottomSheetDialog;
import com.google.android.material.bottomsheet.BottomSheetDialogFragment;

import org.chromium.base.BravePreferenceKeys;
import org.chromium.base.Log;
import org.chromium.base.task.AsyncTask;
import org.chromium.chrome.R;
import org.chromium.chrome.browser.app.BraveActivity;
import org.chromium.chrome.browser.preferences.ChromeSharedPreferences;
import org.chromium.chrome.browser.referral.ReferralCodeUtil;
import org.chromium.chrome.browser.youtube_premium.YouTubePremiumAccessUtil.PremiumAccessCallback;
import org.chromium.chrome.browser.youtube_premium.YouTubePremiumAccessUtil.PremiumAccessData;

import java.util.Locale;

import android.util.Base64;
import org.json.JSONObject;
import org.json.JSONException;
import org.chromium.base.task.AsyncTask;
import org.chromium.chrome.browser.settings.PostHogEventKeys;
import org.chromium.chrome.browser.settings.PostHogUtil;

/**
 * Bottomsheet dialog that shows YouTube premium access status and referral information.
 */
public class YouTubePremiumBottomSheetFragment extends BottomSheetDialogFragment {
    private static final String TAG = "YTPremiumBottomSheet";
    private static final String ARG_IS_PERMANENT = "is_permanent";
    private static final int AUTO_DISMISS_DURATION_MS = 10000;
    private static final int COUNTDOWN_INTERVAL_MS = 100;

    // Cooldown period - show bottomsheet once per configured time
    // private static final long COOLDOWN_MS = 30 * 1000; // Deprecated, use ConfigUtil

    private CountDownTimer mAutoDismissTimer;
    private ObjectAnimator mProgressAnimator;

    private FrameLayout mTimerContainer;
    private ProgressBar mTimerProgress;
    private TextView mTimerText;
    private TextView mTimerDays;
    private TextView mTimerHours;
    private TextView mTimerMinutes;
    private TextView mTimerSeconds;
    private TextView mPremiumMessage;
    private TextView mReferralCount;
    private TextView mDaysEarned;
    private TextView mCountdownLabel;
    private TextView mReferButton;
    private View mCloseButton;
    private ProgressBar mLoadingIndicator;
    private LinearLayout mTimeLayout;
    private View mStatsLayout;
    private ConfettiView mConfettiView;

    private boolean mIsBlocked = false;
    private boolean mIsPermanent = false;
    private String mReferralCode = null;
    private String mReferralSource = "unknown";

    public static YouTubePremiumBottomSheetFragment newInstance() {
        return new YouTubePremiumBottomSheetFragment();
    }

    public static YouTubePremiumBottomSheetFragment newInstance(boolean isPermanent) {
        YouTubePremiumBottomSheetFragment fragment = new YouTubePremiumBottomSheetFragment();
        Bundle args = new Bundle();
        args.putBoolean(ARG_IS_PERMANENT, isPermanent);
        fragment.setArguments(args);
        return fragment;
    }

    /**
     * Check if the bottomsheet should be shown based on cooldown period.
     */
    public static boolean shouldShowBottomSheet() {
        // Always show if user is blocked
        boolean isBlocked = ChromeSharedPreferences.getInstance()
                .readBoolean(BravePreferenceKeys.YOUTUBE_PREMIUM_USER_BLOCKED, false);
        if (isBlocked) return true;

        long lastShown = ChromeSharedPreferences.getInstance()
                .readLong(BravePreferenceKeys.YOUTUBE_PREMIUM_BOTTOMSHEET_LAST_SHOWN, 0);
        long now = System.currentTimeMillis();
        long cooldownMs = org.chromium.chrome.browser.browser_express_config.BrowserExpressConfigUtil.getYouTubePremiumCooldown();
        return (now - lastShown) > cooldownMs;
    }

    public static boolean shouldShowBottomSheetInNTP(android.app.Activity activity) {
        // If the "Set Default Browser" bottom sheet is visible or about to be shown, don't show this one.
        if (org.chromium.chrome.browser.set_default_browser.BraveSetDefaultBrowserUtils.isBottomSheetVisible) {
            return false;
        }
        if (org.chromium.chrome.browser.set_default_browser.BraveSetDefaultBrowserUtils.shouldShowDefaultBrowserDialog(activity)) {
            return false;
        }

        if (!org.chromium.chrome.browser.browser_express_config.BrowserExpressConfigUtil.isYouTubePremiumEnabled()) {
            return false;
        }
        // Always show if user is blocked
        boolean isBlocked = ChromeSharedPreferences.getInstance()
                .readBoolean(BravePreferenceKeys.YOUTUBE_PREMIUM_USER_BLOCKED, false);
        if (isBlocked) return true;

        // Don't show on NTP if user has visited YouTube more than 2 times
        int visitCount = ChromeSharedPreferences.getInstance()
                .readInt(BravePreferenceKeys.BRAVE_YOUTUBE_VISIT_COUNT, 0);
        if (visitCount > 2) return false;

        long lastShown = ChromeSharedPreferences.getInstance()
                .readLong(BravePreferenceKeys.YOUTUBE_PREMIUM_BOTTOMSHEET_LAST_SHOWN_IN_NTP, 0);
        long now = System.currentTimeMillis();
        long cooldownMs = org.chromium.chrome.browser.browser_express_config.BrowserExpressConfigUtil.getYouTubePremiumCooldown();
        return (now - lastShown) > cooldownMs;
    }   

    /**
     * Show the bottomsheet if cooldown has passed.
     */
    public static boolean showIfNeeded(FragmentManager fragmentManager) {
        if (!shouldShowBottomSheet()) return false;
        try {
            if (fragmentManager.isStateSaved()) return false;
            if (fragmentManager.findFragmentByTag(TAG) != null) return true;
            YouTubePremiumBottomSheetFragment fragment = newInstance(false);
            fragment.setReferralSource("popup_on_yt");
            fragment.show(fragmentManager, TAG);

            // Update last shown timestamp
            ChromeSharedPreferences.getInstance()
                    .writeLong(BravePreferenceKeys.YOUTUBE_PREMIUM_BOTTOMSHEET_LAST_SHOWN,
                               System.currentTimeMillis());
            return true;
        } catch (IllegalStateException e) {
            Log.e(TAG, "Cannot show bottom sheet after onSaveInstanceState: " + e.getMessage());
            return false;
        }
    }

    /** Set the referral source for analytics tracking. */
    public void setReferralSource(String source) {
        mReferralSource = source;
    }

    /**
     * Show the bottomsheet permanently (until closed by user).
     * Bypasses cooldown check.
     */
    public static boolean showPermanent(FragmentManager fragmentManager, android.app.Activity activity) {
        if (!shouldShowBottomSheetInNTP(activity)) return false;
        try {
            if (fragmentManager.isStateSaved()) return false;
            if (fragmentManager.findFragmentByTag(TAG) != null) return true;
            YouTubePremiumBottomSheetFragment fragment = newInstance(true);
            fragment.setReferralSource("home_popup");
            fragment.show(fragmentManager, TAG);
            ChromeSharedPreferences.getInstance()
                    .writeLong(BravePreferenceKeys.YOUTUBE_PREMIUM_BOTTOMSHEET_LAST_SHOWN_IN_NTP,
                               System.currentTimeMillis());
            return true;
        } catch (IllegalStateException e) {
            Log.e(TAG, "Cannot show bottom sheet after onSaveInstanceState: " + e.getMessage());
            return false;
        }
    }

    /**
     * Show the bottomsheet triggered by explicit user action (e.g. Profile Preference).
     * Bypasses all suppressed conditions (cooldowns, NTP checks, etc).
     */
    public static void showByUserAction(FragmentManager fragmentManager) {
        try {
            if (fragmentManager.isStateSaved()) return;
            // Allow showing even if tag exists? Usually better to just focus existing one, but for now safety check info
            if (fragmentManager.findFragmentByTag(TAG) != null) return;
            
            YouTubePremiumBottomSheetFragment fragment = newInstance(true);
            fragment.setReferralSource("profile_referral_button");
            fragment.show(fragmentManager, TAG);
        } catch (IllegalStateException e) {
            Log.e(TAG, "Cannot show bottom sheet after onSaveInstanceState: " + e.getMessage());
        }
    }

    @Override
    public void onCreate(@Nullable Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        if (getArguments() != null) {
            mIsPermanent = getArguments().getBoolean(ARG_IS_PERMANENT, false);
        }
        setStyle(STYLE_NORMAL, R.style.BrowserExpressYouTubePremiumSheetTheme);
    }

    @Override
    public void onStart() {
        super.onStart();
        // The design dims the page more under the dark sheet than under the light one.
        if (getDialog() != null && getDialog().getWindow() != null) {
            boolean night =
                    (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                            == Configuration.UI_MODE_NIGHT_YES;
            getDialog().getWindow().setDimAmount(night ? 0.62f : 0.45f);
        }
    }

    @Override
    public View onCreateView(LayoutInflater inflater, ViewGroup container,
                             Bundle savedInstanceState) {
        return inflater.inflate(R.layout.fragment_youtube_premium_bottom_sheet, container, false);
    }

    @Override
    public void onViewCreated(@NonNull View view, @Nullable Bundle savedInstanceState) {
        super.onViewCreated(view, savedInstanceState);

        // Set up expanded state
        BottomSheetDialog dialog = (BottomSheetDialog) getDialog();
        if (dialog != null) {
            dialog.getBehavior().setState(BottomSheetBehavior.STATE_EXPANDED);
        }

        // Initialize views
        mTimerContainer = view.findViewById(R.id.timer_container);
        mTimerProgress = view.findViewById(R.id.timer_progress);
        mTimerText = view.findViewById(R.id.timer_text);
        mTimerDays = view.findViewById(R.id.timer_days);
        mTimerHours = view.findViewById(R.id.timer_hours);
        mTimerMinutes = view.findViewById(R.id.timer_minutes);
        mTimerSeconds = view.findViewById(R.id.timer_seconds);
        mPremiumMessage = view.findViewById(R.id.premium_message);
        mReferralCount = view.findViewById(R.id.referral_count);
        mDaysEarned = view.findViewById(R.id.days_earned);
        mCountdownLabel = view.findViewById(R.id.countdown_label);
        mReferButton = view.findViewById(R.id.btn_refer);
        mCloseButton = view.findViewById(R.id.close_button);
        mLoadingIndicator = view.findViewById(R.id.loading_indicator);
        mTimeLayout = view.findViewById(R.id.time_layout);
        mStatsLayout = view.findViewById(R.id.stats_layout);
        mConfettiView = view.findViewById(R.id.confetti_view);

        // Configure UI based on mode
        if (mIsPermanent) {
            mCloseButton.setVisibility(View.VISIBLE);
            mCloseButton.setOnClickListener(v -> dismiss());
            mReferButton.setText(R.string.youtube_premium_refer_button_ntp);
        } else {
            mCloseButton.setVisibility(View.GONE);
        }

        // Set up refer button
        mReferButton.setOnClickListener(v -> shareReferralLink());

        // Fetch premium access data
        fetchPremiumAccessData();
    }

    private void fetchPremiumAccessData() {
        mLoadingIndicator.setVisibility(View.VISIBLE);
        mTimeLayout.setVisibility(View.GONE);
        mStatsLayout.setVisibility(View.GONE);

        String accessToken = null;
        try {
            BraveActivity activity = BraveActivity.getBraveActivity();
            accessToken = activity.getAccessToken();
            // Try to get referralCode from JWT first (preferred per doc)
            mReferralCode = activity.getReferralCodeFromToken();
        } catch (BraveActivity.BraveActivityNotFoundException e) {
            Log.e(TAG, "Could not get BraveActivity: " + e.getMessage());
        }

        YouTubePremiumAccessUtil.GetPremiumAccessWorkerTask workerTask =
                new YouTubePremiumAccessUtil.GetPremiumAccessWorkerTask(accessToken,
                        new PremiumAccessCallback() {
                    @Override
                    public void onSuccess(PremiumAccessData data) {
                        if (getActivity() == null || !isAdded()) return;

                        mLoadingIndicator.setVisibility(View.GONE);
                        
                        // Only show timer if user has visited YouTube at least once (or if they are already Premium/blocked? The requirement says "if user visited 0 times... should not show the timer").
                        int visitCount = ChromeSharedPreferences.getInstance()
                                .readInt(BravePreferenceKeys.BRAVE_YOUTUBE_VISIT_COUNT, 0);
                        if (visitCount > 0) {
                            mTimeLayout.setVisibility(View.VISIBLE);
                        } else {
                            mTimeLayout.setVisibility(View.GONE);
                        }

                        updateUI(data);
                        mIsBlocked = data.isBlocked;

                        if (mReferralCode == null && data.referralCode != null) {
                            mReferralCode = data.referralCode;
                        }

                        // Cache data
                        ChromeSharedPreferences.getInstance()
                                .writeLong(BravePreferenceKeys.YOUTUBE_PREMIUM_ACCESS_SECONDS,
                                          data.accessRemainingInSeconds);
                        ChromeSharedPreferences.getInstance()
                                .writeBoolean(BravePreferenceKeys.YOUTUBE_PREMIUM_USER_BLOCKED,
                                              data.isBlocked);

                        if (mIsBlocked || mIsPermanent) {
                            // Make dialog non-cancelable for blocked/permanent
                            setCancelable(false);
                            if (getDialog() != null) {
                                getDialog().setCanceledOnTouchOutside(false);
                            }
                            mTimerContainer.setVisibility(View.GONE);
                            cancelAutoDismiss();
                        } else {
                            // Auto-dismiss after 10 seconds for youtube.com visits
                            startAutoDismiss();
                        }
                    }

                    @Override
                    public void onError(String error) {
                        if (getActivity() == null || !isAdded()) return;

                        Log.e(TAG, "Failed to fetch premium data: " + error);
                        mLoadingIndicator.setVisibility(View.GONE);
                        
                        int visitCount = ChromeSharedPreferences.getInstance()
                                .readInt(BravePreferenceKeys.BRAVE_YOUTUBE_VISIT_COUNT, 0);
                        if (visitCount > 0) {
                             mTimeLayout.setVisibility(View.VISIBLE);
                        } else {
                             mTimeLayout.setVisibility(View.GONE);
                        }

                        // Use cached data or defaults
                        long cachedSeconds = ChromeSharedPreferences.getInstance()
                                .readLong(BravePreferenceKeys.YOUTUBE_PREMIUM_ACCESS_SECONDS, 0);
                        
                        // Fallback to days if seconds not cached
                        if (cachedSeconds == 0) {
                             int cachedDays = ChromeSharedPreferences.getInstance()
                                .readInt(BravePreferenceKeys.YOUTUBE_PREMIUM_ACCESS_DAYS, 7);
                             cachedSeconds = cachedDays * 86400L;
                        }

                        boolean cachedBlocked = ChromeSharedPreferences.getInstance()
                                .readBoolean(BravePreferenceKeys.YOUTUBE_PREMIUM_USER_BLOCKED, false);

                        PremiumAccessData fallbackData = new PremiumAccessData(
                                0, cachedSeconds, null, cachedBlocked, null, false,
                                YouTubePremiumAccessUtil.DEFAULT_REWARD_DAYS_PER_REFERRAL, 0);
                        updateUI(fallbackData);

                        if (cachedBlocked || mIsPermanent) {
                            setCancelable(false);
                            mTimerContainer.setVisibility(View.GONE);
                            cancelAutoDismiss();
                        } else {
                            startAutoDismiss();
                        }
                    }
                });
        workerTask.executeOnExecutor(AsyncTask.THREAD_POOL_EXECUTOR);
    }

    private CountDownTimer mPremiumCountdownTimer;

    private void updateUI(PremiumAccessData data) {
        mStatsLayout.setVisibility(View.VISIBLE);
        // Stop existing timer if any
        if (mPremiumCountdownTimer != null) {
            mPremiumCountdownTimer.cancel();
        }

        // "Invite friends — each one adds 30 days", from what a referral is worth on the server.
        mPremiumMessage.setText(
                getResources()
                        .getQuantityString(
                                R.plurals.youtube_premium_invite_subtitle,
                                data.rewardDaysPerReferral,
                                data.rewardDaysPerReferral));
        mCountdownLabel.setText(
                data.isBlocked
                        ? R.string.youtube_premium_countdown_ended
                        : R.string.youtube_premium_countdown_label);

        // The stat cards: friends referred and the days they earned.
        if (data.newReferrals) {
            // Count both up to celebrate new referrals.
            android.animation.ValueAnimator countAnimator =
                    android.animation.ValueAnimator.ofFloat(0f, 1f);
            countAnimator.setDuration(1500);
            countAnimator.addUpdateListener(animation -> {
                float fraction = (float) animation.getAnimatedValue();
                mReferralCount.setText(
                        String.valueOf(Math.round(fraction * data.referralCount)));
                mDaysEarned.setText(String.valueOf(Math.round(fraction * data.daysEarned)));
            });
            countAnimator.start();

            // Start Confetti!
            mConfettiView.post(() -> mConfettiView.startConfetti());
        } else {
            mReferralCount.setText(String.valueOf(data.referralCount));
            mDaysEarned.setText(String.valueOf(data.daysEarned));
        }

        // Start countdown based on milliseconds remaining
        long millisInFuture = data.accessRemainingInSeconds * 1000;
        long targetDays = millisInFuture / (24 * 60 * 60 * 1000);

        if (data.newReferrals) {
            // Animate Days count up
            android.animation.ValueAnimator daysAnimator = android.animation.ValueAnimator.ofInt(0, (int) targetDays);
            daysAnimator.setDuration(1500);
            daysAnimator.addUpdateListener(animation -> {
                int val = (int) animation.getAnimatedValue();
                mTimerDays.setText(String.format(Locale.US, "%02d", val));
            });
            daysAnimator.start();

            // Set other fields directly or with slide animation
            animateTimerField(mTimerHours, (millisInFuture / (60 * 60 * 1000)) % 24);
            animateTimerField(mTimerMinutes, (millisInFuture / (60 * 1000)) % 60);
            animateTimerField(mTimerSeconds, (millisInFuture / 1000) % 60);

        } else {
            // Initial set with slide animation for timer fields
            animateTimerField(mTimerDays, targetDays);
            animateTimerField(mTimerHours, (millisInFuture / (60 * 60 * 1000)) % 24);
            animateTimerField(mTimerMinutes, (millisInFuture / (60 * 1000)) % 60);
            animateTimerField(mTimerSeconds, (millisInFuture / 1000) % 60);
        }

        mPremiumCountdownTimer = new CountDownTimer(millisInFuture, 1000) {
            @Override
            public void onTick(long millisUntilFinished) {
                if (getActivity() == null || !isAdded()) return;

                long days = millisUntilFinished / (24 * 60 * 60 * 1000);
                long hours = (millisUntilFinished / (60 * 60 * 1000)) % 24;
                long minutes = (millisUntilFinished / (60 * 1000)) % 60;
                long seconds = (millisUntilFinished / 1000) % 60;

                // For periodic updates, we can just set text or do a subtle transition
                // Doing full animation on every tick might be too much, but let's try a small wheel effect if value changes
                
                // Skip updating days if the count-up animation (1.5s) is still running
                boolean isAnimatingDays = data.newReferrals && (millisInFuture - millisUntilFinished < 1600);
                
                if (!isAnimatingDays) {
                     updateTimerField(mTimerDays, days);
                }
                updateTimerField(mTimerHours, hours);
                updateTimerField(mTimerMinutes, minutes);
                updateTimerField(mTimerSeconds, seconds);
            }

            @Override
            public void onFinish() {
                if (getActivity() == null || !isAdded()) return;
                mTimerDays.setText(R.string.youtube_premium_timer_zero);
                mTimerHours.setText(R.string.youtube_premium_timer_zero);
                mTimerMinutes.setText(R.string.youtube_premium_timer_zero);
                mTimerSeconds.setText(R.string.youtube_premium_timer_zero);
            }
        }.start();
    }

    private void animateTimerField(TextView view, long targetValue) {
        view.setText(String.format(Locale.US, "%02d", targetValue));
        view.setTranslationY(50f);
        view.setAlpha(0f);
        view.animate().translationY(0f).alpha(1f).setDuration(500).setInterpolator(new android.view.animation.OvershootInterpolator()).start();
    }
    
    // updates text only if changed, optionally could add small slide effect here too
    private void updateTimerField(TextView view, long newValue) {
        String newStr = String.format(Locale.US, "%02d", newValue);
        if (!view.getText().toString().equals(newStr)) {
             // Optional: Add a "tick" animation
             view.animate().translationY(-10f).alpha(0.5f).setDuration(150).withEndAction(() -> {
                 view.setText(newStr);
                 view.setTranslationY(10f);
                 view.animate().translationY(0f).alpha(1f).setDuration(150).start();
             }).start();
        } else {
             view.setText(newStr); // Ensure set
        }
    }

    private void startAutoDismiss() {
        // Show circular timer
        mTimerContainer.setVisibility(View.VISIBLE);

        // Animate circular progress from 100 to 0
        mProgressAnimator = ObjectAnimator.ofInt(mTimerProgress, "progress", 100, 0);
        mProgressAnimator.setDuration(AUTO_DISMISS_DURATION_MS);
        mProgressAnimator.setInterpolator(new LinearInterpolator());
        mProgressAnimator.start();

        // Countdown with seconds text
        mAutoDismissTimer = new CountDownTimer(AUTO_DISMISS_DURATION_MS, COUNTDOWN_INTERVAL_MS) {
            @Override
            public void onTick(long millisUntilFinished) {
                int secondsRemaining = (int) Math.ceil(millisUntilFinished / 1000.0);
                mTimerText.setText(autoCloseLabel(secondsRemaining));
            }

            @Override
            public void onFinish() {
                mTimerText.setText(autoCloseLabel(0));
                if (isAdded()) {
                    dismiss();
                }
            }
        };
        mAutoDismissTimer.start();
    }

    /** "10s": the seconds before the sheet closes itself. */
    private String autoCloseLabel(int seconds) {
        return getResources().getQuantityString(R.plurals.youtube_premium_auto_close, seconds, seconds);
    }

    private void cancelAutoDismiss() {
        if (mAutoDismissTimer != null) {
            mAutoDismissTimer.cancel();
            mAutoDismissTimer = null;
        }
        if (mProgressAnimator != null) {
            mProgressAnimator.cancel();
            mProgressAnimator = null;
        }
    }

    private void shareReferralLink() {
        // Track referral initiated and source
        try {
            JSONObject sourceProps = new JSONObject();
            sourceProps.put("source", mReferralSource);
            firePostHogEvent(PostHogEventKeys.REFERRAL_INITIATED, null);
            firePostHogEvent(PostHogEventKeys.REFERRAL_SOURCE, sourceProps);
        } catch (JSONException e) {
            Log.e(TAG, "PostHog referral tracking error: " + e.getMessage());
        }

        if (mReferralCode != null) {
            doShareReferralLink(mReferralCode);
            return;
        }

        // Fallback: fetch referralCode from GET /v1/referral/code endpoint
        String accessToken = null;
        try {
            BraveActivity activity = BraveActivity.getBraveActivity();
            accessToken = activity.getAccessToken();
        } catch (BraveActivity.BraveActivityNotFoundException e) {
            Log.e(TAG, "Could not get BraveActivity: " + e.getMessage());
            return;
        }

        ReferralCodeUtil.GetReferralCodeWorkerTask task =
                new ReferralCodeUtil.GetReferralCodeWorkerTask(accessToken,
                        new ReferralCodeUtil.ReferralCodeCallback() {
                    @Override
                    public void onSuccess(String referralCode) {
                        mReferralCode = referralCode;
                        doShareReferralLink(referralCode);
                    }

                    @Override
                    public void onError(String error) {
                        Log.e(TAG, "Failed to fetch referral code: " + error);
                    }
                });
        task.executeOnExecutor(AsyncTask.THREAD_POOL_EXECUTOR);
    }

    private void doShareReferralLink(String referralCode) {
        // Routes through the landing page, which captures a device fingerprint +
        // writes a clipboard token before redirecting to Play Store with the same
        // referral code. See docs/referral-landing-page.md.
        // NOTE: use the www host. The apex (getugc.app) 308-redirects to www,
        // and Android App Link verification does NOT follow redirects, so an apex
        // link never verifies against assetlinks.json and would open in a browser
        // instead of the app. www.getugc.app serves assetlinks.json directly.
        String referralLink =
                "https://"
                        + org.chromium.chrome.browser.browser_express_share.ShareLinks.HOST
                        + "/refer?code="
                        + referralCode;

        String shareText = getString(R.string.youtube_premium_share_text, referralLink);

        // Base share intent for the normal chooser list
        Intent shareIntent = new Intent(Intent.ACTION_SEND);
        shareIntent.setType("text/plain");
        shareIntent.putExtra(Intent.EXTRA_TEXT, shareText);

        // Build pinned intents for Instagram Story and WhatsApp Story
        java.util.List<Intent> pinnedIntents = new java.util.ArrayList<>();

        // 1. Instagram Story — share via Instagram's story composer
        Intent instaStory = new Intent(Intent.ACTION_SEND);
        instaStory.setType("text/plain");
        instaStory.putExtra(Intent.EXTRA_TEXT, shareText);
        instaStory.setPackage("com.instagram.android");
        if (canResolveIntent(instaStory)) {
            pinnedIntents.add(instaStory);
        }

        // 2. WhatsApp Status (Story) — package: com.whatsapp
        Intent whatsAppStatus = new Intent(Intent.ACTION_SEND);
        whatsAppStatus.setType("text/plain");
        whatsAppStatus.putExtra(Intent.EXTRA_TEXT, shareText);
        whatsAppStatus.setPackage("com.whatsapp");
        if (canResolveIntent(whatsAppStatus)) {
            pinnedIntents.add(whatsAppStatus);
        }

        Intent chooser = Intent.createChooser(shareIntent,
                getString(R.string.youtube_premium_share_title));

        if (!pinnedIntents.isEmpty()) {
            chooser.putExtra(Intent.EXTRA_INITIAL_INTENTS,
                    pinnedIntents.toArray(new Intent[0]));
        }

        startActivity(chooser);
    }

    /** Returns true if there is at least one activity that can handle the given intent. */
    private boolean canResolveIntent(Intent intent) {
        return !requireActivity().getPackageManager()
                .queryIntentActivities(intent, 0).isEmpty();
    }

    /**
     * Fires a PostHog analytics event, extracting userId from the JWT access token.
     */
    private void firePostHogEvent(String eventKey, JSONObject extraProps) {
        try {
            BraveActivity activity = BraveActivity.getBraveActivity();
            String accessToken = activity.getAccessToken();
            if (accessToken == null || accessToken.isEmpty()) return;

            String[] parts = accessToken.split("\\.");
            if (parts.length < 2) return;
            byte[] decoded = Base64.decode(parts[1], Base64.DEFAULT);
            JSONObject jwt = new JSONObject(new String(decoded, "UTF-8"));
            String userId = jwt.getString("_id");

            JSONObject payload = extraProps != null ? extraProps : new JSONObject();
            payload.put("app_version", activity.getCurrentAppVersion());
            // Attach the referrer's own code so mongo id <-> referral_code is
            // joinable from these referrer-side events in PostHog.
            String referralCode = jwt.optString("referralCode", "");
            if (!referralCode.isEmpty()) payload.put("referral_code", referralCode);

            PostHogUtil.PostHogWorkerTask task =
                    new PostHogUtil.PostHogWorkerTask(eventKey, userId, payload);
            task.executeOnExecutor(AsyncTask.THREAD_POOL_EXECUTOR);
        } catch (Exception e) {
            Log.e(TAG, "firePostHogEvent error: " + e.getMessage());
        }
    }

    @Override
    public void onDestroyView() {
        super.onDestroyView();
        cancelAutoDismiss();
        if (mPremiumCountdownTimer != null) {
            mPremiumCountdownTimer.cancel();
            mPremiumCountdownTimer = null;
        }
    }

    @Override
    public void onDismiss(@NonNull DialogInterface dialog) {
        super.onDismiss(dialog);
    }
}
