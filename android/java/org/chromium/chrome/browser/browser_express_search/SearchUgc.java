/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import androidx.annotation.Nullable;

import org.json.JSONArray;
import org.json.JSONObject;

import org.chromium.base.Log;
import org.chromium.chrome.browser.app.helpers.ProfileAvatar;
import org.chromium.chrome.browser.browser_express_comments.BrowserExpressGetCommentsUtil;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.ntp.BrowserExpressGetPostsUtil;
import org.chromium.chrome.browser.ntp.Post;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * What UGC has for one web search: GET /v1/search/ugc (browser-express-node
 * docs/social-search.md, handoff spec/01-routing-and-data.md). One answer per search drives both
 * the Comments button and the results page. Immutable once parsed.
 */
public final class SearchUgc {
    private static final String TAG = "SearchUgc";

    public static final String EXACT = "exact";
    public static final String COMPILED = "compiled";
    public static final String PARTIAL = "partial";
    public static final String NONE = "none";

    /** A real person, with their picture or their default face. */
    public static final class Avatar {
        public final String userId;
        public final String username;
        public final @Nullable String avatarUrl;

        public Avatar(String userId, String username, @Nullable String avatarUrl) {
            this.userId = userId;
            this.username = username;
            this.avatarUrl = avatarUrl;
        }

        /** The picture to draw: theirs, else the default face their id picks. */
        public @Nullable String face() {
            return ProfileAvatar.resolve(avatarUrl, userId);
        }

        static @Nullable Avatar parse(@Nullable JSONObject o) {
            if (o == null) return null;
            String id = o.optString("userId", "");
            String username = o.optString("username", "");
            if (id.isEmpty() || username.isEmpty()) return null;
            String avatar = o.isNull("avatar") ? null : o.optString("avatar", null);
            return new Avatar(id, username, avatar);
        }
    }

    public final String searchCase;
    /** The user's search, tidied by the server, shown verbatim. */
    public final String query;
    /** Takes available (0 for none). */
    public final int total;
    public final int newSinceLastVisit;
    public final int lastSeenTotal;
    /** Taps through the first-search fan so far, 0–2; the fan plays while below 2. */
    public final int firstSearchEngagements;
    public final List<Avatar> buttonAvatars;
    /** Five takes for the first-search fan, pictures and videos first. */
    public final List<Comment> fanTakes;
    /** The search words the results are about; empty for none. */
    public final List<String> matchedWords;

    // Case 2 (exact).
    public final @Nullable Post exactPost;
    /** The post's stream, its first 8 takes in stream order. */
    public final List<Comment> exactTakes;
    /** 1-based take the user got to last time; 0 when they haven't watched any. */
    public final int lastSeenIndex;
    /** Started through Start conversation: the quoted search heads its stream. */
    public final boolean newConversation;
    public final @Nullable String startedBy;

    // Case 1 (compiled).
    public final List<Comment> compiledTakes;
    /** The takes as the server sent them, for the stream (it parses its own copies). */
    public final String compiledTakesJson;
    /** "#Topic" without the "#"; null when there is none. */
    public final @Nullable String topicHashtag;

    /** Cases 1 and 2: "MORE ON" feed cards. */
    public final List<Post> morePosts;

    // Case 3 (partial).
    public final List<Post> partialPosts;
    /** Matched words in {@link #query}, UTF-16 offsets. */
    public final List<int[]> queryMatches;
    /** The glow tint, already clamped to stay visible on ink. */
    public final int topTint;

    // Cases 3 and 4.
    /** Real people active around the search; under 3 means the composer shows emoji only. */
    public final List<Avatar> composerAvatars;

    // Case 4 (none).
    public final List<Post> trending;

    public final long loadedAtMs;

    private SearchUgc(JSONObject o) {
        String c = o.optString("searchCase", NONE);
        searchCase = EXACT.equals(c) || COMPILED.equals(c) || PARTIAL.equals(c) ? c : NONE;
        query = o.optString("query", "");
        total = Math.max(0, o.optInt("total", 0));
        newSinceLastVisit = Math.max(0, o.optInt("newSinceLastVisit", 0));
        lastSeenTotal = Math.max(0, o.optInt("lastSeenTotal", 0));
        firstSearchEngagements = Math.max(0, Math.min(2, o.optInt("firstSearchEngagements", 0)));
        buttonAvatars = avatars(o.optJSONArray("buttonAvatars"));
        fanTakes = takes(o.optJSONArray("fanTakes"));
        matchedWords = strings(o.optJSONArray("matchedWords"));

        JSONObject exact = o.optJSONObject("exact");
        if (EXACT.equals(searchCase) && exact != null) {
            exactPost = post(exact.optJSONObject("post"));
            exactTakes = takes(exact.optJSONArray("takes"));
            lastSeenIndex = exact.isNull("lastSeenIndex") ? 0 : Math.max(0, exact.optInt("lastSeenIndex", 0));
            newConversation = exact.optBoolean("newConversation", false);
            startedBy = exact.isNull("startedBy") ? null : exact.optString("startedBy", null);
        } else {
            exactPost = null;
            exactTakes = Collections.emptyList();
            lastSeenIndex = 0;
            newConversation = false;
            startedBy = null;
        }

        JSONObject compiled = o.optJSONObject("compiled");
        if (COMPILED.equals(searchCase) && compiled != null) {
            JSONArray array = compiled.optJSONArray("takes");
            compiledTakes = takes(array);
            compiledTakesJson = array != null ? array.toString() : "[]";
            JSONObject topic = compiled.optJSONObject("topic");
            String hashtag = topic != null && !topic.isNull("hashtag") ? topic.optString("hashtag", "") : "";
            topicHashtag = hashtag.isEmpty() ? null : hashtag.replace("#", "");
        } else {
            compiledTakes = Collections.emptyList();
            compiledTakesJson = "[]";
            topicHashtag = null;
        }

        JSONArray more = exact != null && EXACT.equals(searchCase) ? exact.optJSONArray("morePosts")
                : compiled != null && COMPILED.equals(searchCase) ? compiled.optJSONArray("morePosts")
                : null;
        morePosts = posts(more);

        JSONObject partial = o.optJSONObject("partial");
        JSONObject none = o.optJSONObject("none");
        if (PARTIAL.equals(searchCase) && partial != null) {
            partialPosts = posts(partial.optJSONArray("posts"));
            queryMatches = spans(partial.optJSONArray("matchedTerms"), query.length());
            topTint = SearchStyle.clampTint(partial.optString("topTint", null));
            composerAvatars = avatars(partial.optJSONArray("composerAvatars"));
        } else {
            partialPosts = Collections.emptyList();
            queryMatches = Collections.emptyList();
            topTint = SearchStyle.clampTint(null);
            composerAvatars = none != null ? avatars(none.optJSONArray("composerAvatars"))
                                           : Collections.emptyList();
        }
        trending = NONE.equals(searchCase) && none != null ? posts(none.optJSONArray("trending"))
                                                           : Collections.emptyList();
        loadedAtMs = System.currentTimeMillis();
    }

    /** Null when the response isn't a search answer. */
    public static @Nullable SearchUgc parse(@Nullable JSONObject o) {
        if (o == null || !o.optBoolean("success", false)) return null;
        try {
            return new SearchUgc(o);
        } catch (RuntimeException e) {
            Log.e(TAG, "Bad search answer: " + e);
            return null;
        }
    }

    public boolean isHit() {
        return EXACT.equals(searchCase) || COMPILED.equals(searchCase);
    }

    /** The case's takes in stream order: compiled takes, or the exact post's. */
    public List<Comment> streamTakes() {
        return EXACT.equals(searchCase) ? exactTakes : compiledTakes;
    }

    private static List<Comment> takes(@Nullable JSONArray array) {
        List<Comment> out = new ArrayList<>();
        if (array == null) return out;
        for (int i = 0; i < array.length(); i++) {
            Comment take = BrowserExpressGetCommentsUtil.parseCommentSafe(array.optJSONObject(i));
            if (take != null) out.add(take);
        }
        return out;
    }

    private static @Nullable Post post(@Nullable JSONObject o) {
        if (o == null) return null;
        try {
            return BrowserExpressGetPostsUtil.parsePost(o);
        } catch (Exception e) {
            Log.e(TAG, "Bad post: " + e);
            return null;
        }
    }

    private static List<Post> posts(@Nullable JSONArray array) {
        List<Post> out = new ArrayList<>();
        if (array == null) return out;
        for (int i = 0; i < array.length(); i++) {
            Post post = post(array.optJSONObject(i));
            if (post != null) out.add(post);
        }
        return out;
    }

    private static List<Avatar> avatars(@Nullable JSONArray array) {
        List<Avatar> out = new ArrayList<>();
        if (array == null) return out;
        for (int i = 0; i < array.length(); i++) {
            Avatar avatar = Avatar.parse(array.optJSONObject(i));
            if (avatar != null) out.add(avatar);
        }
        return out;
    }

    private static List<String> strings(@Nullable JSONArray array) {
        List<String> out = new ArrayList<>();
        if (array == null) return out;
        for (int i = 0; i < array.length(); i++) {
            String s = array.optString(i, "");
            if (!s.isEmpty()) out.add(s);
        }
        return out;
    }

    private static List<int[]> spans(@Nullable JSONArray array, int length) {
        List<int[]> out = new ArrayList<>();
        if (array == null) return out;
        for (int i = 0; i < array.length(); i++) {
            JSONObject span = array.optJSONObject(i);
            if (span == null) continue;
            int start = span.optInt("start", -1);
            int end = span.optInt("end", -1);
            if (start >= 0 && end > start && end <= length) out.add(new int[] {start, end});
        }
        return out;
    }

    // -------------------------------------------------------------------------------------------
    // Take helpers shared by the tiles, the fan and the stream
    // -------------------------------------------------------------------------------------------

    public static boolean isVideo(Comment take) {
        return take.hasVideoMedia();
    }

    public static boolean isImage(Comment take) {
        return !take.hasVideoMedia() && take.hasImageMedia();
    }

    public static boolean isText(Comment take) {
        return !take.hasVisualMedia();
    }

    public static String handleOf(Comment take) {
        if (take.getUser() != null && take.getUser().getUsername() != null) {
            return take.getUser().getUsername();
        }
        String yt = take.getYoutubeAuthorName();
        return yt != null ? yt : "";
    }

    public static @Nullable String faceOf(Comment take) {
        if (take.getUser() != null) {
            return ProfileAvatar.resolve(take.getUser().getAvatar(), take.getUser().getId());
        }
        return ProfileAvatar.resolve(take.getYoutubeAvatarUrl(), take.getYoutubeId());
    }

    /** "1:02" for a video take with a known length; null otherwise. */
    public static @Nullable String durationOf(Comment take) {
        int ms = take.getMediaDurationMs();
        if (ms <= 0) return null;
        int seconds = Math.round(ms / 1000f);
        return (seconds / 60) + ":" + String.format(java.util.Locale.US, "%02d", seconds % 60);
    }
}
