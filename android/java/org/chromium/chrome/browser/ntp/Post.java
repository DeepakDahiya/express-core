package org.chromium.chrome.browser.ntp;
import org.chromium.chrome.browser.browser_express_comments.Vote;
import org.chromium.chrome.browser.browser_express_comments.Comment;
import androidx.annotation.Nullable;

import java.util.List;
import java.util.ArrayList;

public class Post{  
    private final String _id;  
    private final String content;  
    private final String type;  
    private final String title;  
    private final String imageUrl;  
    private final String url;  
    private final int upvoteCount;  
    private final int downvoteCount;  
    private final int commentCount;  
    private final String publisherName;  
    private final String publisherImageUrl;  
    private final Boolean redirect;
    private final Boolean showFull;
    private final Vote didVote;
    private final SubPost subPost;
    private List<Comment> comments;
    // Set by the parser after construction; each may be missing from older API responses.
    private long createdAtMs;
    private int reactionCount;
    private List<String> topReactions = new ArrayList<>();
    private @Nullable String hashtag;
    private @Nullable String category;
    private @Nullable String audioUrl;
    private long audioDurationMs;
    private @Nullable NewTakes newTakes;
    /** The server's pick for the first-launch walkthrough to feature (walkthroughPostId). */
    private boolean walkthroughFeatured;
    // Where the feed served it (docs/feed-events.md), and why ("why this post").
    private @Nullable String requestId;
    private int pageIndex = -1;
    private int feedPosition = -1;
    private @Nullable Why why;

    public Post(String _id, String content, String type, String title, String imageUrl, String url, int upvoteCount, int downvoteCount, int commentCount, String publisherName, String publisherImageUrl, Boolean redirect, Boolean showFull, Vote vote, SubPost subPost) {  
        this._id = _id;  
        this.content = content;
        this.type = type;
        this.title = title;
        this.imageUrl = imageUrl;
        this.url = url;
        this.upvoteCount = upvoteCount;
        this.downvoteCount = downvoteCount;
        this.commentCount = commentCount;
        this.publisherName = publisherName;
        this.didVote = vote;
        this.redirect = redirect;
        this.showFull = showFull;
        this.publisherImageUrl = publisherImageUrl;
        this.subPost = subPost;
    }  

    public List<Comment> getComments() {  
        return this.comments;  
    }  

    public void setComments(List<Comment> comments) {  
        this.comments = comments;  
    }  

    public String getId() {  
        return this._id;  
    }  

    public String getType() {  
        return this.type;  
    }  

    public String getImageUrl() {  
        return this.imageUrl;  
    }  

    public String getUrl() {  
        return this.url;  
    }  

    public Boolean getShowFull() {  
        return this.showFull;  
    }

    public String getTitle() {  
        return this.title;  
    }

    public Boolean getRedirect() {  
        return this.redirect;  
    }

    public String getPublisherImageUrl() {  
        return this.publisherImageUrl;  
    }  

    public String getPublisherName() {  
        return this.publisherName;  
    }  

    public Vote getDidVote() {  
        return this.didVote;  
    }  

    public String getContent() {  
        return this.content;  
    }  

    public int getUpvoteCount() {  
        return this.upvoteCount;  
    }  

    public int getDownvoteCount() {  
        return this.downvoteCount;  
    }  

    public int getCommentCount() {  
        return this.commentCount;  
    }  

    public SubPost getSubPost() {
        return this.subPost;
    }

    /** When the post (or the tweet/reel it mirrors) was published, or 0 if unknown. */
    public long getCreatedAtMs() {
        return this.createdAtMs;
    }

    public void setCreatedAtMs(long createdAtMs) {
        this.createdAtMs = createdAtMs;
    }

    /** Reactions summed over the post's top-level comments. */
    public int getReactionCount() {
        return this.reactionCount;
    }

    /** The most used of those reactions' emoji, most used first. */
    public List<String> getTopReactions() {
        return this.topReactions;
    }

    public void setReactions(int reactionCount, List<String> topReactions) {
        this.reactionCount = reactionCount;
        this.topReactions = topReactions;
    }

    /** The post's hashtag (KohliKaKamaal), without the "#"; null when it has none. */
    public @Nullable String getHashtag() {
        return this.hashtag;
    }

    public void setHashtag(@Nullable String hashtag) {
        this.hashtag = hashtag;
    }

    /**
     * What the post is about, as the server's tagger decided it (utils/post-tags.ts
     * POST_CATEGORIES: world, india, politics, sports, ...), lower case; null when untagged.
     */
    public @Nullable String getCategory() {
        return this.category;
    }

    public void setCategory(@Nullable String category) {
        this.category = category;
    }

    /** World news: the tagger's "world" category, international stories. */
    public boolean isWorldNews() {
        return "world".equals(this.category);
    }

    /** A voice post's audio, or null. */
    public @Nullable String getAudioUrl() {
        return this.audioUrl;
    }

    /** The audio's length if the server knows it, else 0. */
    public long getAudioDurationMs() {
        return this.audioDurationMs;
    }

    public void setAudio(@Nullable String audioUrl, long audioDurationMs) {
        this.audioUrl = audioUrl;
        this.audioDurationMs = audioDurationMs;
    }

    /**
     * The takes posted since the reader last opened this post's stream, while the card shows
     * them; null otherwise, and once the reader opens the stream from the card.
     */
    public @Nullable NewTakes getNewTakes() {
        return this.newTakes;
    }

    public void setNewTakes(@Nullable NewTakes newTakes) {
        this.newTakes = newTakes;
    }

    /** Whether the server picked this post for the first-launch walkthrough to feature. */
    public boolean isWalkthroughFeatured() {
        return this.walkthroughFeatured;
    }

    public void setWalkthroughFeatured(boolean walkthroughFeatured) {
        this.walkthroughFeatured = walkthroughFeatured;
    }

    /** The feed response that served this post ({@code requestId}), or null from older servers. */
    public @Nullable String getRequestId() {
        return this.requestId;
    }

    /** The post's index in its feed page, as the server sent it. */
    public int getPageIndex() {
        return this.pageIndex;
    }

    public void setServedIn(@Nullable String requestId, int pageIndex) {
        this.requestId = requestId;
        this.pageIndex = pageIndex;
    }

    /** The post's place in the whole feed, counted from 0 across pages; -1 until known. */
    public int getFeedPosition() {
        return this.feedPosition;
    }

    public void setFeedPosition(int feedPosition) {
        this.feedPosition = feedPosition;
    }

    /** The response and position that served this post, for the events about it; or null. */
    public @Nullable FeedSlot getFeedSlot() {
        return FeedSlot.of(this.requestId, this.feedPosition);
    }

    /** Why the reader's own feed shows this post ("why this post"), or null. */
    public @Nullable Why getWhy() {
        return this.why;
    }

    public void setWhy(@Nullable Why why) {
        this.why = why;
    }

    /**
     * The "why this post" line of a post in a reader's personalized feed: {@code kind} (pinned,
     * explore, story, interest, new, trending, popular), the {@code topic} it names if any, and
     * the server's English {@code text}.
     */
    public static final class Why {
        public final String kind;
        public final @Nullable String topic;
        public final String text;

        public Why(String kind, @Nullable String topic, String text) {
            this.kind = kind;
            this.topic = topic;
            this.text = text;
        }
    }
}
