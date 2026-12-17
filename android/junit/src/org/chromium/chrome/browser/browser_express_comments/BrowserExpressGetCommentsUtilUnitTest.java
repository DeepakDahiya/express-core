/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_comments;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.junit.Assert.fail;

import androidx.test.filters.SmallTest;

import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;

import org.chromium.base.test.BaseRobolectricTestRunner;
import org.chromium.chrome.browser.browser_express_comments.BrowserExpressGetCommentsUtil.GetCommentsCallback;
import org.chromium.chrome.browser.browser_express_comments.BrowserExpressGetCommentsUtil.GetCommentsWorkerTask;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.StringReader;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

/** A post request and the sheet's view can finish in either order. */
@RunWith(BaseRobolectricTestRunner.class)
public class BrowserExpressGetCommentsUtilUnitTest {
    private final List<String> mCalls = new ArrayList<>();
    private List<Comment> mPage;
    private final GetCommentsCallback mCallback = new GetCommentsCallback() {
        @Override
        public void getCommentsTotals(int total, int emotes, String hashtag) {
            mCalls.add("total " + total);
        }

        @Override
        public void getCommentsSuccessful(List<Comment> comments, Comment parent, Comment grandparent) {
            mCalls.add("comments");
            mPage = comments;
        }

        @Override
        public void getCommentsFailed(String error) {
            mCalls.add(error);
        }
    };

    private GetCommentsWorkerTask request() {
        GetCommentsWorkerTask task =
                new GetCommentsWorkerTask(null, null, "post", 1, 100, null, null);
        task.setTotals(12, 0, null);
        task.setGetCommentsSuccessStatus(true);
        return task;
    }

    @Test
    @SmallTest
    public void responseBeforeView() {
        GetCommentsWorkerTask task = request();
        task.onPostExecute(null);
        assertTrue(mCalls.isEmpty());
        task.deliverTo(mCallback);
        assertEquals(Arrays.asList("total 12", "comments"), mCalls);
    }

    @Test
    @SmallTest
    public void viewBeforeResponse() {
        GetCommentsWorkerTask task = request();
        task.deliverTo(mCallback);
        assertTrue(mCalls.isEmpty());
        task.onPostExecute(null);
        assertEquals(Arrays.asList("total 12", "comments"), mCalls);
    }

    @Test
    @SmallTest
    public void errorBeforeView() {
        GetCommentsWorkerTask task = request();
        task.setGetCommentsSuccessStatus(false);
        task.setErrorMessage("offline");
        task.onPostExecute(null);
        task.deliverTo(mCallback);
        assertEquals(Collections.singletonList("offline"), mCalls);
    }

    @Test
    @SmallTest
    public void detachedViewReceivesNothing() {
        GetCommentsWorkerTask task = request();
        task.deliverTo(mCallback);
        task.cancel(false);
        task.onPostExecute(null);
        assertTrue(mCalls.isEmpty());
    }

    @Test
    @SmallTest
    public void openingWaitsForPagerAndIsConsumedOnce() {
        GetCommentsWorkerTask task = request().progressive();
        task.offerOpening(callback -> {
            callback.getCommentsTotals(12, 0, null);
            mCalls.add("opening");
        });
        assertTrue(mCalls.isEmpty());
        task.deliverTo(mCallback);
        task.offerOpening(callback -> fail("duplicate opening"));
        task.onPostExecute(null);
        task.offerOpening(callback -> fail("late opening"));
        assertEquals(Arrays.asList("total 12", "opening", "comments"), mCalls);
    }

    @Test
    @SmallTest
    public void wholePageBeatsAttachmentSoOnlyOneLayoutIsNeeded() {
        GetCommentsWorkerTask task = request().progressive();
        task.offerOpening(callback -> fail("superseded opening"));
        task.onPostExecute(null);
        task.deliverTo(mCallback);
        assertEquals(Arrays.asList("total 12", "comments"), mCalls);
    }

    @Test
    @SmallTest
    public void cancelledOpeningNeverReachesTheView() {
        GetCommentsWorkerTask task = request().progressive();
        task.deliverTo(mCallback);
        task.cancel(false);
        task.offerOpening(callback -> fail("cancelled opening"));
        task.onPostExecute(null);
        assertTrue(mCalls.isEmpty());
    }

    private static JSONObject firstRows() throws Exception {
        return new JSONObject("{\"success\":true,\"pageSize\":3,\"commentCount\":124,"
                + "\"requestId\":\"req-1\",\"comments\":[{\"_id\":\"one\",\"isNew\":true}]}");
    }

    @Test
    @SmallTest
    public void streamedRowsRetainPositionsFlagsAndTotals() throws Exception {
        GetCommentsWorkerTask task = request().progressive();
        BrowserExpressGetCommentsUtil.readPage(task, firstRows(), new BufferedReader(
                new StringReader("{\"requestId\":\"req-1\",\"offset\":1,\"comments\":["
                        + "{\"_id\":\"two\"},{\"_id\":\"three\",\"isNew\":true}]}\n")));
        task.onPostExecute(null);
        task.deliverTo(mCallback);
        assertEquals(Arrays.asList("total 124", "comments"), mCalls);
        assertEquals(3, mPage.size());
        assertTrue(mPage.get(0).isNew());
        assertEquals("two", mPage.get(1).getId());
        assertTrue(mPage.get(2).isNew());
        for (int i = 0; i < mPage.size(); i++) {
            assertEquals("req-1", mPage.get(i).getFeedSlot().requestId);
            assertEquals(i, mPage.get(i).getFeedSlot().position);
        }
    }

    @Test
    @SmallTest
    public void rejectsTruncatedCrossRequestAndMisalignedContinuations() throws Exception {
        for (String tail : Arrays.asList("",
                "{\"requestId\":\"req-1\",\"offset\":1,\"comments\":[]}",
                "{\"requestId\":\"req-2\",\"offset\":1,\"comments\":[{},{}]}",
                "{\"requestId\":\"req-1\",\"offset\":0,\"comments\":[{},{}]}")) {
            try {
                BrowserExpressGetCommentsUtil.readPage(request().progressive(), firstRows(),
                        new BufferedReader(new StringReader(tail)));
                fail("bad continuation");
            } catch (IOException expected) {
                // The worker retries once without streaming.
            }
        }
    }

    @Test
    @SmallTest
    public void regularJsonFallbackPreservesLocalChangesAndDoesNotResurrectRemovedRows()
            throws Exception {
        GetCommentsWorkerTask task = request().progressive();
        BrowserExpressGetCommentsUtil.readPage(task, new JSONObject(
                "{\"success\":true,\"comments\":[{\"_id\":\"posted\"},{\"_id\":\"new\"},"
                        + "{\"_id\":\"deleted\"},{\"_id\":\"new\"}]}"), null);
        task.deliverTo(mCallback);
        task.onPostExecute(null);
        List<Comment> more = BrowserExpressGetCommentsUtil.unseenRows(mPage,
                Collections.singletonList(mPage.get(2)), Collections.singletonList(mPage.get(0)));
        assertEquals(1, more.size());
        assertEquals("new", more.get(0).getId());
    }
}
