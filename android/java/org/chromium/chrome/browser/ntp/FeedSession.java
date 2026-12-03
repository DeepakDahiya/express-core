/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.ntp;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import androidx.annotation.Nullable;

import org.chromium.base.ApplicationState;
import org.chromium.base.ApplicationStatus;
import org.chromium.base.BravePreferenceKeys;
import org.chromium.base.ContextUtils;
import org.chromium.base.ThreadUtils;
import org.chromium.chrome.browser.referral.ReferralHelper;

import java.net.HttpURLConnection;
import java.util.Locale;
import java.util.UUID;

/**
 * Who is asking, for the per-reader feed (browser-express-node docs/feed-events.md): the install's
 * device id, the app session and the app version, sent as headers on every API request, and the
 * {@code session_start} / {@code session_end} events that bracket each session.
 *
 * <p>A session is one stretch of the app in front: a new id each time it comes to the front, the
 * same id for as long as it stays there. The server caches each reader's ranked feed per session,
 * so the id must not change while they scroll.
 *
 * <p>{@link #init} (UI thread, once the app is up) starts watching the app come and go. The
 * session start is recorded a moment after the app comes to the front, once the intent that
 * brought it there has said whether it was a notification or a share link ({@link
 * #noteEntryPoint}); on a cold start the activity reads its intent only after native has loaded.
 */
public final class FeedSession {
    private static final String API_HOST = "api.browser.express";

    public static final String ENTRY_PUSH = "push";
    public static final String ENTRY_SHARE_LINK = "share_link";
    public static final String ENTRY_ORGANIC = "organic";

    /**
     * How long after coming to the front the session start waits for the intent that brought the
     * app there. A cold start reads it once native has loaded, which takes a few seconds on slow
     * phones.
     */
    private static final long ENTRY_POINT_WAIT_MS = 5000;

    /** An entry point noted this long before the app came to the front still counts for it. */
    private static final long ENTRY_POINT_LEAD_MS = 3000;

    private static volatile String sSessionId = UUID.randomUUID().toString();
    @Nullable private static volatile String sAppVersion;

    private static boolean sWatching;
    private static boolean sInFront;
    /** Whether a session has been in front yet; the next one gets a new id. */
    private static boolean sHadSession;
    /** {@link SystemClock#elapsedRealtime} and wall time when the session came to the front. */
    private static long sFrontSinceMs = -1;

    private static long sFrontSinceWallMs;
    /** Time in front before the current stretch, for {@link #foregroundClockMs}. */
    private static long sFrontTotalMs;

    /** The session start not yet recorded, waiting for its entry point. */
    private static boolean sStartPending;

    @Nullable private static String sEntryPoint;
    private static long sEntryPointAtMs = -1;

    private static final Handler sHandler = new Handler(Looper.getMainLooper());
    private static final Runnable sRecordStart = FeedSession::recordSessionStart;

    private FeedSession() {}

    /** Starts the sessions. UI thread; later calls do nothing. */
    public static void init() {
        ThreadUtils.assertOnUiThread();
        if (sWatching) return;
        sWatching = true;
        ApplicationStatus.registerApplicationStateListener(FeedSession::onApplicationStateChange);
        // The app is already up by the time this runs.
        int state = ApplicationStatus.getStateForApplication();
        if (isFront(state)) comeToFront();
    }

    private static void onApplicationStateChange(int state) {
        boolean front = isFront(state);
        if (front && !sInFront) {
            comeToFront();
        } else if (!front && sInFront) {
            goToBack();
        }
    }

    private static boolean isFront(int state) {
        return state == ApplicationState.HAS_RUNNING_ACTIVITIES
                || state == ApplicationState.HAS_PAUSED_ACTIVITIES;
    }

    private static void comeToFront() {
        sInFront = true;
        // The first session already has its id: requests made before init used it.
        if (sHadSession) sSessionId = UUID.randomUUID().toString();
        sHadSession = true;
        sFrontSinceMs = SystemClock.elapsedRealtime();
        sFrontSinceWallMs = System.currentTimeMillis();
        sStartPending = true;
        sHandler.removeCallbacks(sRecordStart);
        sHandler.postDelayed(sRecordStart, ENTRY_POINT_WAIT_MS);
    }

    private static void goToBack() {
        // A session too short to have learned its entry point still starts before it ends.
        sHandler.removeCallbacks(sRecordStart);
        if (sStartPending) recordSessionStart();
        long now = SystemClock.elapsedRealtime();
        long durationMs = sFrontSinceMs >= 0 ? now - sFrontSinceMs : -1;
        if (sFrontSinceMs >= 0) sFrontTotalMs += now - sFrontSinceMs;
        sFrontSinceMs = -1;
        sInFront = false;
        // Whatever was on screen stops being seen: open take views end here.
        TakeViews.endAll(TakeViews.ENDED_APP_CLOSED);
        FeedEvents.recordSessionEnd(sSessionId, durationMs);
        FeedEvents.flushAsync(FeedEvents.REASON_BACKGROUND);
    }

    private static void recordSessionStart() {
        if (!sStartPending) return;
        sStartPending = false;
        String entryPoint = ENTRY_ORGANIC;
        if (sEntryPoint != null
                && sEntryPointAtMs >= sFrontSinceMs - ENTRY_POINT_LEAD_MS
                && sFrontSinceMs >= 0) {
            entryPoint = sEntryPoint;
        }
        sEntryPoint = null;
        sEntryPointAtMs = -1;
        FeedEvents.recordSessionStart(sSessionId, sFrontSinceWallMs, entryPoint);
    }

    /**
     * The app was opened by a notification ({@link #ENTRY_PUSH}) or a share link ({@link
     * #ENTRY_SHARE_LINK}). Call where the intent is handled, on the UI thread.
     */
    public static void noteEntryPoint(String entryPoint) {
        ThreadUtils.assertOnUiThread();
        sEntryPoint = entryPoint;
        sEntryPointAtMs = SystemClock.elapsedRealtime();
        // Learned after the start was recorded, e.g. a share link pending sign-in: too late.
    }

    /** The current session's id: the {@code X-Session-Id} header. */
    public static String sessionId() {
        return sSessionId;
    }

    /** Whether the app is in front. */
    public static boolean isInFront() {
        return sInFront;
    }

    /**
     * Milliseconds the app has spent in front, on a clock that stands still while it is in the
     * background. Time on screen is measured on it, so a sheet left open while the reader is in
     * another app doesn't count. UI thread.
     */
    public static long foregroundClockMs() {
        long running = sFrontSinceMs >= 0 ? SystemClock.elapsedRealtime() - sFrontSinceMs : 0;
        return sFrontTotalMs + running;
    }

    /** The session the app signed in with (guest or account), or null signed out. */
    @Nullable
    public static String accessToken() {
        String token =
                ContextUtils.getApplicationContext()
                        .getSharedPreferences(BravePreferenceKeys.BROWSER_EXPRESS_ACCESS_TOKEN, 0)
                        .getString("AccessToken", null);
        return token == null || token.isEmpty() ? null : token;
    }

    /** The install id the backend knows this device by (login, referral, push). */
    public static String deviceId() {
        return ReferralHelper.getStableDeviceId();
    }

    /** The app's version name, e.g. "0.0.304". */
    @Nullable
    public static String appVersion() {
        String version = sAppVersion;
        if (version != null) return version;
        try {
            Context context = ContextUtils.getApplicationContext();
            PackageInfo info =
                    context.getPackageManager().getPackageInfo(context.getPackageName(), 0);
            version = info != null ? info.versionName : null;
        } catch (Exception e) {
            version = null;
        }
        sAppVersion = version;
        return version;
    }

    /** The language the app's interface is in, e.g. "en" or "hi". */
    public static String language() {
        Locale locale =
                ContextUtils.getApplicationContext()
                        .getResources()
                        .getConfiguration()
                        .getLocales()
                        .get(0);
        if (locale == null) locale = Locale.getDefault();
        return locale.getLanguage();
    }

    /** The connection the app is on: "wifi", "cellular" or "none" (anything else: "other"). */
    public static String network() {
        try {
            ConnectivityManager connectivity =
                    (ConnectivityManager)
                            ContextUtils.getApplicationContext()
                                    .getSystemService(Context.CONNECTIVITY_SERVICE);
            if (connectivity == null) return "none";
            Network active = connectivity.getActiveNetwork();
            NetworkCapabilities capabilities =
                    active != null ? connectivity.getNetworkCapabilities(active) : null;
            if (capabilities == null) return "none";
            if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                    || capabilities.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                return "wifi";
            }
            if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                return "cellular";
            }
            return "other";
        } catch (Exception e) {
            // No ACCESS_NETWORK_STATE, or the service failed: the field is only a hint.
            return "other";
        }
    }

    /**
     * Adds {@code X-Device-Id}, {@code X-Session-Id} and {@code X-App-Version} to a request for the
     * Browser Express API. Requests to any other host are left alone. Call before connecting.
     */
    public static void applyHeaders(@Nullable HttpURLConnection connection) {
        if (connection == null || connection.getURL() == null) return;
        if (!API_HOST.equalsIgnoreCase(connection.getURL().getHost())) return;
        try {
            String deviceId = deviceId();
            if (deviceId != null && !deviceId.isEmpty()) {
                connection.setRequestProperty("X-Device-Id", deviceId);
            }
            connection.setRequestProperty("X-Session-Id", sessionId());
            String version = appVersion();
            if (version != null && !version.isEmpty()) {
                connection.setRequestProperty("X-App-Version", version);
            }
        } catch (IllegalStateException e) {
            // Already connected: the request goes without them rather than failing.
        }
    }
}
