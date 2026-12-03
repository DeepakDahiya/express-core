/* Copyright (c) 2026 The Browser Express Authors. All rights reserved.
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at https://mozilla.org/MPL/2.0/. */

package org.chromium.chrome.browser.settings;

import android.content.Context;
import android.os.Bundle;

import androidx.annotation.Nullable;
import androidx.appcompat.app.AlertDialog;
import androidx.preference.Preference;
import androidx.preference.PreferenceCategory;
import androidx.preference.PreferenceScreen;

import org.chromium.base.supplier.ObservableSupplier;
import org.chromium.base.supplier.ObservableSupplierImpl;
import org.chromium.chrome.R;
import org.chromium.chrome.browser.ntp.FeedControls;
import org.chromium.components.browser_ui.settings.ChromeSwitchPreference;
import org.chromium.components.browser_ui.settings.TextMessagePreference;
import org.chromium.ui.widget.Toast;

import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

/**
 * Settings › Your feed (browser-express-node docs/feed-events.md, "Reader controls"): a switch
 * for every topic the feed can show, the hashtags the reader muted from a card's ⋯ menu, and
 * "Reset my feed". A switch that is on means the feed shows those stories. The screen draws itself
 * again from each answer the server gives.
 */
public class BrowserExpressFeedPreferences extends BravePreferenceFragment {
    private final ObservableSupplierImpl<String> mPageTitle = new ObservableSupplierImpl<>();

    private Preference mStatus;
    private PreferenceCategory mTopics;
    private PreferenceCategory mHashtags;
    /** Set while switches are set to match the server, which mustn't send a change. */
    private boolean mBinding;

    @Override
    public ObservableSupplier<String> getPageTitle() {
        return mPageTitle;
    }

    @Override
    public void onCreatePreferences(@Nullable Bundle savedInstanceState, @Nullable String rootKey) {
        super.onCreatePreferences(savedInstanceState, rootKey);
        mPageTitle.set(getString(R.string.browser_express_feed_settings_title));
        Context context = getPreferenceManager().getContext();
        PreferenceScreen screen = getPreferenceManager().createPreferenceScreen(context);
        setPreferenceScreen(screen);

        mStatus = new Preference(context);
        mStatus.setTitle(R.string.browser_express_feed_settings_loading);
        mStatus.setOnPreferenceClickListener(
                preference -> {
                    load();
                    return true;
                });
        screen.addPreference(mStatus);

        mTopics = new PreferenceCategory(context);
        mTopics.setTitle(R.string.browser_express_feed_settings_topics);
        mTopics.setVisible(false);
        screen.addPreference(mTopics);

        mHashtags = new PreferenceCategory(context);
        mHashtags.setTitle(R.string.browser_express_feed_settings_hashtags);
        mHashtags.setVisible(false);
        screen.addPreference(mHashtags);

        PreferenceCategory resetSection = new PreferenceCategory(context);
        screen.addPreference(resetSection);
        Preference reset = new Preference(context);
        reset.setTitle(R.string.browser_express_feed_reset);
        reset.setSummary(R.string.browser_express_feed_reset_summary);
        reset.setOnPreferenceClickListener(
                preference -> {
                    confirmReset();
                    return true;
                });
        resetSection.addPreference(reset);

        load();
    }

    private void load() {
        mStatus.setVisible(true);
        mStatus.setTitle(R.string.browser_express_feed_settings_loading);
        mStatus.setSelectable(false);
        FeedControls.load(this::show);
    }

    /** Draws the switches from the server's answer; null means loading them failed. */
    private void show(@Nullable FeedControls.State state) {
        if (!isAdded() || getContext() == null) return;
        if (state == null) {
            mStatus.setVisible(true);
            mStatus.setTitle(R.string.browser_express_feed_settings_load_failed);
            mStatus.setSelectable(true);
            return;
        }
        mStatus.setVisible(false);
        mBinding = true;
        Context context = getPreferenceManager().getContext();

        Set<String> mutedTopics = new HashSet<>();
        for (String topic : state.mutedTopics) mutedTopics.add(topic.toLowerCase(Locale.ROOT));
        mTopics.removeAll();
        for (String topic : state.topics) {
            String value = topic.toLowerCase(Locale.ROOT);
            ChromeSwitchPreference row = new ChromeSwitchPreference(context, null);
            row.setKey("topic_" + value);
            row.setTitle(FeedControls.topicTitle(context, value));
            row.setChecked(!mutedTopics.contains(value));
            row.setOnPreferenceChangeListener(
                    (preference, shown) -> {
                        if (mBinding) return true;
                        boolean muted = !(Boolean) shown;
                        FeedControls.setTopicMuted(value, muted, this::onChanged);
                        PostHogUtil.capture(
                                PostHogEventKeys.FEED_TOPIC_MUTED, "topic", value, "muted", muted);
                        return true;
                    });
            mTopics.addPreference(row);
        }
        mTopics.addPreference(
                footer(context, R.string.browser_express_feed_settings_topics_footer));
        mTopics.setVisible(!state.topics.isEmpty());

        mHashtags.removeAll();
        for (String hashtag : state.mutedHashtags) {
            ChromeSwitchPreference row = new ChromeSwitchPreference(context, null);
            row.setKey("hashtag_" + hashtag);
            row.setTitle("#" + hashtag);
            row.setChecked(false);
            row.setOnPreferenceChangeListener(
                    (preference, shown) -> {
                        if (mBinding) return true;
                        boolean muted = !(Boolean) shown;
                        FeedControls.setHashtagMuted(hashtag, muted, this::onChanged);
                        PostHogUtil.capture(
                                PostHogEventKeys.FEED_HASHTAG_MUTED,
                                "hashtag",
                                hashtag,
                                "muted",
                                muted);
                        return true;
                    });
            mHashtags.addPreference(row);
        }
        mHashtags.addPreference(
                footer(
                        context,
                        state.mutedHashtags.isEmpty()
                                ? R.string.browser_express_feed_settings_hashtags_none
                                : R.string.browser_express_feed_settings_hashtags_footer));
        mHashtags.setVisible(true);
        mBinding = false;
    }

    /**
     * The server's answer to a switch. The switches already say what was asked; a hashtag turned
     * back on stays listed until the screen opens again, so the reader can change their mind. A
     * failure puts every switch back as the server has it.
     */
    private void onChanged(@Nullable FeedControls.State state) {
        if (state != null || !isAdded() || getContext() == null) return;
        Toast.makeText(
                        getContext(),
                        R.string.browser_express_feed_settings_save_failed,
                        Toast.LENGTH_SHORT)
                .show();
        FeedControls.load(this::show);
    }

    private static Preference footer(Context context, int text) {
        TextMessagePreference footer = new TextMessagePreference(context, null);
        footer.setSummary(text);
        return footer;
    }

    private void confirmReset() {
        Context context = getContext();
        if (context == null) return;
        new AlertDialog.Builder(context, R.style.ThemeOverlay_BrowserUI_AlertDialog)
                .setTitle(R.string.browser_express_feed_reset_dialog_title)
                .setMessage(R.string.browser_express_feed_reset_dialog_message)
                .setNegativeButton(R.string.browser_express_feed_reset_cancel, null)
                .setPositiveButton(
                        R.string.browser_express_feed_reset_confirm,
                        (dialog, which) -> reset())
                .show();
    }

    private void reset() {
        PostHogUtil.capture(PostHogEventKeys.FEED_RESET);
        FeedControls.reset(
                ok -> {
                    Context context = getContext();
                    if (context == null) return;
                    Toast.makeText(
                                    context,
                                    ok
                                            ? R.string.browser_express_feed_reset_done
                                            : R.string.browser_express_feed_reset_failed,
                                    Toast.LENGTH_SHORT)
                            .show();
                });
    }
}
