/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.ntp;

import android.os.SystemClock;

import androidx.annotation.Nullable;

import org.chromium.base.ThreadUtils;
import org.chromium.chrome.browser.browser_express_comments.Comment;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * The takes of a story on screen in its stream, each reported as a {@code take_view} when it
 * leaves the screen ({@link FeedEvents#recordTakeView}): how long its video played, or for any
 * other take how long it was on screen; the video's length, loops past the end, whether it played
 * with sound, and what ended the view.
 *
 * <p>The stream says which takes are on screen ({@link #sync}), and the take players say when
 * they play ({@link #playing}, {@link #looped}); either may come first. A video that never played
 * while it was on screen (an inline card that wasn't the page's first) is counted by its time on
 * screen like a still, not as a zero-length watch. UI thread.
 */
public final class TakeViews {
    public static final String ENDED_NEXT_TAKE = "next_take";
    public static final String ENDED_NEXT_STORY = "next_story";
    public static final String ENDED_BACK = "back";
    public static final String ENDED_APP_CLOSED = "app_closed";
    public static final String ENDED_OTHER = "other";

    private static final class View {
        final String postId;
        final String takeId;
        @Nullable final FeedSlot slot;
        final boolean video;
        /** {@link FeedSession#foregroundClockMs} when it came on screen. */
        final long shownAtMs;
        /** {@link SystemClock#elapsedRealtime} when the current stretch of play began; -1. */
        long playingSinceMs = -1;
        long playedMs;
        boolean everPlayed;
        boolean soundOn;
        long lengthMs;
        int replays;

        View(String postId, String takeId, @Nullable FeedSlot slot, boolean video) {
            this.postId = postId;
            this.takeId = takeId;
            this.slot = slot;
            this.video = video;
            this.shownAtMs = FeedSession.foregroundClockMs();
        }

        void startPlaying(long now, boolean sound, long length) {
            if (playingSinceMs < 0) playingSinceMs = now;
            everPlayed = true;
            soundOn |= sound;
            if (length > 0) lengthMs = length;
        }

        void stopPlaying(long now) {
            if (playingSinceMs < 0) return;
            playedMs += now - playingSinceMs;
            playingSinceMs = -1;
        }
    }

    private static final class Playing {
        boolean sound;
        long lengthMs;
    }

    /** Takes on screen, by take id. */
    private static final Map<String, View> sOpen = new LinkedHashMap<>();

    /** Takes whose player is playing right now, on screen or not yet. */
    private static final Map<String, Playing> sPlaying = new HashMap<>();

    private TakeViews() {}

    /**
     * The takes of {@code postId}'s stream now on screen are {@code onScreen}: the others of that
     * stream leave it ({@code endedBy}) and these come on if they weren't.
     */
    public static void sync(String postId, List<Comment> onScreen, String endedBy) {
        ThreadUtils.assertOnUiThread();
        if (!FeedEvents.isObjectId(postId)) return;
        Set<String> ids = new HashSet<>();
        for (Comment take : onScreen) {
            if (take != null && FeedEvents.isObjectId(take.getId())) ids.add(take.getId());
        }
        for (View view : new ArrayList<>(sOpen.values())) {
            if (view.postId.equals(postId) && !ids.contains(view.takeId)) end(view, endedBy);
        }
        long now = SystemClock.elapsedRealtime();
        for (Comment take : onScreen) {
            if (take == null || !ids.contains(take.getId()) || sOpen.containsKey(take.getId())) {
                continue;
            }
            View view =
                    new View(postId, take.getId(), take.getFeedSlot(), take.hasVideoMedia());
            Playing playing = sPlaying.get(take.getId());
            if (playing != null) view.startPlaying(now, playing.sound, playing.lengthMs);
            sOpen.put(take.getId(), view);
        }
    }

    /** Every take of {@code postId}'s stream leaves the screen. */
    public static void endStream(@Nullable String postId, String endedBy) {
        ThreadUtils.assertOnUiThread();
        if (postId == null) return;
        for (View view : new ArrayList<>(sOpen.values())) {
            if (view.postId.equals(postId)) end(view, endedBy);
        }
    }

    /** {@code takeId} leaves the screen, e.g. the reader took it off with "Not interested". */
    public static void end(@Nullable String takeId, String endedBy) {
        ThreadUtils.assertOnUiThread();
        View view = takeId != null ? sOpen.get(takeId) : null;
        if (view != null) end(view, endedBy);
    }

    /** Every take on screen leaves it, e.g. the app went to the background. */
    public static void endAll(String endedBy) {
        ThreadUtils.assertOnUiThread();
        for (View view : new ArrayList<>(sOpen.values())) end(view, endedBy);
    }

    /**
     * A take's video started or stopped playing, or its sound changed while it plays. {@code
     * lengthMs} is the video's length when known, else 0 or less.
     */
    public static void playing(
            @Nullable String takeId, boolean isPlaying, boolean soundOn, long lengthMs) {
        ThreadUtils.assertOnUiThread();
        if (takeId == null) return;
        long now = SystemClock.elapsedRealtime();
        View view = sOpen.get(takeId);
        if (isPlaying) {
            Playing playing = sPlaying.get(takeId);
            if (playing == null) {
                playing = new Playing();
                sPlaying.put(takeId, playing);
            }
            playing.sound = soundOn;
            if (lengthMs > 0) playing.lengthMs = lengthMs;
            if (view != null) view.startPlaying(now, soundOn, lengthMs);
        } else {
            sPlaying.remove(takeId);
            if (view != null) view.stopPlaying(now);
        }
    }

    /** A take's video ran past its end and started over. */
    public static void looped(@Nullable String takeId) {
        ThreadUtils.assertOnUiThread();
        View view = takeId != null ? sOpen.get(takeId) : null;
        if (view != null) view.replays++;
    }

    private static void end(View view, String endedBy) {
        sOpen.remove(view.takeId);
        view.stopPlaying(SystemClock.elapsedRealtime());
        boolean watchedAsVideo = view.video && view.everPlayed;
        long watchMs =
                watchedAsVideo
                        ? view.playedMs
                        : Math.max(0, FeedSession.foregroundClockMs() - view.shownAtMs);
        FeedEvents.recordTakeView(
                view.postId,
                view.takeId,
                view.slot,
                watchMs,
                watchedAsVideo ? view.lengthMs : 0,
                watchedAsVideo ? view.replays : 0,
                watchedAsVideo ? Boolean.valueOf(view.soundOn) : null,
                endedBy);
    }
}
