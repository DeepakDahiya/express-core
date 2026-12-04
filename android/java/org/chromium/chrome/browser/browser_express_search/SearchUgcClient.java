/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.net.Uri;

import androidx.annotation.Nullable;

import org.json.JSONException;
import org.json.JSONObject;

import org.chromium.base.ContextUtils;
import org.chromium.base.Log;
import org.chromium.base.ThreadUtils;
import org.chromium.base.task.AsyncTask;
import org.chromium.chrome.browser.InternetConnection;
import org.chromium.chrome.browser.app.BraveActivity;
import org.chromium.chrome.browser.browser_express_config.BrowserExpressConfigUtil;
import org.chromium.chrome.browser.ntp.BrowserExpressGetPostsUtil;
import org.chromium.chrome.browser.ntp.FeedSession;
import org.chromium.chrome.browser.ntp.Post;
import org.chromium.net.ChromiumNetworkAdapter;
import org.chromium.net.NetworkTrafficAnnotationTag;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;

/**
 * The app's side of the /v1/search API (browser-express-node docs/social-search.md). Answers are
 * kept a minute per search, so the button and the page opened from it share one call, and
 * concurrent asks for the same search share one request. Call on the UI thread; callbacks come
 * back on it.
 */
public final class SearchUgcClient {
    private static final String TAG = "SearchUgcClient";
    private static final String BASE_URL = "https://api.browser.express/v1/search";
    private static final int CONNECT_TIMEOUT_MS = 10000;
    private static final int READ_TIMEOUT_MS = 15000;
    /** How long an answer stands in for a new call (the button's counts move slowly). */
    private static final long CACHE_MS = 60_000;

    public interface LoadCallback {
        void onLoaded(SearchUgc result);

        /** {@code offline}: the device has no connection, rather than the call failing. */
        void onFailed(boolean offline);

        /**
         * The server has AI search switched off. The app's flag is already off; the caller goes
         * back to the page's own comments.
         */
        void onDisabled();
    }

    public interface ConversationCallback {
        /** The search's conversation; {@code created} false when someone had started it already. */
        void onStarted(String postId, @Nullable Post post, boolean created);

        void onFailed(String error);
    }

    private static SearchUgcClient sInstance;

    private final Map<String, SearchUgc> mCache = new HashMap<>();
    private final Map<String, List<LoadCallback>> mInFlight = new HashMap<>();

    public static SearchUgcClient get() {
        ThreadUtils.assertOnUiThread();
        if (sInstance == null) sInstance = new SearchUgcClient();
        return sInstance;
    }

    private SearchUgcClient() {}

    /** The same search however it was typed, as the server keys it. */
    public static String key(String query) {
        return query.trim().replaceAll("\\s+", " ").toLowerCase(Locale.ROOT);
    }

    /** A recent answer for {@code query}, or null. */
    public @Nullable SearchUgc cached(String query) {
        SearchUgc hit = mCache.get(key(query));
        if (hit == null) return null;
        if (System.currentTimeMillis() - hit.loadedAtMs > CACHE_MS) {
            mCache.remove(key(query));
            return null;
        }
        return hit;
    }

    /** Forgets the answer for {@code query}: the next load asks the server. */
    public void invalidate(String query) {
        mCache.remove(key(query));
    }

    /** What UGC has for {@code query}: the cached answer, else one call shared by every asker. */
    public void load(String query, LoadCallback callback) {
        String k = key(query);
        SearchUgc hit = cached(query);
        if (hit != null) {
            ThreadUtils.postOnUiThread(() -> callback.onLoaded(hit));
            return;
        }
        List<LoadCallback> waiting = mInFlight.get(k);
        if (waiting != null) {
            waiting.add(callback);
            return;
        }
        waiting = new ArrayList<>();
        waiting.add(callback);
        mInFlight.put(k, waiting);
        String token = accessToken();
        String url = Uri.parse(BASE_URL + "/ugc").buildUpon().appendQueryParameter("q", query)
                .build().toString();
        AsyncTask.THREAD_POOL_EXECUTOR.execute(() -> {
            JSONObject response = request("GET", url, null, token);
            boolean disabled = isDisabled(response);
            SearchUgc result = disabled ? null : SearchUgc.parse(response);
            ThreadUtils.postOnUiThread(() -> {
                List<LoadCallback> callbacks = mInFlight.remove(k);
                if (callbacks == null) return;
                if (disabled) {
                    BrowserExpressConfigUtil.setAiSearchEnabled(false);
                    mCache.clear();
                    for (LoadCallback cb : callbacks) cb.onDisabled();
                } else if (result != null) {
                    mCache.put(k, result);
                    for (LoadCallback cb : callbacks) cb.onLoaded(result);
                } else {
                    boolean offline = !Boolean.TRUE.equals(InternetConnection.isNetworkAvailable(
                            ContextUtils.getApplicationContext()));
                    for (LoadCallback cb : callbacks) cb.onFailed(offline);
                }
            });
        });
    }

    /** The user tapped Comments or "Watch the reactions" after a first-search fan started. */
    public void reportEngaged() {
        String token = accessToken();
        AsyncTask.THREAD_POOL_EXECUTOR.execute(
                () -> request("POST", BASE_URL + "/ugc/engaged", new JSONObject(), token));
    }

    /**
     * The user opened the results for {@code query} at {@code total} takes, and (exact post) got
     * to take {@code takeIndex} (1-based, 0 for none) of {@code postId}.
     */
    public void reportSeen(String query, int total, @Nullable String postId, int takeIndex) {
        JSONObject body = new JSONObject();
        try {
            body.put("q", query);
            body.put("total", total);
            if (postId != null) body.put("postId", postId);
            if (takeIndex > 0) body.put("takeIndex", takeIndex);
        } catch (JSONException e) {
            return;
        }
        String token = accessToken();
        AsyncTask.THREAD_POOL_EXECUTOR.execute(
                () -> request("POST", BASE_URL + "/ugc/seen", body, token));
        // The dot and count-up start from here next time.
        invalidate(query);
    }

    /** Starts (or finds) the conversation titled {@code query}. Needs a signed-in user. */
    public void startConversation(String query, ConversationCallback callback) {
        JSONObject body = new JSONObject();
        try {
            body.put("q", query);
        } catch (JSONException e) {
            callback.onFailed(e.getMessage());
            return;
        }
        String token = accessToken();
        AsyncTask.THREAD_POOL_EXECUTOR.execute(() -> {
            JSONObject response = request("POST", BASE_URL + "/conversation", body, token);
            JSONObject postJson = response != null ? response.optJSONObject("post") : null;
            String postId = postJson != null ? postJson.optString("_id", "") : "";
            Post post = null;
            if (postJson != null) {
                try {
                    post = BrowserExpressGetPostsUtil.parsePost(postJson);
                } catch (Exception e) {
                    post = null;
                }
            }
            final Post parsed = post;
            final boolean created = response != null && response.optBoolean("created", true);
            final String error = response != null ? response.optString("error", "") : "";
            final boolean disabled = isDisabled(response);
            ThreadUtils.postOnUiThread(() -> {
                invalidate(query);
                if (disabled) BrowserExpressConfigUtil.setAiSearchEnabled(false);
                if (!postId.isEmpty()) {
                    callback.onStarted(postId, parsed, created);
                } else {
                    callback.onFailed(error.isEmpty() ? "Could not start the conversation" : error);
                }
            });
        });
    }

    /** The server answered with AI search switched off ({@code enabled: false}). */
    private static boolean isDisabled(@Nullable JSONObject response) {
        return response != null && response.has("enabled") && !response.optBoolean("enabled", true);
    }

    private static @Nullable String accessToken() {
        try {
            return BraveActivity.getBraveActivity().getAccessToken();
        } catch (BraveActivity.BraveActivityNotFoundException e) {
            return null;
        }
    }

    /** One JSON call; null when it fails or the server says no. Runs on a worker thread. */
    private static @Nullable JSONObject request(
            String method, String url, @Nullable JSONObject body, @Nullable String token) {
        HttpURLConnection connection = null;
        try {
            connection = (HttpURLConnection) ChromiumNetworkAdapter.openConnection(
                    new URL(url), NetworkTrafficAnnotationTag.MISSING_TRAFFIC_ANNOTATION);
            connection.setConnectTimeout(CONNECT_TIMEOUT_MS);
            connection.setReadTimeout(READ_TIMEOUT_MS);
            connection.setRequestMethod(method);
            connection.setUseCaches(false);
            if (token != null && !token.isEmpty()) connection.setRequestProperty("Authorization", token);
            connection.setRequestProperty("Content-Type", "application/json");
            // The install and session the server keeps first-search taps and visits for.
            FeedSession.applyHeaders(connection);
            if (body != null) {
                connection.setDoOutput(true);
                try (OutputStream out = connection.getOutputStream()) {
                    out.write(body.toString().getBytes(StandardCharsets.UTF_8));
                }
            }
            int status = connection.getResponseCode();
            InputStream stream = status >= 200 && status < 300 ? connection.getInputStream()
                                                               : connection.getErrorStream();
            if (stream == null) return null;
            StringBuilder sb = new StringBuilder();
            try (BufferedReader reader = new BufferedReader(
                         new InputStreamReader(stream, StandardCharsets.UTF_8))) {
                String line;
                while ((line = reader.readLine()) != null) sb.append(line);
            }
            JSONObject json = new JSONObject(sb.toString());
            if (status < 200 || status >= 300) {
                Log.e(TAG, method + " " + url + " -> " + status + " " + json.optString("error"));
                // Keep the server's error for callers that show it.
                JSONObject failed = new JSONObject();
                failed.put("success", false);
                failed.put("error", json.optString("error", ""));
                if (json.has("enabled")) failed.put("enabled", json.optBoolean("enabled", true));
                return failed;
            }
            return json;
        } catch (IOException | JSONException e) {
            Log.e(TAG, method + " " + url + " failed: " + e);
            return null;
        } finally {
            if (connection != null) connection.disconnect();
        }
    }
}
