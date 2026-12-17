/* Copyright (c) 2026 The Brave Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.browser_express_comments;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.Uri;
import android.os.Build;
import android.os.PowerManager;
import android.os.Trace;

import androidx.media3.common.Player;
import androidx.media3.database.StandaloneDatabaseProvider;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.datasource.DefaultDataSource;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.datasource.cache.CacheDataSource;
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor;
import androidx.media3.datasource.cache.SimpleCache;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.LoadControl;
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory;

import org.chromium.base.task.PostTask;
import org.chromium.base.task.TaskTraits;

import java.io.File;
import java.io.IOException;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Process-wide disk cache for comment and post media playback.
 *
 * Without it every ExoPlayer instance streams its bytes from the origin on
 * every bind — a reel swiped back to, an inline card scrolled past twice, an
 * audio bubble replayed all re-download in full. Media objects live under
 * versioned keys (a timestamp or UUID is part of the URL), so bytes cached
 * once are valid forever and eviction is purely an LRU space concern.
 *
 * {@link SimpleCache} refuses to share a directory between two live
 * instances, which is why everything here funnels through one singleton.
 */
public final class CommentMediaCache {
    /** LRU budget for cached media bytes. */
    private static final long MAX_CACHE_BYTES = 256L * 1024 * 1024;

    private static final String CACHE_DIR_NAME = "browser_express_media";

    private static SimpleCache sCache;
    private static final AtomicBoolean sWarming = new AtomicBoolean();
    private static final int PREFIX_BYTES = 256 * 1024;

    private CommentMediaCache() {}

    /**
     * Read a bounded prefix through the same disk cache as playback. No queue of speculative
     * loads, no decoder and no writes to viewing history. A stale hint can only warm unused
     * bytes and cannot change the displayed order.
     */
    public static boolean warmVideoPrefix(Context context, String hint) {
        Uri uri = Uri.parse(hint);
        if (!"https".equals(uri.getScheme()) || !"media.browser.express".equals(uri.getHost())
                || uri.getUserInfo() != null || uri.getPort() != -1) return false;
        if (!sWarming.compareAndSet(false, true)) return false;
        Context app = context.getApplicationContext();
        PostTask.postTask(TaskTraits.BEST_EFFORT_MAY_BLOCK, () -> {
            try {
                ConnectivityManager network = app.getSystemService(ConnectivityManager.class);
                PowerManager power = app.getSystemService(PowerManager.class);
                if (network == null || network.isActiveNetworkMetered()
                        || (power != null && power.isPowerSaveMode())) return;
                SimpleCache cache = getCache(app);
                if (cache.getCachedLength(hint, 0, PREFIX_BYTES) > 0) return;
                DataSource source = new CacheDataSource.Factory()
                        .setCache(cache)
                        .setUpstreamDataSourceFactory(new DefaultHttpDataSource.Factory()
                                .setConnectTimeoutMs(3000).setReadTimeoutMs(3000))
                        .createDataSource();
                try {
                    source.open(new DataSpec.Builder().setUri(uri).setLength(PREFIX_BYTES).build());
                    byte[] buffer = new byte[16 * 1024];
                    int remaining = PREFIX_BYTES;
                    while (remaining > 0) {
                        int read = source.read(buffer, 0, Math.min(remaining, buffer.length));
                        if (read <= 0) break;
                        remaining -= read;
                    }
                } finally {
                    source.close();
                }
            } catch (IOException | RuntimeException ignored) {
                // Best effort. The real player will make its usual request on a miss.
            } finally {
                sWarming.set(false);
            }
        });
        return true;
    }

    private static synchronized SimpleCache getCache(Context context) {
        if (sCache == null) {
            File dir =
                    new File(
                            context.getApplicationContext().getCacheDir(),
                            CACHE_DIR_NAME);
            sCache =
                    new SimpleCache(
                            dir,
                            new LeastRecentlyUsedCacheEvictor(MAX_CACHE_BYTES),
                            new StandaloneDatabaseProvider(
                                    context.getApplicationContext()));
        }
        return sCache;
    }

    /**
     * A data-source factory that reads through the shared cache and falls
     * back to the plain upstream on any cache error, so a corrupted cache
     * entry degrades to exactly today's uncached behaviour instead of a
     * playback failure. The upstream is a {@link DefaultDataSource}, so
     * content:// and file:// URIs (a just-posted comment still uploading)
     * keep working.
     */
    public static DataSource.Factory dataSourceFactory(Context context) {
        DefaultHttpDataSource.Factory httpFactory =
                new DefaultHttpDataSource.Factory()
                        .setAllowCrossProtocolRedirects(true);
        DefaultDataSource.Factory upstreamFactory =
                new DefaultDataSource.Factory(
                        context.getApplicationContext(), httpFactory);
        return new CacheDataSource.Factory()
                .setCache(getCache(context))
                .setUpstreamDataSourceFactory(upstreamFactory)
                .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR);
    }

    /**
     * Media-source factory for {@code ExoPlayer.Builder.setMediaSourceFactory}
     * so every player built for comment/post media reads through the cache.
     */
    public static DefaultMediaSourceFactory mediaSourceFactory(Context context) {
        return new DefaultMediaSourceFactory(dataSourceFactory(context));
    }

    /**
     * Pair prepare and first-frame markers in a local system trace. Neighboring pages may
     * prepare at the same time, so use a process-local player identity, never a media URL.
     */
    public static void prepareVideo(Player player, String surface) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || !Trace.isEnabled()) {
            player.prepare();
            return;
        }
        String prefix = "BrowserExpress." + surface + "." + System.identityHashCode(player);
        player.addListener(new Player.Listener() {
            @Override
            public void onRenderedFirstFrame() {
                Trace.beginSection(prefix + ".firstFrame");
                try {
                    player.removeListener(this);
                } finally {
                    Trace.endSection();
                }
            }
        });
        Trace.beginSection(prefix + ".prepare");
        try {
            player.prepare();
        } finally {
            Trace.endSection();
        }
    }

    /**
     * Buffering for short comment and post videos on cards and in the full-screen viewers.
     * ExoPlayer's default holds a video back until 2.5s of it has downloaded, which on a cold
     * CDN edge is most of the wait after the comments arrive. Here half a second starts it, a
     * stall needs 1.5s before resuming, and the player reads ahead 15–30s instead of 50s, so
     * the reels bound beside the current one fetch less while it plays.
     *
     * <p>A new instance per player: a load control belongs to one player.
     */
    public static LoadControl newFastStartLoadControl() {
        return new DefaultLoadControl.Builder()
                .setBufferDurationsMs(
                        /* minBufferMs= */ 15_000,
                        /* maxBufferMs= */ 30_000,
                        /* bufferForPlaybackMs= */ 500,
                        /* bufferForPlaybackAfterRebufferMs= */ 1_500)
                .build();
    }
}
