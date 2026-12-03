/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.ntp;

import android.annotation.SuppressLint;
import android.content.SharedPreferences;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

import androidx.annotation.Nullable;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import org.chromium.base.ContextUtils;
import org.chromium.base.Log;
import org.chromium.base.ThreadUtils;

import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.regex.Pattern;

/**
 * What the reader does with the feed and the stories in it, for the per-reader feed
 * (browser-express-node docs/feed-events.md). Events queue on disk and go to {@code POST
 * /v1/events} a few seconds after they happen and once more when the app goes to the background:
 *
 * <pre>
 * { network, language, events: [
 *     { eventId, type, clientTime, sessionId, requestId?, position?, postId?, ...fields } ] }
 * </pre>
 *
 * <ul>
 *   <li>{@code story_impression}: a feed card was on screen for half a second, once per card per
 *       feed page; {@code timeOnScreenMs}.
 *   <li>{@code take_view}: a take left the screen; {@code takeId}, {@code watchMs}, {@code
 *       lengthMs} (videos), {@code replays}, {@code soundOn}, {@code endedBy}.
 *   <li>{@code comments_open}: a story's comments closed; {@code timeSpentMs}, {@code
 *       scrollDepth}.
 *   <li>{@code share}: a share was started; {@code takeId}?, {@code channel}.
 *   <li>{@code not_interested}: {@code takeId}?, {@code reason}?. The server hides the story for
 *       this reader for good, so the feed card's undo holds it back while it shows ({@link
 *       #holdNotInterested}).
 *   <li>{@code session_start} ({@code entryPoint}) and {@code session_end} ({@code durationMs}):
 *       {@link FeedSession}.
 * </ul>
 *
 * <p>Votes, reactions and new comments are not sent: the server records those itself.
 *
 * <p>Each event gets its id and time when it happens. A batch being sent waits on disk in an
 * in-flight slot: a 200 removes it (rejected events included: they name an app bug), a 5xx or no
 * answer keeps it to send again unchanged, which the server dedupes by event id, a 400 drops it,
 * and a 429 waits a minute. Requests carry the {@link FeedSession} headers, without which the
 * server stores nothing.
 */
public final class FeedEvents {
    private static final String TAG = "FeedEvents";
    private static final String EVENTS_URL = "https://api.browser.express/v1/events";

    private static final String TYPE_STORY_IMPRESSION = "story_impression";
    private static final String TYPE_TAKE_VIEW = "take_view";
    private static final String TYPE_COMMENTS_OPEN = "comments_open";
    private static final String TYPE_SHARE = "share";
    private static final String TYPE_NOT_INTERESTED = "not_interested";
    private static final String TYPE_SESSION_START = "session_start";
    private static final String TYPE_SESSION_END = "session_end";

    /** The server's cap on one batch. */
    private static final int MAX_BATCH_EVENTS = 100;

    /** Events kept while nothing can be sent; the oldest go first past this. */
    private static final int MAX_PENDING_EVENTS = 1000;

    /** "Every few seconds": how long an event waits for others to go with it. */
    private static final long FLUSH_DELAY_MS = 5000;

    /** Pending events are written to disk this soon after one is added. */
    private static final long SAVE_DELAY_MS = 1000;

    private static final long RETRY_BASE_MS = 5000;
    private static final long RETRY_MAX_MS = 5 * 60 * 1000L;
    /** After a 429. The server allows 60 batches a minute per device. */
    private static final long RATE_LIMITED_WAIT_MS = 60 * 1000L;

    /** Batches one flush sends at most, so a long queue is spread over a few flushes. */
    private static final int MAX_BATCHES_PER_FLUSH = 5;

    private static final int HTTP_TIMEOUT_MS = 10000;
    private static final long MAX_DURATION_MS = 24L * 60 * 60 * 1000;

    private static final Pattern OBJECT_ID = Pattern.compile("^[0-9a-f]{24}$");

    private static final String PREFS = "browser_express_feed_events_v2";
    /** A JSON array of events not yet in a batch. */
    private static final String PREF_PENDING = "pending";
    /** The batch being sent: a JSON array of events. */
    private static final String PREF_INFLIGHT = "inflight";
    /** The old /v1/post/feed/events queue, never sent; cleared once. */
    private static final String OLD_PREFS = "browser_express_feed_events";

    private static final Object sLock = new Object();
    private static final AtomicBoolean sFlushRunning = new AtomicBoolean(false);
    private static final Handler sHandler = new Handler(Looper.getMainLooper());
    /** The flush when the app goes to the background, which also sends held events. */
    public static final String REASON_BACKGROUND = "background";

    private static final Runnable sScheduledFlush = () -> flushAsync("batch");
    private static final Runnable sScheduledSave = FeedEvents::savePending;

    /** Events waiting for a batch, oldest first; null until loaded from disk. */
    @Nullable private static List<JSONObject> sPending;

    /** Not interested taps the reader can still undo, by key. UI thread. */
    private static final Map<String, JSONObject> sHeld = new HashMap<>();

    private static volatile long sNextAttemptMs;
    private static volatile int sFailures;
    private static boolean sFlushScheduled;

    private FeedEvents() {}

    // ---------------------------------------------------------------------
    // Recording
    // ---------------------------------------------------------------------

    /** A feed card was on screen for at least half a second. */
    public static void recordStoryImpression(
            String postId, @Nullable FeedSlot slot, long timeOnScreenMs) {
        JSONObject event = event(TYPE_STORY_IMPRESSION, slot);
        if (!putPost(event, postId)) return;
        putDuration(event, "timeOnScreenMs", timeOnScreenMs);
        record(event);
    }

    /**
     * A take left the screen. {@code watchMs} is time playing for a video, time on screen for
     * anything else; {@code lengthMs} only for a video whose length is known (else 0). {@code
     * replays} and {@code soundOn} (null) only for a video.
     */
    public static void recordTakeView(
            String postId,
            String takeId,
            @Nullable FeedSlot slot,
            long watchMs,
            long lengthMs,
            int replays,
            @Nullable Boolean soundOn,
            String endedBy) {
        JSONObject event = event(TYPE_TAKE_VIEW, slot);
        if (!putPost(event, postId) || !isObjectId(takeId)) return;
        put(event, "takeId", takeId);
        putDuration(event, "watchMs", watchMs);
        if (lengthMs > 0) putDuration(event, "lengthMs", lengthMs);
        if (soundOn != null) {
            put(event, "replays", Math.max(0, Math.min(1000, replays)));
            put(event, "soundOn", soundOn);
        }
        put(event, "endedBy", endedBy);
        record(event);
    }

    /**
     * A story's comments closed after {@code timeSpentMs}, the reader having got {@code
     * scrollDepth} of the way through them (0 to 1, or negative when unknown).
     */
    public static void recordCommentsOpen(
            String postId, @Nullable FeedSlot slot, long timeSpentMs, double scrollDepth) {
        JSONObject event = event(TYPE_COMMENTS_OPEN, slot);
        if (!putPost(event, postId)) return;
        putDuration(event, "timeSpentMs", timeSpentMs);
        if (scrollDepth >= 0) put(event, "scrollDepth", Math.min(1.0, scrollDepth));
        record(event);
    }

    /** A share of the story, or of one of its takes, was started through {@code channel}. */
    public static void recordShare(
            String postId, @Nullable String takeId, @Nullable FeedSlot slot, String channel) {
        JSONObject event = event(TYPE_SHARE, slot);
        if (!putPost(event, postId)) return;
        if (isObjectId(takeId)) put(event, "takeId", takeId);
        put(event, "channel", truncate(channel == null ? "other" : channel, 64));
        record(event);
    }

    /** Not interested in the story, from one of its takes' menu ({@code takeId}) or its card's. */
    public static void recordNotInterested(
            String postId, @Nullable String takeId, @Nullable FeedSlot slot) {
        JSONObject event = notInterested(postId, takeId, slot);
        if (event != null) record(event);
    }

    /**
     * Not interested, from a feed card that can still undo it: the event waits under {@code key}
     * until {@link #releaseHeld} (the undo is gone) or {@link #cancelHeld} (undone). Anything
     * still held when the app goes to the background is sent. UI thread.
     */
    public static void holdNotInterested(String key, String postId, @Nullable FeedSlot slot) {
        JSONObject event = notInterested(postId, null, slot);
        if (event != null) sHeld.put(key, event);
    }

    /** Sends the held event under {@code key}, if any. UI thread. */
    public static void releaseHeld(String key) {
        JSONObject event = sHeld.remove(key);
        if (event != null) record(event);
    }

    /** Drops the held event under {@code key}: the reader took it back. UI thread. */
    public static void cancelHeld(String key) {
        sHeld.remove(key);
    }

    /** Sends every held event. UI thread. */
    public static void releaseAllHeld() {
        if (sHeld.isEmpty()) return;
        List<JSONObject> held = new ArrayList<>(sHeld.values());
        sHeld.clear();
        for (JSONObject event : held) record(event);
    }

    @Nullable
    private static JSONObject notInterested(
            String postId, @Nullable String takeId, @Nullable FeedSlot slot) {
        JSONObject event = event(TYPE_NOT_INTERESTED, slot);
        if (!putPost(event, postId)) return null;
        if (isObjectId(takeId)) put(event, "takeId", takeId);
        return event;
    }

    /** The app came to the front at {@code clientTimeMs}, opened through {@code entryPoint}. */
    static void recordSessionStart(String sessionId, long clientTimeMs, String entryPoint) {
        JSONObject event = event(TYPE_SESSION_START, null);
        put(event, "sessionId", sessionId);
        put(event, "clientTime", clientTimeMs);
        put(event, "entryPoint", entryPoint);
        record(event);
    }

    /** The app went to the background after {@code durationMs} in front (negative: unknown). */
    static void recordSessionEnd(String sessionId, long durationMs) {
        JSONObject event = event(TYPE_SESSION_END, null);
        put(event, "sessionId", sessionId);
        if (durationMs >= 0) putDuration(event, "durationMs", durationMs);
        record(event);
    }

    private static JSONObject event(String type, @Nullable FeedSlot slot) {
        JSONObject event = new JSONObject();
        put(event, "eventId", UUID.randomUUID().toString());
        put(event, "type", type);
        put(event, "clientTime", System.currentTimeMillis());
        // The session it happened in, which may be over by the time it is sent.
        put(event, "sessionId", FeedSession.sessionId());
        if (slot != null) {
            put(event, "requestId", slot.requestId);
            put(event, "position", slot.position);
        }
        return event;
    }

    /** @return false, leaving the event unsent, when {@code postId} isn't a real post's id. */
    private static boolean putPost(JSONObject event, @Nullable String postId) {
        if (!isObjectId(postId)) return false;
        put(event, "postId", postId);
        return true;
    }

    /** Whether {@code id} is a stored item's id rather than a local one (an unsent comment's). */
    public static boolean isObjectId(@Nullable String id) {
        return id != null && OBJECT_ID.matcher(id).matches();
    }

    private static void putDuration(JSONObject event, String key, long ms) {
        put(event, key, Math.max(0, Math.min(MAX_DURATION_MS, ms)));
    }

    private static String truncate(String value, int max) {
        return value.length() <= max ? value : value.substring(0, max);
    }

    private static void put(JSONObject event, String key, Object value) {
        try {
            event.put(key, value);
        } catch (JSONException e) {
            Log.e(TAG, "Could not set " + key + ": " + e.getMessage());
        }
    }

    private static void record(JSONObject event) {
        synchronized (sLock) {
            List<JSONObject> pending = pending();
            pending.add(event);
            while (pending.size() > MAX_PENDING_EVENTS) pending.remove(0);
        }
        sHandler.post(
                () -> {
                    sHandler.removeCallbacks(sScheduledSave);
                    sHandler.postDelayed(sScheduledSave, SAVE_DELAY_MS);
                    scheduleFlush(FLUSH_DELAY_MS);
                });
    }

    /** Sends what is waiting in {@code delayMs}, unless a send is already due sooner. UI thread. */
    private static void scheduleFlush(long delayMs) {
        if (sFlushScheduled) return;
        sFlushScheduled = true;
        long wait = Math.max(delayMs, sNextAttemptMs - SystemClock.elapsedRealtime());
        sHandler.postDelayed(sScheduledFlush, Math.max(0, wait));
    }

    // ---------------------------------------------------------------------
    // Sending
    // ---------------------------------------------------------------------

    /**
     * Saves what is waiting and sends it, off the calling thread. Cheap to call often: with a
     * send already under way or a wait after a failure, it only saves.
     */
    public static void flushAsync(String reason) {
        if (ThreadUtils.runningOnUiThread()) {
            sHandler.removeCallbacks(sScheduledFlush);
            sFlushScheduled = false;
            // Going to the background: the undo is out of sight, so the tap stands, and goes in
            // this flush rather than the next.
            if (REASON_BACKGROUND.equals(reason)) releaseAllHeld();
        }
        savePending();
        if (SystemClock.elapsedRealtime() < sNextAttemptMs) {
            sHandler.post(() -> scheduleFlush(0));
            return;
        }
        if (!sFlushRunning.compareAndSet(false, true)) return;
        new Thread(
                        () -> {
                            try {
                                flush(reason);
                            } catch (Throwable t) {
                                Log.e(TAG, "Sending feed events failed: " + t.getMessage());
                            } finally {
                                sFlushRunning.set(false);
                            }
                            // What came in while this flush ran goes in the next one.
                            if (hasWaitingEvents()) {
                                sHandler.post(() -> scheduleFlush(FLUSH_DELAY_MS));
                            }
                        },
                        "FeedEventsFlush")
                .start();
    }

    private static boolean hasWaitingEvents() {
        synchronized (sLock) {
            return !pending().isEmpty() || prefs().contains(PREF_INFLIGHT);
        }
    }

    private static void flush(String reason) {
        for (int i = 0; i < MAX_BATCHES_PER_FLUSH; i++) {
            JSONArray batch = takeBatch();
            if (batch == null) return;
            if (!handleResult(send(batch), reason)) return;
        }
    }

    /**
     * The batch to send: the one an earlier send left unanswered, else up to {@link
     * #MAX_BATCH_EVENTS} waiting events, moved to the in-flight slot. Null when there is nothing.
     *
     * <p>The new batch is committed, not applied: it must be on disk before it is sent, or a
     * process killed mid-send would lose it. This runs on the sending thread.
     */
    @SuppressLint("ApplySharedPref")
    @Nullable
    private static JSONArray takeBatch() {
        synchronized (sLock) {
            String inflight = prefs().getString(PREF_INFLIGHT, null);
            if (inflight != null) {
                try {
                    JSONArray events = new JSONArray(inflight);
                    if (events.length() > 0) return events;
                } catch (JSONException e) {
                    Log.e(TAG, "Dropping an unreadable batch: " + e.getMessage());
                }
                prefs().edit().remove(PREF_INFLIGHT).commit();
            }

            List<JSONObject> pending = pending();
            if (pending.isEmpty()) return null;
            int count = Math.min(MAX_BATCH_EVENTS, pending.size());
            JSONArray batch = new JSONArray();
            for (int i = 0; i < count; i++) batch.put(pending.get(i));
            pending.subList(0, count).clear();
            SharedPreferences.Editor editor =
                    prefs().edit().putString(PREF_INFLIGHT, batch.toString());
            if (pending.isEmpty()) {
                editor.remove(PREF_PENDING);
            } else {
                editor.putString(PREF_PENDING, new JSONArray(pending).toString());
            }
            editor.commit();
            return batch;
        }
    }

    /** @return whether the flush may go on to the next batch. */
    private static boolean handleResult(int code, String reason) {
        if ((code >= 200 && code < 300)
                || code == HttpURLConnection.HTTP_BAD_REQUEST
                || code == HttpURLConnection.HTTP_ENTITY_TOO_LARGE) {
            if (code >= 300) {
                // The batch itself is wrong; sending it again would fail the same way.
                Log.e(TAG, "Feed events refused (" + code + "), dropping the batch");
            }
            synchronized (sLock) {
                prefs().edit().remove(PREF_INFLIGHT).apply();
            }
            sFailures = 0;
            sNextAttemptMs = 0;
            return true;
        }
        long delay;
        if (code == 429) {
            delay = RATE_LIMITED_WAIT_MS;
        } else {
            // No answer or a server failure: the batch stays in flight, to go again as it is.
            int failures = ++sFailures;
            delay = Math.min(RETRY_MAX_MS, RETRY_BASE_MS << Math.min(failures - 1, 10));
        }
        sNextAttemptMs = SystemClock.elapsedRealtime() + delay;
        Log.w(TAG, "Feed events not sent (" + code + ", " + reason + "), retry in "
                + (delay / 1000) + "s");
        sHandler.post(() -> scheduleFlush(0));
        return false;
    }

    /** @return the HTTP status, or -1 when there was no answer. */
    private static int send(JSONArray events) {
        HttpURLConnection connection = null;
        try {
            JSONObject body = new JSONObject();
            body.put("network", FeedSession.network());
            body.put("language", FeedSession.language());
            body.put("events", events);

            connection = (HttpURLConnection) new URL(EVENTS_URL).openConnection();
            connection.setRequestMethod("POST");
            connection.setRequestProperty("Content-Type", "application/json");
            FeedSession.applyHeaders(connection);
            // Signed in, the server also records the account; the device id alone is enough.
            String token = FeedSession.accessToken();
            if (token != null) connection.setRequestProperty("Authorization", "Bearer " + token);
            connection.setConnectTimeout(HTTP_TIMEOUT_MS);
            connection.setReadTimeout(HTTP_TIMEOUT_MS);
            connection.setDoOutput(true);
            try (OutputStream out = connection.getOutputStream()) {
                out.write(body.toString().getBytes(StandardCharsets.UTF_8));
            }
            int code = connection.getResponseCode();
            if (code >= 200 && code < 300) logRejected(connection);
            return code;
        } catch (Exception e) {
            Log.e(TAG, "Feed events not sent: " + e.getMessage());
            return -1;
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    /** Events the server turned down name an app bug; debug builds say which. */
    private static void logRejected(HttpURLConnection connection) {
        try (java.io.InputStream in = connection.getInputStream()) {
            java.io.ByteArrayOutputStream bytes = new java.io.ByteArrayOutputStream();
            byte[] buffer = new byte[4096];
            int read;
            while ((read = in.read(buffer)) != -1) bytes.write(buffer, 0, read);
            JSONObject response = new JSONObject(bytes.toString(StandardCharsets.UTF_8.name()));
            JSONArray rejected = response.optJSONArray("rejected");
            if (rejected != null && rejected.length() > 0) {
                Log.w(TAG, "Feed events rejected: " + rejected);
            }
        } catch (Exception e) {
            // Only diagnostics.
        }
    }

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------

    /** The waiting events, loaded from disk on first use. Call under {@link #sLock}. */
    private static List<JSONObject> pending() {
        if (sPending != null) return sPending;
        sPending = new ArrayList<>();
        // The queue of the old events endpoint, which never existed: nothing in it can be sent.
        ContextUtils.getApplicationContext()
                .getSharedPreferences(OLD_PREFS, 0)
                .edit()
                .clear()
                .apply();
        String raw = prefs().getString(PREF_PENDING, null);
        if (raw == null) return sPending;
        try {
            JSONArray events = new JSONArray(raw);
            for (int i = 0; i < events.length(); i++) {
                JSONObject event = events.optJSONObject(i);
                if (event != null) sPending.add(event);
            }
        } catch (JSONException e) {
            Log.e(TAG, "Dropping unreadable feed events: " + e.getMessage());
        }
        return sPending;
    }

    private static void savePending() {
        synchronized (sLock) {
            List<JSONObject> pending = pending();
            SharedPreferences.Editor editor = prefs().edit();
            if (pending.isEmpty()) {
                editor.remove(PREF_PENDING);
            } else {
                editor.putString(PREF_PENDING, new JSONArray(pending).toString());
            }
            editor.apply();
        }
    }

    private static SharedPreferences prefs() {
        return ContextUtils.getApplicationContext().getSharedPreferences(PREFS, 0);
    }
}
