/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.ntp;

import android.content.Context;
import android.content.SharedPreferences;

import androidx.annotation.Nullable;

import org.json.JSONArray;
import org.json.JSONObject;

import org.chromium.base.ContextUtils;
import org.chromium.base.Log;
import org.chromium.base.ObserverList;
import org.chromium.base.task.PostTask;
import org.chromium.base.task.TaskTraits;
import org.chromium.chrome.R;
import org.chromium.net.ChromiumNetworkAdapter;
import org.chromium.net.NetworkTrafficAnnotationTag;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/**
 * The reader's feed controls (browser-express-node docs/feed-events.md, "Reader controls"): muted
 * topics and hashtags, and "Reset my feed". The server keeps them per account when signed in,
 * else per device, and honours them from the next feed page.
 *
 * <p>The app keeps its own copy of the mutes too, so cards already loaded can go at once and a
 * page that was on its way when the reader muted leaves them out. Every answer from the server
 * replaces that copy. Callbacks run on the UI thread.
 */
public final class FeedControls {
    private static final String TAG = "FeedControls";
    private static final String BASE_URL = "https://api.browser.express/v1/feed/";
    private static final int TIMEOUT_MS = 15000;

    private static final String PREFS = "browser_express_feed_controls";
    private static final String PREF_TOPICS = "muted_topics";
    private static final String PREF_HASHTAGS = "muted_hashtags";

    /** What the server says the reader has muted, and what can be muted. */
    public static final class State {
        public final List<String> mutedTopics;
        public final List<String> mutedHashtags;
        /** Every topic a reader can mute (the post categories). */
        public final List<String> topics;

        State(List<String> mutedTopics, List<String> mutedHashtags, List<String> topics) {
            this.mutedTopics = mutedTopics;
            this.mutedHashtags = mutedHashtags;
            this.topics = topics;
        }
    }

    /** Gets the controls after a load or a change; null when the request failed. */
    public interface Callback {
        void onResult(@Nullable State state);
    }

    /** Told when the reader resets their feed, which then loads again from its first page. */
    public interface ResetListener {
        void onFeedReset();
    }

    private static final ObserverList<ResetListener> sResetListeners = new ObserverList<>();
    private static int sResetCount;

    @Nullable private static Set<String> sMutedTopics;
    @Nullable private static Set<String> sMutedHashtags;

    private FeedControls() {}

    // ---------------------------------------------------------------------
    // The local copy
    // ---------------------------------------------------------------------

    /** Whether the reader muted {@code post}'s topic or hashtag. UI thread. */
    public static boolean isMuted(@Nullable Post post) {
        if (post == null) return false;
        String category = post.getCategory();
        if (category != null && mutedTopics().contains(category.toLowerCase(Locale.ROOT))) {
            return true;
        }
        String hashtag = normalizeHashtag(post.getHashtag());
        return hashtag != null && mutedHashtags().contains(hashtag);
    }

    /** {@code value} as the server stores a muted hashtag: letters and digits, lower case. */
    @Nullable
    public static String normalizeHashtag(@Nullable String value) {
        if (value == null) return null;
        String cleaned = value.replaceAll("[^\\p{L}\\p{M}\\p{N}]", "");
        if (cleaned.length() > 40) cleaned = cleaned.substring(0, 40);
        cleaned = cleaned.toLowerCase(Locale.ROOT);
        return cleaned.isEmpty() ? null : cleaned;
    }

    /** How a topic reads in a sentence: "sports", "India", "cars and bikes". */
    public static String topicLabel(Context context, String topic) {
        switch (topic) {
            case "india":
                return context.getString(R.string.browser_express_feed_topic_india);
            case "tech":
                return context.getString(R.string.browser_express_feed_topic_tech);
            case "auto":
                return context.getString(R.string.browser_express_feed_topic_auto);
            default:
                return topic;
        }
    }

    /** A topic as a settings row title: "Sports", "India", "Cars and bikes". */
    public static String topicTitle(Context context, String topic) {
        String label = topicLabel(context, topic);
        if (label.isEmpty()) return label;
        return label.substring(0, 1).toUpperCase(Locale.getDefault()) + label.substring(1);
    }

    private static Set<String> mutedTopics() {
        if (sMutedTopics == null) {
            sMutedTopics = new HashSet<>(prefs().getStringSet(PREF_TOPICS, Collections.emptySet()));
        }
        return sMutedTopics;
    }

    private static Set<String> mutedHashtags() {
        if (sMutedHashtags == null) {
            sMutedHashtags =
                    new HashSet<>(prefs().getStringSet(PREF_HASHTAGS, Collections.emptySet()));
        }
        return sMutedHashtags;
    }

    private static void saveLocal() {
        prefs().edit()
                .putStringSet(PREF_TOPICS, new HashSet<>(mutedTopics()))
                .putStringSet(PREF_HASHTAGS, new HashSet<>(mutedHashtags()))
                .apply();
    }

    private static void adopt(State state) {
        sMutedTopics = new HashSet<>();
        for (String topic : state.mutedTopics) sMutedTopics.add(topic.toLowerCase(Locale.ROOT));
        sMutedHashtags = new HashSet<>();
        for (String hashtag : state.mutedHashtags) {
            String normalized = normalizeHashtag(hashtag);
            if (normalized != null) sMutedHashtags.add(normalized);
        }
        saveLocal();
    }

    private static SharedPreferences prefs() {
        return ContextUtils.getApplicationContext().getSharedPreferences(PREFS, 0);
    }

    // ---------------------------------------------------------------------
    // Reset listeners
    // ---------------------------------------------------------------------

    public static void addResetListener(ResetListener listener) {
        sResetListeners.addObserver(listener);
    }

    public static void removeResetListener(ResetListener listener) {
        sResetListeners.removeObserver(listener);
    }

    /** Goes up by one on every reset, so a feed that missed it can tell. */
    public static int resetCount() {
        return sResetCount;
    }

    // ---------------------------------------------------------------------
    // Requests
    // ---------------------------------------------------------------------

    /** {@code GET /v1/feed/controls}. */
    public static void load(Callback callback) {
        request("GET", "controls", null, callback);
    }

    /**
     * Mutes ({@code muted}) or unmutes a topic, a post category. The local copy changes at once;
     * the server's answer then replaces it.
     */
    public static void setTopicMuted(String topic, boolean muted, @Nullable Callback callback) {
        String value = topic.toLowerCase(Locale.ROOT);
        if (muted) {
            mutedTopics().add(value);
        } else {
            mutedTopics().remove(value);
        }
        saveLocal();
        request("POST", "mute", body("topic", value, muted), callback);
    }

    /** Mutes ({@code muted}) or unmutes a hashtag, given with or without its "#". */
    public static void setHashtagMuted(String hashtag, boolean muted, @Nullable Callback callback) {
        String value = normalizeHashtag(hashtag);
        if (value == null) return;
        if (muted) {
            mutedHashtags().add(value);
        } else {
            mutedHashtags().remove(value);
        }
        saveLocal();
        request("POST", "mute", body("hashtag", value, muted), callback);
    }

    /**
     * {@code POST /v1/feed/reset}: the server forgets what the feed learned about the reader;
     * mutes and not-interested stories stay. On success every open feed loads again from its
     * first page. {@code done} gets whether it worked.
     */
    public static void reset(org.chromium.base.Callback<Boolean> done) {
        request(
                "POST",
                "reset",
                new JSONObject(),
                state -> {
                    boolean ok = state != null;
                    if (ok) {
                        sResetCount++;
                        for (ResetListener listener : sResetListeners) listener.onFeedReset();
                    }
                    done.onResult(ok);
                });
    }

    private static JSONObject body(String field, String value, boolean muted) {
        JSONObject body = new JSONObject();
        try {
            body.put(field, value);
            if (!muted) body.put("muted", false);
        } catch (Exception e) {
            Log.e(TAG, "Could not build the request: " + e.getMessage());
        }
        return body;
    }

    private static void request(
            String method, String path, @Nullable JSONObject body, @Nullable Callback callback) {
        String token = FeedSession.accessToken();
        PostTask.postTask(
                TaskTraits.USER_VISIBLE,
                () -> {
                    JSONObject response = send(method, path, body, token);
                    PostTask.postTask(
                            TaskTraits.UI_DEFAULT,
                            () -> {
                                State state = response != null ? parse(response) : null;
                                // A reset answers without lists; anything else updates the copy.
                                if (state != null && response.has("mutedTopics")) adopt(state);
                                if (callback != null) callback.onResult(state);
                            });
                });
    }

    /** The answer when it was {@code success: true}, else null. */
    @Nullable
    private static JSONObject send(
            String method, String path, @Nullable JSONObject body, @Nullable String token) {
        HttpURLConnection connection = null;
        try {
            URL url = new URL(BASE_URL + path);
            connection =
                    (HttpURLConnection)
                            ChromiumNetworkAdapter.openConnection(
                                    url, NetworkTrafficAnnotationTag.MISSING_TRAFFIC_ANNOTATION);
            connection.setRequestMethod(method);
            connection.setConnectTimeout(TIMEOUT_MS);
            connection.setReadTimeout(TIMEOUT_MS);
            connection.setUseCaches(false);
            connection.setRequestProperty("Content-Type", "application/json");
            FeedSession.applyHeaders(connection);
            if (token != null) connection.setRequestProperty("Authorization", token);
            if (body != null && "POST".equals(method)) {
                connection.setDoOutput(true);
                try (OutputStream out = connection.getOutputStream()) {
                    out.write(body.toString().getBytes(StandardCharsets.UTF_8));
                }
            }
            int code = connection.getResponseCode();
            if (code < 200 || code >= 300) {
                Log.w(TAG, method + " " + path + " failed: HTTP " + code);
                return null;
            }
            StringBuilder text = new StringBuilder();
            try (BufferedReader reader =
                    new BufferedReader(
                            new InputStreamReader(
                                    connection.getInputStream(), StandardCharsets.UTF_8))) {
                String line;
                while ((line = reader.readLine()) != null) text.append(line);
            }
            JSONObject response = new JSONObject(text.toString());
            return response.optBoolean("success", false) ? response : null;
        } catch (Exception e) {
            Log.w(TAG, method + " " + path + " failed: " + e.getMessage());
            return null;
        } finally {
            if (connection != null) connection.disconnect();
        }
    }

    private static State parse(JSONObject response) {
        return new State(
                strings(response.optJSONArray("mutedTopics")),
                strings(response.optJSONArray("mutedHashtags")),
                strings(response.optJSONArray("topics")));
    }

    private static List<String> strings(@Nullable JSONArray array) {
        List<String> values = new ArrayList<>();
        for (int i = 0; array != null && i < array.length(); i++) {
            String value = array.optString(i, "").trim();
            if (!value.isEmpty()) values.add(value);
        }
        return values;
    }
}
