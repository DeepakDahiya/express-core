/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.ntp;

import android.os.SystemClock;

import androidx.annotation.Nullable;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * Which response served an item and where in it: the {@code requestId} of the feed page or takes
 * page, and the item's {@code position} in the whole list (0 = first, counted across pages).
 * Every event about the item sends both back, so the server can join it to what it showed.
 *
 * <p>Also remembers the feed slot of each post the reader opened from a feed card, for the events
 * the comments sheet sends about that post. A sheet opened any other way (a notification, a share
 * link) finds none and sends its events without one.
 */
public final class FeedSlot {
    /** A card tap opens its sheet well within this; a later claim is some other opening. */
    private static final long OPEN_CLAIM_WINDOW_MS = 10_000;

    private static final int MAX_OPENED = 20;

    public final String requestId;
    public final int position;

    private FeedSlot(String requestId, int position) {
        this.requestId = requestId;
        this.position = position;
    }

    /** The slot, or null when the response had no request id (an older server). */
    @Nullable
    public static FeedSlot of(@Nullable String requestId, int position) {
        if (requestId == null || requestId.isEmpty() || position < 0) return null;
        return new FeedSlot(requestId, position);
    }

    private static final class Opened {
        final FeedSlot slot;
        final long atMs;

        Opened(FeedSlot slot, long atMs) {
            this.slot = slot;
            this.atMs = atMs;
        }
    }

    /** Post id → the feed slot it was opened from, newest last. UI thread. */
    private static final LinkedHashMap<String, Opened> sOpened =
            new LinkedHashMap<String, Opened>() {
                @Override
                protected boolean removeEldestEntry(Map.Entry<String, Opened> eldest) {
                    return size() > MAX_OPENED;
                }
            };

    /** The reader opened {@code postId} from its feed card, served at {@code slot}. */
    public static void noteOpenedFromFeed(String postId, @Nullable FeedSlot slot) {
        if (postId == null || slot == null) return;
        sOpened.remove(postId);
        sOpened.put(postId, new Opened(slot, SystemClock.elapsedRealtime()));
    }

    /**
     * The feed slot {@code postId}'s comments were just opened from, or null when they weren't
     * opened from a feed card. Used up by the call.
     */
    @Nullable
    public static FeedSlot claimOpenedFromFeed(@Nullable String postId) {
        if (postId == null) return null;
        Opened opened = sOpened.remove(postId);
        if (opened == null) return null;
        return SystemClock.elapsedRealtime() - opened.atMs <= OPEN_CLAIM_WINDOW_MS
                ? opened.slot
                : null;
    }
}
