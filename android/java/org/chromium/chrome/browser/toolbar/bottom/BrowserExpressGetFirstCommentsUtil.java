   
/* Copyright (c) 2020 The Brave Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.toolbar.bottom;

import android.content.Context;
import android.os.Build;

import androidx.annotation.Nullable;

import org.json.JSONException;
import org.json.JSONObject;
import org.json.JSONArray;
import android.net.Uri;
import java.util.List;
import java.io.UnsupportedEncodingException;
import java.net.URLEncoder;
import java.util.ArrayList;

import org.chromium.base.ContextUtils;
import org.chromium.base.Log;
import org.chromium.base.ThreadUtils;
import org.chromium.base.task.AsyncTask;
import org.chromium.chrome.browser.about_settings.AboutChromeSettings;
import org.chromium.chrome.browser.about_settings.AboutSettingsBridge;
import org.chromium.chrome.browser.ntp_background_images.NTPBackgroundImagesBridge;
import org.chromium.chrome.browser.profiles.Profile;
import org.chromium.net.ChromiumNetworkAdapter;
import org.chromium.net.NetworkTrafficAnnotationTag;

import org.chromium.chrome.browser.app.BraveActivity;
import org.chromium.chrome.browser.browser_express_generate_username.BrowserExpressGenerateUsernameBottomSheetFragment;
import org.chromium.chrome.browser.ntp.FeedSession;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.MalformedURLException;
import java.net.URL;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.Locale;

public class BrowserExpressGetFirstCommentsUtil {
    private static final String TAG = "Get_First_Comments_Browser_Express";
    private static final String GET_FIRST_COMMENTS_URL = "https://api.browser.express/v1/comment/first_load";

    public interface GetFirstCommentsCallback {
        /**
         * @param pageReactions the page's reactions grouped by emoji ({@code {reactions:
         *     [{emoji, count}], reactionCount}}), or null from a server that doesn't send them
         */
        void getFirstCommentsSuccessful(
                JSONArray comments, int commentCount, @Nullable JSONObject pageReactions);
        void getFirstCommentsFailed(String error);
    }

    public static class GetFirstCommentsWorkerTask extends AsyncTask<Void> {
        private final GetFirstCommentsCallback mCallback;
        private static Boolean getFirstCommentsStatus;
        private static String mErrorMessage;
        private static String mUrl;
        private static JSONArray mComments;
        private static int mCommentCount;
        private static @Nullable JSONObject mPageReactions;

        public GetFirstCommentsWorkerTask(String url, GetFirstCommentsCallback callback) {
            mCallback = callback;
            getFirstCommentsStatus = false;
            mErrorMessage = "";
            mUrl = url;
            mComments = new JSONArray();
            mCommentCount = 0;
            mPageReactions = null;
        }

        public static void setComments(
                JSONArray comments, int commentCount, @Nullable JSONObject pageReactions) {
            mComments = comments;
            mCommentCount = commentCount;
            mPageReactions = pageReactions;
        }

        public static void setGetFirstCommentsSuccessStatus(Boolean status){
            getFirstCommentsStatus = status;
        }

        public static void setErrorMessage(String error){
            mErrorMessage = error;
        }

        @Override
        protected Void doInBackground() {
            sendGetFirstCommentsRequest(mUrl);
            return null;
        }

        @Override
        protected void onPostExecute(Void result) {
            assert ThreadUtils.runningOnUiThread();
            if (isCancelled()) return;
            if(getFirstCommentsStatus){
                mCallback.getFirstCommentsSuccessful(mComments, mCommentCount, mPageReactions);
            }else{
                mCallback.getFirstCommentsFailed(mErrorMessage);
            }
        }
    }

    private static void sendGetFirstCommentsRequest(String pageUrl) {
        StringBuilder sb = new StringBuilder();
        HttpURLConnection urlConnection = null;
        try {
            try {
                pageUrl = URLEncoder.encode(pageUrl, "UTF-8");
            } catch (UnsupportedEncodingException e) {
            }
            String countryCode = Locale.getDefault().getCountry();
            URL url = new URL(GET_FIRST_COMMENTS_URL + "?url=" + pageUrl + "&country=" + countryCode);
            urlConnection = (HttpURLConnection) ChromiumNetworkAdapter.openConnection(
                    url, NetworkTrafficAnnotationTag.MISSING_TRAFFIC_ANNOTATION);
            FeedSession.applyHeaders(urlConnection);
            urlConnection.setRequestMethod("GET");
            urlConnection.setUseCaches(false);
            urlConnection.setRequestProperty("Content-Type", "application/json");
            urlConnection.connect();

            int HttpResult = urlConnection.getResponseCode();
            if (HttpResult == HttpURLConnection.HTTP_OK) {
                BufferedReader br = new BufferedReader(new InputStreamReader(
                        urlConnection.getInputStream(), StandardCharsets.UTF_8.name()));
                String line = null;
                while ((line = br.readLine()) != null) {
                    sb.append(line + "\n");
                }
                JSONObject responseObject = new JSONObject(sb.toString());
                if(responseObject.getBoolean("success")){
                    GetFirstCommentsWorkerTask.setGetFirstCommentsSuccessStatus(true);
                    JSONArray comments = responseObject.getJSONArray("comments");
                    int commentCount = responseObject.getInt("commentCount");
                    GetFirstCommentsWorkerTask.setComments(
                            comments, commentCount, responseObject.optJSONObject("pageReactions"));
                }else{
                    GetFirstCommentsWorkerTask.setGetFirstCommentsSuccessStatus(false);
                    GetFirstCommentsWorkerTask.setErrorMessage(responseObject.getString("error"));
                }
                br.close();
            } else {
                Log.e(TAG, urlConnection.getResponseMessage());
            }
        } catch (MalformedURLException e) {
            Log.e(TAG, e.getMessage());
        } catch (IOException e) {
            Log.e(TAG, e.getMessage());
        } catch (JSONException e) {
            Log.e(TAG, e.getMessage());
        } catch (Exception e) {
            Log.e(TAG, e.getMessage());
        } finally {
            if (urlConnection != null) urlConnection.disconnect();
        }
    }
}
