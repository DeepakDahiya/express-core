/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.ntp;

import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;

import androidx.annotation.Nullable;

import org.chromium.base.ContextUtils;
import org.chromium.base.IntentUtils;

/**
 * The system share sheet for a story or one of its takes, reporting the app the reader picks as
 * the {@code share} event's {@code channel} ("whatsapp", "telegram", ... or the app's package).
 * Closing the sheet without picking sends nothing.
 */
public final class ShareChannel {
    private static final String ACTION_CHOSEN =
            "org.chromium.chrome.browser.ntp.ShareChannel.CHOSEN";
    private static final String EXTRA_POST_ID = "post_id";
    private static final String EXTRA_TAKE_ID = "take_id";
    private static final String EXTRA_REQUEST_ID = "request_id";
    private static final String EXTRA_POSITION = "position";

    private static boolean sReceiverRegistered;
    /** Each sheet gets its own pending intent, so two shares never overwrite each other's ids. */
    private static int sNextRequestCode;

    private ShareChannel() {}

    /**
     * {@code send} in a share sheet titled {@code title}, telling {@link FeedEvents} which app
     * the reader shared {@code postId} (and {@code takeId}, for a take) to.
     */
    public static Intent chooser(
            Context context,
            Intent send,
            @Nullable CharSequence title,
            String postId,
            @Nullable String takeId,
            @Nullable FeedSlot slot) {
        Context app = ContextUtils.getApplicationContext();
        if (!FeedEvents.isObjectId(postId)) return Intent.createChooser(send, title);
        registerReceiver(app);
        Intent chosen = new Intent(ACTION_CHOSEN).setPackage(app.getPackageName());
        chosen.putExtra(EXTRA_POST_ID, postId);
        if (takeId != null) chosen.putExtra(EXTRA_TAKE_ID, takeId);
        if (slot != null) {
            chosen.putExtra(EXTRA_REQUEST_ID, slot.requestId);
            chosen.putExtra(EXTRA_POSITION, slot.position);
        }
        // Mutable: the share sheet adds the app that was picked.
        PendingIntent callback =
                PendingIntent.getBroadcast(
                        app,
                        sNextRequestCode++,
                        chosen,
                        PendingIntent.FLAG_UPDATE_CURRENT
                                | IntentUtils.getPendingIntentMutabilityFlag(true));
        return Intent.createChooser(send, title, callback.getIntentSender());
    }

    private static void registerReceiver(Context app) {
        if (sReceiverRegistered) return;
        sReceiverRegistered = true;
        ContextUtils.registerNonExportedBroadcastReceiver(
                app,
                new BroadcastReceiver() {
                    @Override
                    public void onReceive(Context context, Intent intent) {
                        onChosen(intent);
                    }
                },
                new IntentFilter(ACTION_CHOSEN));
    }

    private static void onChosen(Intent intent) {
        String postId = intent.getStringExtra(EXTRA_POST_ID);
        if (postId == null) return;
        ComponentName component =
                IntentUtils.safeGetParcelableExtra(intent, Intent.EXTRA_CHOSEN_COMPONENT);
        FeedSlot slot =
                FeedSlot.of(
                        intent.getStringExtra(EXTRA_REQUEST_ID),
                        intent.getIntExtra(EXTRA_POSITION, -1));
        FeedEvents.recordShare(
                postId,
                intent.getStringExtra(EXTRA_TAKE_ID),
                slot,
                channelOf(component != null ? component.getPackageName() : null));
    }

    /** The event's name for the app a share went to. */
    static String channelOf(@Nullable String packageName) {
        if (packageName == null || packageName.isEmpty()) return "other";
        switch (packageName) {
            case "com.whatsapp":
            case "com.whatsapp.w4b":
                return "whatsapp";
            case "org.telegram.messenger":
            case "org.telegram.messenger.web":
                return "telegram";
            case "com.instagram.android":
                return "instagram";
            case "com.facebook.katana":
            case "com.facebook.lite":
                return "facebook";
            case "com.facebook.orca":
            case "com.facebook.mlite":
                return "messenger";
            case "com.twitter.android":
                return "x";
            case "com.snapchat.android":
                return "snapchat";
            case "com.linkedin.android":
                return "linkedin";
            case "com.google.android.gm":
                return "gmail";
            case "com.google.android.apps.messaging":
            case "com.samsung.android.messaging":
            case "com.android.mms":
                return "sms";
            default:
                return packageName;
        }
    }
}
