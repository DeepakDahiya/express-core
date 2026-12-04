/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_search;

import android.app.Activity;
import android.util.Base64;

import androidx.annotation.Nullable;
import androidx.fragment.app.FragmentActivity;
import androidx.fragment.app.FragmentManager;

import org.json.JSONException;
import org.json.JSONObject;

import org.chromium.base.Log;
import org.chromium.chrome.browser.app.BraveActivity;
import org.chromium.chrome.browser.app.helpers.ProfileAvatar;
import org.chromium.chrome.browser.browser_express_comments.BrowserExpressCommentsBottomSheetFragment;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import org.chromium.chrome.browser.browser_express_comments.CommentAttachment;
import org.chromium.chrome.browser.browser_express_comments.CommentUploadManager;
import org.chromium.chrome.browser.ntp.Post;
import org.chromium.chrome.browser.settings.PostHogEventKeys;
import org.chromium.chrome.browser.settings.PostHogUtil;

import java.lang.ref.WeakReference;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

/**
 * Start conversation (spec/07): the locked "Add your take" composer in its new-conversation form,
 * over the blurred results page, and what happens on Send.
 *
 * <p>The composer is the comments sheet in its {@code search_new} mode (see
 * {@link BrowserExpressCommentsBottomSheetFragment#newSearchConversation}): the quoted search as
 * the topic card's title, "New conversation" beneath it, real faces from {@code composerAvatars}
 * (emoji only with fewer than 3) and "Start the conversation" in the box. Closing it keeps a
 * non-empty draft for as long as the page is open.
 *
 * <p>Send is optimistic (07 · Upload): the sheet goes, the website plays "your reaction lives
 * here" and the page closes into the Comments button at once, while in the background the
 * conversation is started ({@code POST /v1/search/conversation}) and the take posted on it. If
 * either fails, the website reverts the button and offers Retry (08), which carries on from the
 * step that failed with the same take: the composer is not reopened.
 */
public final class SearchConversation
        implements BrowserExpressCommentsBottomSheetFragment.SearchComposerHost {
    private static final String TAG = "SearchConversation";
    private static final String SHEET_TAG = "SearchConversationComposer";

    // The draft a closed composer left, for the page it was written on (07 §1).
    private static @Nullable WeakReference<SearchResultsPage> sDraftPage;
    private static String sDraftText = "";
    private static List<CommentUploadManager.Item> sDraftItems = new ArrayList<>();

    private final SearchResultsPage mPage;

    /** Opens the composer over {@code page}: from the case 3/4 card or its pill. */
    public static void open(SearchResultsPage page) {
        if (page.isClosing()) return;
        Activity activity = page.activity();
        if (!(activity instanceof FragmentActivity)) return;
        FragmentManager fm = ((FragmentActivity) activity).getSupportFragmentManager();
        if (fm.isStateSaved() || fm.findFragmentByTag(SHEET_TAG) != null) return;

        SearchResultsPage draftPage = sDraftPage != null ? sDraftPage.get() : null;
        if (draftPage != page) {
            sDraftPage = new WeakReference<>(page);
            clearDraft();
        }
        // Real people active around this search; a new conversation has no one else yet.
        ArrayList<String> faces = new ArrayList<>();
        SearchUgc result = page.result();
        if (result != null) {
            for (SearchUgc.Avatar avatar : result.composerAvatars) {
                String face = avatar.face();
                if (face != null) faces.add(face);
            }
        }
        if (faces.size() < 3) faces.clear();

        page.setBlurred(true);
        BrowserExpressCommentsBottomSheetFragment
                .newSearchConversation(page.query(), faces, new SearchConversation(page))
                .show(fm, SHEET_TAG);
    }

    private SearchConversation(SearchResultsPage page) {
        mPage = page;
    }

    private static void clearDraft() {
        sDraftText = "";
        sDraftItems = new ArrayList<>();
    }

    // -------------------------------------------------------------------------------------------
    // BrowserExpressCommentsBottomSheetFragment.SearchComposerHost
    // -------------------------------------------------------------------------------------------

    @Override
    public String draftText() {
        return sDraftPage != null && sDraftPage.get() == mPage ? sDraftText : "";
    }

    @Override
    public List<CommentUploadManager.Item> draftItems() {
        return sDraftPage != null && sDraftPage.get() == mPage
                ? new ArrayList<>(sDraftItems)
                : new ArrayList<>();
    }

    @Override
    public void onSearchComposerClosed(String content, List<CommentUploadManager.Item> items) {
        mPage.setBlurred(false);
        // An empty draft is discarded; anything written stays until the page closes.
        if (content.trim().isEmpty() && items.isEmpty()) {
            clearDraft();
        } else {
            sDraftPage = new WeakReference<>(mPage);
            sDraftText = content;
            sDraftItems = new ArrayList<>(items);
        }
    }

    @Override
    public void onSearchComposerSend(String content, List<CommentUploadManager.Item> items) {
        clearDraft();
        String token = accessToken();
        SearchResultsPage.Host host = mPage.host();
        Send send = new Send(host, mPage.query(), content, items, token);
        send.start();
        // 07 §2: the composer has dropped away; the take lifts off as the page closes back
        // into the website's Comments button.
        mPage.setBlurred(false);
        host.onConversationSent(new SearchResultsPage.TakePreview(
                selfName(token), ProfileAvatar.selfUrl(token), content, stillOf(items)));
        mPage.closeIntoButton(null);
    }

    /** A picked photo, GIF or video to show on the lives-here card; null for none. */
    private static @Nullable String stillOf(List<CommentUploadManager.Item> items) {
        for (CommentUploadManager.Item item : items) {
            if (CommentAttachment.KIND_IMAGE.equals(item.kind)
                    || CommentAttachment.KIND_GIF.equals(item.kind) || item.isVideo()) {
                return item.uri.toString();
            }
        }
        return null;
    }

    // -------------------------------------------------------------------------------------------
    // The send, in the background
    // -------------------------------------------------------------------------------------------

    /**
     * One first take on its way: the conversation, then the take on it. Outlives the page, which
     * has closed by the time either lands; it reports to the website side (the page's host).
     */
    private static final class Send implements CommentUploadManager.Listener {
        private final SearchResultsPage.Host mHost;
        private final String mQuery;
        private final String mContent;
        private final List<CommentUploadManager.Item> mItems;
        private @Nullable String mToken;
        private @Nullable String mPostId;
        private @Nullable String mTempId;
        private boolean mCreated;
        private boolean mListening;
        private boolean mReported;

        Send(SearchResultsPage.Host host, String query, String content,
                List<CommentUploadManager.Item> items, @Nullable String token) {
            mHost = host;
            mQuery = query;
            mContent = content;
            mItems = new ArrayList<>(items);
            mToken = token;
        }

        /** Starts (or finds) the conversation titled with the search. */
        void start() {
            SearchUgcClient.get().startConversation(
                    mQuery, new SearchUgcClient.ConversationCallback() {
                        @Override
                        public void onStarted(String postId, @Nullable Post post, boolean created) {
                            mPostId = postId;
                            mCreated = created;
                            sendTake();
                        }

                        @Override
                        public void onFailed(String error) {
                            Log.e(TAG, "Could not start the conversation: " + error);
                            fail();
                        }
                    });
        }

        /** Posts the take as the conversation's first, as any take on a post is. */
        private void sendTake() {
            mTempId = "search_" + UUID.randomUUID();
            listen(true);
            CommentUploadManager.getInstance().send(
                    mTempId, mContent, "post", mPostId, null, mItems, mToken);
            report();
        }

        /** Retry (08): carries on from the step that failed, with the same take. */
        void retry() {
            mToken = accessToken();
            if (mPostId == null) {
                start();
                return;
            }
            CommentUploadManager manager = CommentUploadManager.getInstance();
            CommentUploadManager.Job job = mTempId != null ? manager.getJob(mTempId) : null;
            if (job != null && job.getState() == CommentUploadManager.State.FAILED) {
                // Resends only the files not up yet.
                listen(true);
                manager.retry(mTempId);
                return;
            }
            if (mTempId != null) manager.dismiss(mTempId);
            sendTake();
        }

        private void fail() {
            listen(false);
            mHost.onConversationFailed(this::retry);
        }

        private void listen(boolean on) {
            if (on == mListening) return;
            mListening = on;
            if (on) {
                CommentUploadManager.getInstance().addListener(this);
            } else {
                CommentUploadManager.getInstance().removeListener(this);
            }
        }

        @Override
        public void onJobUpdated(CommentUploadManager.Job job) {
            if (mTempId == null || !mTempId.equals(job.tempId)) return;
            CommentUploadManager.State state = job.getState();
            if (state == CommentUploadManager.State.FAILED
                    || state == CommentUploadManager.State.CANCELLED) {
                Log.e(TAG, "The first take did not post: " + job.getError());
                fail();
            }
        }

        @Override
        public void onJobPosted(CommentUploadManager.Job job, Comment comment) {
            if (mTempId == null || !mTempId.equals(job.tempId)) return;
            listen(false);
            // The search now resolves to the new post (07 §3).
            SearchUgcClient.get().invalidate(mQuery);
            if (mPostId != null) mHost.onConversationPosted(mPostId);
        }

        /** Commented, as every take is reported, once per send however many retries it took. */
        private void report() {
            if (mReported) return;
            mReported = true;
            JSONObject payload = new JSONObject();
            try {
                payload.put("content", mContent);
                payload.put("type", "post");
                payload.put("url", JSONObject.NULL);
                payload.put("post_id", mPostId);
                payload.put("attachments", mItems.size());
                payload.put("attachment_kinds", CommentUploadManager.kindsOf(mItems));
                payload.put("from_take_sheet", true);
                payload.put("from_search", true);
                payload.put("new_conversation", mCreated);
            } catch (JSONException e) {
                // Analytics only.
            }
            PostHogUtil.capture(PostHogEventKeys.COMMENTED, payload);
        }
    }

    // -------------------------------------------------------------------------------------------
    // The signed-in user
    // -------------------------------------------------------------------------------------------

    private static @Nullable String accessToken() {
        try {
            return BraveActivity.getBraveActivity().getAccessToken();
        } catch (BraveActivity.BraveActivityNotFoundException e) {
            return null;
        }
    }

    /** The user's handle from their token, for the lives-here card; "" for none. */
    private static String selfName(@Nullable String token) {
        if (token == null || token.isEmpty()) return "";
        try {
            String[] parts = token.split("\\.");
            if (parts.length < 2) return "";
            byte[] data = Base64.decode(
                    parts[1], Base64.URL_SAFE | Base64.NO_PADDING | Base64.NO_WRAP);
            return new JSONObject(new String(data, StandardCharsets.UTF_8))
                    .optString("username", "");
        } catch (JSONException | IllegalArgumentException e) {
            return "";
        }
    }
}
