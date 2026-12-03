/* Copyright (c) 2020 The Brave Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_comments;

import android.content.Context;
import android.content.ContentResolver; // Added
import android.net.Uri;
import android.os.Build;
import android.webkit.MimeTypeMap; // Added
import android.util.Log;

import org.json.JSONException;
import org.json.JSONObject;

import org.chromium.base.ContextUtils;
import org.chromium.base.ThreadUtils;
import org.chromium.base.task.AsyncTask; // Assuming this is the AsyncTask you must use
import org.chromium.net.ChromiumNetworkAdapter;
import org.chromium.net.NetworkTrafficAnnotationTag;
import org.chromium.chrome.browser.ntp.FeedSession;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStream; // Added
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.MalformedURLException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

public class BrowserExpressAddCommentUtil {
    private static final String TAG = "Add_Comment_Util";
    private static final String ADD_COMMENT_URL = "https://api.browser.express/v1/comment";
    private static final String ADD_COMMENT_URL_WITH_ATTACHMENT = "https://api.browser.express/v1/comment/with-media";
    private static final String LINE_FEED = "\r\n";

    private static final int CONNECT_TIMEOUT_MS = 15000;
    private static final int READ_TIMEOUT_MS = 15000;
    /**
     * Attachments wait on the server's round trip to S3 as well as its own work, so they get far
     * longer than a plain text comment before the client concludes the request is lost.
     */
    private static final int ATTACHMENT_READ_TIMEOUT_MS = 180000;
    /** 0 lets HttpURLConnection choose its own chunk size. */
    private static final int STREAMING_CHUNK_BYTES = 0;

    public interface AddCommentCallback {
        void addCommentSuccessful(Comment comment, String newAccessToken, String newRefreshToken);
        void addCommentFailed(String error);
    }

    public static class AddCommentWorkerTask extends AsyncTask<Void> {
        private final AddCommentCallback mCallback;
        private Boolean addCommentStatus;
        private String mErrorMessage;
        private String mContent;
        private String mParentType;
        private String mParentId;
        private String mPageUrl;
        private String mAccessToken;
        private Comment mComment;
        private Uri mMediaUri;
        private String mMediaType;
        private int mMediaDurationMs;
        private String mNewAccessToken = "";
        private String mNewRefreshToken = "";

        public AddCommentWorkerTask(String content, String parentType, String pageUrl, String parentId,
                                    Uri mediaUri, String mediaType, String accessToken,
                                    AddCommentCallback callback) {
            this(content, parentType, pageUrl, parentId, mediaUri, mediaType, 0, accessToken,
                    callback);
        }

        /**
         * @param mediaDurationMs length of an audio attachment in milliseconds, or 0 when the
         *     attachment is not audio. The recorder already knows this, and sending it means the
         *     server never has to probe the file to answer "how long is this voice note".
         */
        public AddCommentWorkerTask(String content, String parentType, String pageUrl, String parentId,
                                    Uri mediaUri, String mediaType, int mediaDurationMs,
                                    String accessToken, AddCommentCallback callback) {
            mCallback = callback;
            mMediaDurationMs = mediaDurationMs;
            addCommentStatus = false;
            mErrorMessage = "";
            mContent = content;
            mParentType = parentType;
            mParentId = parentId;
            mPageUrl = pageUrl;
            mAccessToken = accessToken;
            mMediaUri = mediaUri;
            mMediaType = mediaType;
            mNewAccessToken = "";
            mNewRefreshToken = "";
        }

        public void setComment(Comment comment) {
            mComment = comment;
        }

        public void setAddCommentSuccessStatus(Boolean status) {
            addCommentStatus = status;
        }

        public void setNewTokens(String accessToken, String refreshToken) {
            mNewAccessToken = accessToken;
            mNewRefreshToken = refreshToken;
        }

        public void setErrorMessage(String error) {
            mErrorMessage = error;
        }

        public Boolean getAddCommentStatus() { return addCommentStatus; }
        public Comment getComment() { return mComment; }
        public String getNewAccessToken() { return mNewAccessToken; }
        public String getNewRefreshToken() { return mNewRefreshToken; }
        public String getErrorMessage() { return mErrorMessage; }

        @Override
        protected Void doInBackground() {
            sendAddCommentRequest(this, mContent, mParentType, mParentId, mPageUrl, mMediaUri,
                    mMediaType, mMediaDurationMs, mAccessToken);
            return null;
        }

        @Override
        protected void onPostExecute(Void result) {
            assert ThreadUtils.runningOnUiThread();
            if (isCancelled()) {
                if (mCallback != null) mCallback.addCommentFailed("Operation cancelled.");
                return;
            }
            if (addCommentStatus != null && addCommentStatus) {
                if (mCallback != null) mCallback.addCommentSuccessful(mComment, mNewAccessToken, mNewRefreshToken);
            } else {
                if (mCallback != null) mCallback.addCommentFailed(mErrorMessage);
            }
        }
    }

    private static String getMimeType(Context context, Uri uri) {
        String mimeType = null;
        if (uri == null) return "application/octet-stream";

        if (ContentResolver.SCHEME_CONTENT.equals(uri.getScheme())) {
            ContentResolver cr = context.getContentResolver();
            mimeType = cr.getType(uri);
        } else {
            String fileExtension = MimeTypeMap.getFileExtensionFromUrl(uri.toString());
            if (fileExtension != null) {
                mimeType = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                        fileExtension.toLowerCase(Locale.ROOT));
            }
        }
        return mimeType == null ? "application/octet-stream" : mimeType;
    }

    private static void addFormField(OutputStream outputStream, String boundary, String name, String value) throws IOException {
        if (value == null) return;
        outputStream.write(("--" + boundary + LINE_FEED).getBytes(StandardCharsets.UTF_8));
        outputStream.write(("Content-Disposition: form-data; name=\"" + name + "\"" + LINE_FEED).getBytes(StandardCharsets.UTF_8));
        outputStream.write(("Content-Type: text/plain; charset=UTF-8" + LINE_FEED).getBytes(StandardCharsets.UTF_8));
        outputStream.write(LINE_FEED.getBytes(StandardCharsets.UTF_8));
        outputStream.write(value.getBytes(StandardCharsets.UTF_8));
        outputStream.write(LINE_FEED.getBytes(StandardCharsets.UTF_8));
    }

    private static void sendAddCommentRequest(AddCommentWorkerTask task, String content, String parentType, String parentId, String pageUrl,
                                               Uri mediaUri, String mediaType, int mediaDurationMs, String accessToken) {
        Log.e(TAG, "Content: " + content);
        Log.e(TAG, "Parent Type: " + parentType);
        Log.e(TAG, "Parent ID: " + parentId);   
        Log.e(TAG, "Page URL: " + pageUrl);
        Log.e(TAG, "Media URI: " + (mediaUri != null ? mediaUri.toString() : "null"));
        Log.e(TAG, "Media Type: " + mediaType);
        Log.d(TAG, "sendAddCommentRequest called. Media URI: " + (mediaUri != null ? mediaUri.toString() : "null"));

        StringBuilder sb = new StringBuilder();
        HttpURLConnection urlConnection = null;
        String boundary = "----WebKitFormBoundary" + System.currentTimeMillis();
        Context context = ContextUtils.getApplicationContext();

        // Initialize status for this specific call via the static setters (as per existing pattern)
        task.setAddCommentSuccessStatus(false);
        task.setErrorMessage("Unknown error.");


        try {
            String countryCode = Locale.getDefault().getCountry();
            String searchQuery = (countryCode != null && !countryCode.isEmpty()) ? "?country=" + countryCode : "";
            URL url;
            if (mediaUri != null) {
                url = new URL(ADD_COMMENT_URL_WITH_ATTACHMENT + searchQuery);
            } else {
                url = new URL(ADD_COMMENT_URL + searchQuery);
            }

            boolean hasAttachment = mediaUri != null;

            urlConnection = (HttpURLConnection) ChromiumNetworkAdapter.openConnection(
                    url, NetworkTrafficAnnotationTag.MISSING_TRAFFIC_ANNOTATION);
            FeedSession.applyHeaders(urlConnection);
            urlConnection.setDoOutput(true);
            urlConnection.setRequestMethod("POST");
            urlConnection.setUseCaches(false);
            urlConnection.setConnectTimeout(CONNECT_TIMEOUT_MS);
            // The read timeout covers the wait for the response, which for an attachment starts
            // only after the whole file has been sent: the server then has to push it to S3 and
            // write the comment before it answers. Fifteen seconds is comfortably shorter than
            // that for a video, and the client would give up on an upload that in fact succeeded.
            urlConnection.setReadTimeout(
                    hasAttachment ? ATTACHMENT_READ_TIMEOUT_MS : READ_TIMEOUT_MS);

            if (hasAttachment) {
                // Without a streaming mode HttpURLConnection buffers the entire multipart body in
                // memory to work out Content-Length, so a large video is held in RAM twice over
                // and nothing goes out until all of it has been assembled.
                urlConnection.setChunkedStreamingMode(STREAMING_CHUNK_BYTES);
            }

            if (accessToken != null && !accessToken.isEmpty()) {
                urlConnection.setRequestProperty("Authorization", accessToken);
            }

            if (mediaUri != null) {
                urlConnection.setRequestProperty("Content-Type", "multipart/form-data; boundary=" + boundary);
            } else {
                urlConnection.setRequestProperty("Content-Type", "application/json");
            }

            OutputStream outputStream = urlConnection.getOutputStream();

            if (mediaUri != null) {
                addFormField(outputStream, boundary, "content", content);
                addFormField(outputStream, boundary, "platform", "Android");
                addFormField(outputStream, boundary, "parentType", parentType);
                if (parentId != null) addFormField(outputStream, boundary, "parentId", parentId);
                if (pageUrl != null) addFormField(outputStream, boundary, "url", pageUrl);
                if (mediaType != null) addFormField(outputStream, boundary, "mediaType", mediaType);
                if (mediaDurationMs > 0) {
                    addFormField(outputStream, boundary, "mediaDurationMs",
                            String.valueOf(mediaDurationMs));
                }
                if ("video".equals(mediaType)) {
                    // Upright dimensions, read from the local file being uploaded. Once the API
                    // stores and echoes these, no client ever has to probe this video again —
                    // the reel pager reads them straight off the comment.
                    int[] dims = CommentVideoDimensions.probeLocalSync(context, mediaUri);
                    if (dims != null) {
                        addFormField(outputStream, boundary, "mediaWidth", String.valueOf(dims[0]));
                        addFormField(
                                outputStream, boundary, "mediaHeight", String.valueOf(dims[1]));
                    }
                }

                String resolvedMimeType = getMimeType(context, mediaUri);
                String extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(resolvedMimeType);
                String fileName = "media_" + System.currentTimeMillis() + (extension != null ? "." + extension : "");
                if ("document".equals(mediaType)) {
                    // A document keeps its own name: the card shows it, and the stored URL
                    // ends in the right extension for whatever opens it.
                    String displayName = CommentDocuments.displayName(context, mediaUri);
                    if (displayName != null) {
                        addFormField(outputStream, boundary, "mediaFileName", displayName);
                    }
                    fileName = CommentDocuments.uploadFileName(displayName);
                } else if (extension == null || fileName.endsWith(".")) {
                    String path = mediaUri.getPath();
                    if (path != null) {
                        int lastSlash = path.lastIndexOf('/');
                        if (lastSlash != -1 && lastSlash < path.length() - 1) {
                           fileName = path.substring(lastSlash + 1);
                        } else {
                            fileName = !path.isEmpty() && !path.endsWith("/") ? path : "media_" + System.currentTimeMillis();
                        }
                    } else {
                         fileName = "media_" + System.currentTimeMillis();
                    }
                    if (!fileName.contains(".")) {
                        fileName += ".dat";
                    }
                }

                outputStream.write(("--" + boundary + LINE_FEED).getBytes(StandardCharsets.UTF_8));
                outputStream.write(("Content-Disposition: form-data; name=\"reports\"; filename=\"" + fileName + "\"" + LINE_FEED).getBytes(StandardCharsets.UTF_8));
                outputStream.write(("Content-Type: " + resolvedMimeType + LINE_FEED + LINE_FEED).getBytes(StandardCharsets.UTF_8));

                InputStream fileInputStream = null;
                try {
                    fileInputStream = context.getContentResolver().openInputStream(mediaUri);
                    if (fileInputStream == null) {
                        Log.e(TAG, "Failed to open InputStream for media URI: " + mediaUri);
                        task.setErrorMessage("Failed to open media file.");
                        // No explicit callback.addCommentFailed here, relies on onPostExecute
                        return; // Exit if file stream fails
                    }
                    byte[] buffer = new byte[4096];
                    int bytesRead;
                    while ((bytesRead = fileInputStream.read(buffer)) != -1) {
                        outputStream.write(buffer, 0, bytesRead);
                    }
                } finally {
                    if (fileInputStream != null) {
                        try { fileInputStream.close(); } catch (IOException ignored) {}
                    }
                }
                outputStream.write(LINE_FEED.getBytes(StandardCharsets.UTF_8));
                outputStream.write(("--" + boundary + "--" + LINE_FEED).getBytes(StandardCharsets.UTF_8));

            } else {
                JSONObject jsonParam = new JSONObject();
                jsonParam.put("content", content);
                jsonParam.put("platform", "Android");
                jsonParam.put("parentType", parentType);
                if (parentId != null) jsonParam.put("parentId", parentId);
                if (pageUrl != null) jsonParam.put("url", pageUrl);
                byte[] input = jsonParam.toString().getBytes(StandardCharsets.UTF_8);
                outputStream.write(input, 0, input.length);
            }

            outputStream.flush();
            outputStream.close();

            int HttpResult = urlConnection.getResponseCode();
            InputStream responseStream;
            String responseString;

            if (HttpResult >= HttpURLConnection.HTTP_OK && HttpResult < HttpURLConnection.HTTP_MULT_CHOICE) {
                responseStream = urlConnection.getInputStream();
            } else {
                responseStream = urlConnection.getErrorStream();
            }

            if (responseStream != null) {
                BufferedReader br = new BufferedReader(new InputStreamReader(responseStream, StandardCharsets.UTF_8));
                String line;
                while ((line = br.readLine()) != null) {
                    sb.append(line).append("\n");
                }
                br.close();
                responseString = sb.toString();
            } else {
                responseString = "No response body from server. HTTP Code: " + HttpResult;
                if (HttpResult < HttpURLConnection.HTTP_OK || HttpResult >= HttpURLConnection.HTTP_MULT_CHOICE) {
                     task.setErrorMessage(responseString);
                     Log.e(TAG, responseString);
                     return;
                }
                 // If 2xx but no body, it might be a 204, but we expect JSON for success.
                 // So, treat lack of body in 2xx as an issue if we need to parse a comment.
            }


            if (HttpResult >= HttpURLConnection.HTTP_OK && HttpResult < HttpURLConnection.HTTP_MULT_CHOICE) {
                JSONObject responseObject = new JSONObject(responseString);
                if(responseObject.getBoolean("success")){
                    task.setAddCommentSuccessStatus(true);

                    Comment newComment =
                            parseCreatedComment(responseObject.getJSONObject("comment"));
                    task.setComment(newComment);

                    String accessToken1 = responseObject.optString("accessToken", "");
                    String refreshToken1 = responseObject.optString("refreshToken", "");
                    if(!accessToken1.isEmpty() && !refreshToken1.isEmpty()){
                        task.setNewTokens(accessToken1, refreshToken1);
                    }
                }else{
                    task.setAddCommentSuccessStatus(false);
                    task.setErrorMessage(responseObject.getString("error"));
                }
            } else {
                Log.e(TAG, "HTTP Error: " + HttpResult + " Response: " + responseString);
                try {
                    JSONObject errorJson = new JSONObject(responseString);
                    task.setErrorMessage(errorJson.optString("error", "Server error: " + HttpResult));
                } catch (JSONException jsonEx) {
                    task.setErrorMessage("Server error: " + HttpResult + " (Could not parse error body)");
                }
            }
        } catch (MalformedURLException e) {
            Log.e(TAG, "MalformedURLException", e);
            task.setErrorMessage("Error: Invalid URL format.");
        } catch (IOException e) {
            Log.e(TAG, "IOException (Network I/O or Timeout)", e);
            task.setErrorMessage("Error: Network problem or request timed out.");
        } catch (JSONException e) {
            Log.e(TAG, "JSONException while parsing response", e);
            task.setErrorMessage("Error: Could not understand server's response.");
        } catch (Exception e) {
            Log.e(TAG, "Unexpected Exception in sendAddCommentRequest", e);
            task.setErrorMessage("Error: An unexpected error occurred.");
        } finally {
            if (urlConnection != null) {
                urlConnection.disconnect();
            }
        }
    }

    /** The comment a create-comment response carries (`comment`, its user populated). */
    static Comment parseCreatedComment(JSONObject comment) throws JSONException {
        JSONObject user = comment.getJSONObject("user");
        User u = new User(user.getString("_id"), user.getString("username"),
                user.optString("avatar", null));
        String pageParent = comment.has("pageParent") ? comment.getString("pageParent") : null;
        String postParent = comment.has("postParent") ? comment.getString("postParent") : null;
        String commentParent =
                comment.has("commentParent") ? comment.getString("commentParent") : null;
        Comment newComment = new Comment(comment.getString("_id"),
                comment.optString("content", ""), comment.optInt("upvoteCount", 0),
                comment.optInt("downvoteCount", 0), comment.optInt("commentCount", 0),
                pageParent, postParent, commentParent, u, null,
                comment.isNull("mediaImageUrl") ? null : comment.optString("mediaImageUrl", null),
                comment.isNull("mediaVideoUrl") ? null : comment.optString("mediaVideoUrl", null),
                null, null, null);
        newComment.setTrendingScore(comment.optInt("trendingScore", 0));
        newComment.setMediaGifUrl(
                comment.isNull("mediaGifUrl") ? null : comment.optString("mediaGifUrl", null));
        newComment.setMediaAudioUrl(
                comment.isNull("mediaAudioUrl") ? null : comment.optString("mediaAudioUrl", null));
        newComment.setMediaDurationMs(comment.optInt("mediaDurationMs", 0));
        newComment.readExtras(comment);
        return newComment;
    }

    public static CommentResult uploadSynchronously(String content, String pType, String url, String pId, Uri mediaUri, String mediaType, String accessToken) throws Exception {
        return uploadSynchronously(content, pType, url, pId, mediaUri, mediaType, 0, accessToken);
    }

    public static CommentResult uploadSynchronously(String content, String pType, String url, String pId, Uri mediaUri, String mediaType, int mediaDurationMs, String accessToken) throws Exception {
        AddCommentWorkerTask task = new AddCommentWorkerTask(content, pType, url, pId, mediaUri, mediaType, mediaDurationMs, accessToken, null);
        sendAddCommentRequest(task, content, pType, pId, url, mediaUri, mediaType, mediaDurationMs, accessToken);

        if (task.getAddCommentStatus() != null && task.getAddCommentStatus()) {
            return new CommentResult(
                task.getComment(),
                task.getNewAccessToken(),
                task.getNewRefreshToken()
            );
        } else {
            String errorMessage = task.getErrorMessage();
            if (errorMessage == null || errorMessage.isEmpty()) {
                errorMessage = "An unknown error occurred during upload.";
            }
            throw new Exception(errorMessage);
        }
    }

    public static class CommentResult {
        private final Comment comment;
        private final String newAccessToken;
        private final String newRefreshToken;

        public CommentResult(Comment comment, String newAccessToken, String newRefreshToken) {
            this.comment = comment;
            this.newAccessToken = newAccessToken;
            this.newRefreshToken = newRefreshToken;
        }

        public Comment getComment() { return comment; }
        public String getNewAccessToken() { return newAccessToken; }
        public String getNewRefreshToken() { return newRefreshToken; }
    }
}