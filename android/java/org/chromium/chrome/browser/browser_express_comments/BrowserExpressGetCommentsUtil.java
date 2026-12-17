/* Copyright (c) 2020 The Brave Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_comments;

import android.os.Trace;

import androidx.annotation.Nullable;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import org.chromium.base.Log;
import org.chromium.base.ThreadUtils;
import org.chromium.base.task.AsyncTask;
import org.chromium.chrome.browser.ntp.FeedSession;
import org.chromium.net.ChromiumNetworkAdapter;
import org.chromium.net.NetworkTrafficAnnotationTag;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Objects;
import java.util.function.Consumer;

public class BrowserExpressGetCommentsUtil {
    private static final String TAG = "Get_Comments_Browser_Express";
    private static final String GET_COMMENTS_URL = "https://api.browser.express/v1/comment";

    public interface GetCommentsCallback {
        void getCommentsSuccessful(List<Comment> comments, Comment parentComment, Comment grandParentComment);
        void getCommentsFailed(String error);

        /** Optional first rows. Success still delivers the complete, ordered page once. */
        default void onOpeningComments(List<Comment> rows, int pageSize) {}

        /**
         * Just before {@link #getCommentsSuccessful}: the post's or page's totals as the server
         * gave them, -1 or null for what it left out. {@code commentCount} counts top-level
         * comments, {@code emoteCount} every emoji on them, and {@code hashtag} is the post's
         * hashtag (postHashtag), without the "#".
         */
        default void getCommentsTotals(int commentCount, int emoteCount, @Nullable String hashtag) {}
    }

    /**
     * The post hashtag a server object carries under {@code key} ("hashtag" on a feed post,
     * "postHashtag" on its comments), without any "#"; null when it is missing, null or empty.
     */
    public static @Nullable String hashtagOf(@Nullable JSONObject json, String key) {
        if (json == null || json.isNull(key)) return null;
        String hashtag = json.optString(key, "").trim();
        while (hashtag.startsWith("#")) hashtag = hashtag.substring(1);
        return hashtag.isEmpty() || hashtag.contains(" ") ? null : hashtag;
    }

    public static class GetCommentsWorkerTask extends AsyncTask<Void> {
        private @Nullable GetCommentsCallback mCallback;
        private boolean mCompleted;
        private boolean mProgressive;
        private boolean mOpeningDelivered;
        private @Nullable Consumer<GetCommentsCallback> mPendingOpening;
        private Boolean getCommentsStatus;
        private String mErrorMessage;
        private String mUrl;
        private String mCommentId;
        private String mPostId;
        private int mPage;
        private int mPerPage;
        private List<Comment> mComments;
        private String mAccessToken;
        private Comment mParentComment;
        private Comment mGrandParentComment;
        private int mTotalComments = -1;
        private int mTotalEmotes = -1;
        private @Nullable String mHashtag;

        public GetCommentsWorkerTask(String url, String commentId, String postId, int page, int perPage, String accessToken, @Nullable GetCommentsCallback callback) {
            mCallback = callback;
            getCommentsStatus = false;
            mErrorMessage = "";
            mUrl = url;
            mComments = new ArrayList<Comment>();
            mPage = page;
            mPerPage = perPage;
            mAccessToken = accessToken;
            mCommentId = commentId;
            mPostId = postId;
            mParentComment = null;
            mGrandParentComment = null;
        }

        public void setComments(List<Comment> comments){
            mComments = comments;
        }

        public void setParentComment(Comment comment){
            mParentComment = comment;
        }

        public void setGrandParentComment(Comment comment){
            mGrandParentComment = comment;
        }

        public void setGetCommentsSuccessStatus(Boolean status){
            getCommentsStatus = status;
        }

        void setTotals(int commentCount, int emoteCount, @Nullable String hashtag) {
            mTotalComments = commentCount;
            mTotalEmotes = emoteCount;
            mHashtag = hashtag;
        }

        public void setErrorMessage(String error){
            mErrorMessage = error;
        }

        /** A normal stream open can display the first rows before the whole page arrives. */
        GetCommentsWorkerTask progressive() {
            mProgressive = true;
            return this;
        }

        @Override
        protected Void doInBackground() {
            try {
                if (sendGetCommentsRequest(this, mProgressive) && !isCancelled()) {
                    // A truncated stream gets one retry as a conventional JSON page.
                    sendGetCommentsRequest(this, false);
                }
            } finally {
                mAccessToken = null;
            }
            return null;
        }

        void offerOpening(Consumer<GetCommentsCallback> opening) {
            assert ThreadUtils.runningOnUiThread();
            if (isCancelled() || mCompleted || mOpeningDelivered) return;
            mPendingOpening = opening;
            deliverOpening();
        }

        private void deliverOpening() {
            if (mPendingOpening == null || mCallback == null || isCancelled()) return;
            Consumer<GetCommentsCallback> opening = mPendingOpening;
            mPendingOpening = null;
            mOpeningDelivered = true;
            opening.accept(mCallback);
        }

        /** A tap can start the request before the pager exists. Both handoffs run on the UI thread. */
        void deliverTo(GetCommentsCallback callback) {
            assert ThreadUtils.runningOnUiThread();
            mCallback = callback;
            if (mCompleted) deliverResult();
            else deliverOpening();
        }

        @Override
        protected void onPostExecute(Void result) {
            assert ThreadUtils.runningOnUiThread();
            mCompleted = true;
            mPendingOpening = null;
            deliverResult();
        }

        private void deliverResult() {
            GetCommentsCallback callback = mCallback;
            if (callback == null || isCancelled()) return;
            mCallback = null;
            if (getCommentsStatus) {
                if (!mOpeningDelivered) {
                    callback.getCommentsTotals(mTotalComments, mTotalEmotes, mHashtag);
                }
                callback.getCommentsSuccessful(mComments, mParentComment, mGrandParentComment);
            } else {
                callback.getCommentsFailed(mErrorMessage);
            }
        }
    }

    /**
     * Parses a comment that may originate from a YouTube-sourced row (user can be JSON null,
     * youtubeId/youtubeAuthorName/youtubeAvatarUrl may be present) or a normal native row.
     * Tolerates JSON null in any optional field. Returns null on hard parse errors.
     */
    public static Comment parseCommentSafe(JSONObject obj) {
        if (obj == null) return null;
        try {
            String id = obj.getString("_id");
            String content = obj.optString("content", "");
            int upvotes = obj.optInt("upvoteCount", 0);
            int downvotes = obj.optInt("downvoteCount", 0);
            int commentCount = obj.optInt("commentCount", 0);
            int trendingScore = obj.optInt("trendingScore", 0);
            String pageParent = obj.isNull("pageParent") ? null : obj.optString("pageParent", null);
            String postParent = obj.isNull("postParent") ? null : obj.optString("postParent", null);
            String commentParent = obj.isNull("commentParent") ? null : obj.optString("commentParent", null);
            String mediaImageUrl = obj.isNull("mediaImageUrl") ? null : obj.optString("mediaImageUrl", null);
            String mediaGifUrl = obj.isNull("mediaGifUrl") ? null : obj.optString("mediaGifUrl", null);
            String mediaVideoUrl = obj.isNull("mediaVideoUrl") ? null : obj.optString("mediaVideoUrl", null);
            String mediaAudioUrl = obj.isNull("mediaAudioUrl") ? null : obj.optString("mediaAudioUrl", null);
            int mediaDurationMs = obj.optInt("mediaDurationMs", 0);
            String youtubeId = obj.isNull("youtubeId") ? null : obj.optString("youtubeId", null);
            String youtubeAuthorName = obj.isNull("youtubeAuthorName") ? null : obj.optString("youtubeAuthorName", null);
            String youtubeAvatarUrl = obj.isNull("youtubeAvatarUrl") ? null : obj.optString("youtubeAvatarUrl", null);

            Vote vote = null;
            JSONObject didVoteObj = obj.optJSONObject("didVote");
            if (didVoteObj != null) {
                vote = new Vote(didVoteObj.optString("_id", null), didVoteObj.optString("type", null));
            }

            User user = BrowserExpressGetYouTubeDbCommentsUtil.parseUser(obj.opt("user"));

            Comment c = new Comment(id, content, upvotes, downvotes, commentCount,
                    pageParent, postParent, commentParent, user, vote,
                    mediaImageUrl, mediaVideoUrl, null, null, null);
            c.setTrendingScore(trendingScore);
            c.setMediaGifUrl(mediaGifUrl);
            c.setMediaAudioUrl(mediaAudioUrl);
            c.setMediaDurationMs(mediaDurationMs);
            // CommentVideoDimensions only needs to probe older rows with missing sizes.
            c.setMediaWidth(obj.optInt("mediaWidth", 0));
            c.setMediaHeight(obj.optInt("mediaHeight", 0));
            c.readExtras(obj);
            if (youtubeId != null) {
                c.setYoutubeId(youtubeId);
                c.setYoutubeAuthorName(youtubeAuthorName);
                c.setYoutubeAvatarUrl(youtubeAvatarUrl);
            }
            return c;
        } catch (Exception e) {
            Log.e(TAG, "parseCommentSafe error: " + e.getMessage());
            return null;
        }
    }

    private static List<Comment> parseRows(JSONArray rows, @Nullable String requestId, int start) {
        List<Comment> comments = new ArrayList<>(rows.length());
        for (int i = 0; i < rows.length(); i++) {
            Comment comment = parseCommentSafe(rows.optJSONObject(i));
            if (comment == null) continue;
            if (requestId != null) comment.setServedIn(requestId, start + i);
            comments.add(comment);
        }
        return comments;
    }

    /** A fallback page can repeat, omit, or reorder rows the reader has already acted on. */
    static List<Comment> unseenRows(List<Comment> page, List<Comment> opening, List<Comment> current) {
        HashSet<String> known = new HashSet<>();
        for (Comment row : opening) known.add(row.getId());
        for (Comment row : current) known.add(row.getId());
        List<Comment> more = new ArrayList<>();
        for (Comment row : page) {
            if (known.add(row.getId())) more.add(row);
        }
        return more;
    }

    /** One ranked page. The offsets are server positions even if a malformed row was skipped. */
    static void readPage(GetCommentsWorkerTask task, JSONObject first,
            @Nullable BufferedReader continuation) throws JSONException, IOException {
        if (!first.getBoolean("success")) {
            task.setErrorMessage(first.optString("error", "Could not load comments"));
            return;
        }
        boolean takes = task.mPostId != null && !task.mPostId.isEmpty()
                && (task.mCommentId == null || task.mCommentId.isEmpty());
        String requestId = first.isNull("requestId") ? null : first.optString("requestId", null);
        int start = Math.max(0, task.mPage - 1) * task.mPerPage;
        JSONArray rows = first.getJSONArray("comments");
        List<Comment> comments = parseRows(rows, takes ? requestId : null, start);
        JSONObject reactions = first.optJSONObject("postReactions");
        if (reactions == null) reactions = first.optJSONObject("pageReactions");
        int count = first.optInt("commentCount", -1);
        int emotes = reactions != null ? reactions.optInt("reactionCount", -1) : -1;
        String hashtag = hashtagOf(first, "postHashtag");

        if (continuation != null) {
            int pageSize = first.getInt("pageSize");
            if (rows.length() == 0 || pageSize <= rows.length() || pageSize > task.mPerPage) {
                throw new IOException("Invalid opening batch size");
            }
            // Only the UI owns these Comment objects after handoff. Never append to its list
            // on this worker, or reparse over edits the reader has already made.
            if (!comments.isEmpty()) {
                List<Comment> opening = new ArrayList<>(comments);
                ThreadUtils.postOnUiThread(() -> task.offerOpening(callback -> {
                    callback.getCommentsTotals(count, emotes, hashtag);
                    callback.onOpeningComments(opening, pageSize);
                }));
            }
            if (task.isCancelled()) return;
            String line;
            Trace.beginSection("BrowserExpress.Comments.readRemaining");
            try {
                line = continuation.readLine();
            } finally {
                Trace.endSection();
            }
            if (line == null) throw new IOException("Incomplete comments stream");
            JSONObject next = new JSONObject(line);
            JSONArray more = next.getJSONArray("comments");
            String nextId = next.isNull("requestId") ? null : next.optString("requestId", null);
            if (next.getInt("offset") != rows.length()
                    || rows.length() + more.length() != pageSize || !Objects.equals(requestId, nextId)) {
                throw new IOException("Mismatched comments continuation");
            }
            comments.addAll(parseRows(more, takes ? requestId : null, start + rows.length()));
        }
        task.setParentComment(parseCommentSafe(first.optJSONObject("parentComment")));
        task.setGrandParentComment(parseCommentSafe(first.optJSONObject("grandParentComment")));
        task.setTotals(count, emotes, hashtag);
        task.setComments(comments);
        task.setGetCommentsSuccessStatus(true);
    }

    /** Returns true only if the server negotiated a stream that we could not finish reading. */
    private static boolean sendGetCommentsRequest(GetCommentsWorkerTask task, boolean progressive) {
        HttpURLConnection connection = null;
        boolean streaming = false;
        Trace.beginSection("BrowserExpress.Comments.requestToHeaders");
        try {
            String query;
            if (task.mCommentId != null && !task.mCommentId.isEmpty()) {
                query = "?commentId=" + task.mCommentId;
            } else if (task.mPostId != null && !task.mPostId.isEmpty()) {
                query = "?postId=" + task.mPostId;
            } else {
                query = "?url=" + URLEncoder.encode(task.mUrl, StandardCharsets.UTF_8.name());
            }
            query += "&page=" + task.mPage + "&per_page=" + task.mPerPage
                    + "&country=" + Locale.getDefault().getCountry() + "&compact=1";
            URL url = new URL(GET_COMMENTS_URL + query + (progressive ? "&stream=1" : ""));
            connection = (HttpURLConnection) ChromiumNetworkAdapter.openConnection(
                    url, NetworkTrafficAnnotationTag.MISSING_TRAFFIC_ANNOTATION);
            connection.setRequestMethod("GET");
            connection.setConnectTimeout(15000);
            connection.setReadTimeout(20000);
            connection.setUseCaches(false);
            if (task.mAccessToken != null && !task.mAccessToken.isEmpty()) {
                connection.setRequestProperty("Authorization", task.mAccessToken);
            }
            FeedSession.applyHeaders(connection);
            connection.connect();
            if (connection.getResponseCode() != HttpURLConnection.HTTP_OK) {
                task.setErrorMessage(connection.getResponseMessage());
                return false;
            }
            String type = connection.getContentType();
            streaming = progressive && type != null && type.startsWith("application/x-ndjson");
            Trace.endSection();
            Trace.beginSection("BrowserExpress.Comments.readBody");
            try (BufferedReader reader = new BufferedReader(
                    new InputStreamReader(connection.getInputStream(), StandardCharsets.UTF_8))) {
                String body = reader.readLine();
                if (body == null) throw new IOException("Missing comments response");
                if (!streaming) {
                    // Older servers and short lists return ordinary JSON, possibly pretty-printed.
                    String line = reader.readLine();
                    if (line != null) {
                        StringBuilder json = new StringBuilder(body);
                        do {
                            json.append('\n').append(line);
                        } while ((line = reader.readLine()) != null);
                        body = json.toString();
                    }
                }
                Trace.endSection();
                Trace.beginSection("BrowserExpress.Comments.parse");
                readPage(task, new JSONObject(body), streaming ? reader : null);
            }
        } catch (IOException | JSONException e) {
            if (streaming && !task.getCommentsStatus) return true;
            task.setErrorMessage(e.getMessage());
            Log.e(TAG, "Failed to load comments", e);
        } catch (RuntimeException e) {
            task.setErrorMessage(e.getMessage());
            Log.e(TAG, "Failed to load comments", e);
        } finally {
            Trace.endSection();
            if (connection != null) connection.disconnect();
        }
        return false;
    }
}
