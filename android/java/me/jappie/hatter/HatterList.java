package me.jappie.hatter;

import android.content.Context;
import android.util.SparseIntArray;
import android.view.View;
import android.view.ViewGroup;
import android.widget.AbsListView;
import android.widget.BaseAdapter;
import android.widget.ListView;

import static me.jappie.hatter.UIBridge.*;

/** A lazy column. Native code renders an item into a row when the list asks for it. */
final class HatterList extends ListView implements AbsListView.OnScrollListener, HatterEdges.Scroller {
    // Row types for lazy lists. A row is only reused for an item of the same
    // type, so binding it mostly changes texts and doesn't make new views.
    // More shapes than this share types.
    private static final int ROW_TYPES = 16;

    // At most this many frames to the end, in case something lays the list
    // out every frame.
    private static final int TO_END_FRAMES = 300;

    private final Rows rows = new Rows();
    private int under;

    HatterList(Context context) {
        super(context);
        setDivider(null);
        setSelector(android.R.color.transparent);
        // Allow drawing items in the padding.
        setClipToPadding(false);
        setAdapter(rows);
    }

    @Override
    public boolean continueUnder(int bar) {
        if (bar == under) {
            return false;
        }
        int bottom = getPaddingBottom() - under;
        under = bar;
        setPadding(getPaddingLeft(), getPaddingTop(), getPaddingRight(), bottom);
        return true;
    }

    @Override
    public void setPadding(int left, int top, int right, int bottom) {
        super.setPadding(left, top, right, bottom + under);
    }

    @Override
    protected void onMeasure(int widthSpec, int heightSpec) {
        super.onMeasure(widthSpec, HatterEdges.taller(heightSpec, under));
    }

    /**
     * Show an item in a row and return its node ID. If the row is 0, this makes a
     * new one. Returns 0 if there is no such item.
     */
    private static native int bindRow(int list, int row, int position);
    private static native long itemKey(int list, int position);
    private static native long itemShape(int list, int position);
    private static native void onScrolled(int callback, int position);

    private int node() {
        return HatterNode.of(this).id;
    }

    private final class Rows extends BaseAdapter {
        private int count;

        @Override public int getCount() { return count; }
        @Override public Object getItem(int position) { return null; }
        @Override public boolean hasStableIds() { return true; }
        @Override public long getItemId(int position) { return itemKey(node(), position); }
        @Override public int getViewTypeCount() { return ROW_TYPES; }
        @Override public int getItemViewType(int position) {
            return (int) Math.floorMod(itemShape(node(), position), (long) ROW_TYPES);
        }

        @Override
        public View getView(int position, View reused, ViewGroup parent) {
            HatterNode given = HatterNode.of(reused);
            HatterNode row = HatterViews.node(bindRow(node(), given == null ? 0 : given.id, position));
            if (row == null) {
                return new View(getContext());
            }
            row.key = getItemId(position);
            return row.view;
        }

        /** Where the item with this key is now, trying a guess first, or -1. */
        int positionOf(long key, int guess) {
            if (guess >= 0 && guess < count && getItemId(guess) == key) {
                return guess;
            }
            for (int position = 0; position < count; position++) {
                if (getItemId(position) == key) {
                    return position;
                }
            }
            return -1;
        }
    }

    /** Set the number of items and show them again. */
    void setItemCount(int count) {
        // The list keeps its first position, not its item, so keep the item
        // shown last where it is when items before it come or go. Not the
        // first: that can belong with the items put before it, as a heading
        // does. At the end, the list follows the end itself.
        HatterNode last = atEnd() ? null : HatterNode.of(getChildAt(getChildCount() - 1));
        int was = getLastVisiblePosition();
        int added = count - rows.count;
        rows.count = count;
        rows.notifyDataSetChanged();
        if (callback >= 0 && firstItemsChanged(2 * getChildCount())) {
            changed = true;
        }
        if (last == null) {
            return;
        }
        int now = rows.positionOf(last.key, was + added);
        if (now >= 0 && now != was) {
            setSelectionFromTop(now, last.view.getTop() - getPaddingTop());
        }
    }

    /** Start at the end. New items keep the list there until the user scrolls away. */
    void keepAtEnd() {
        setStackFromBottom(true);
        setTranscriptMode(TRANSCRIPT_MODE_NORMAL);
    }

    /**
     * Android only follows the end of a list for new data. A growing row would
     * push the end off the screen. We handle that like new data.
     */
    @Override
    protected void layoutChildren() {
        if (getTranscriptMode() == TRANSCRIPT_MODE_NORMAL && atEnd() && rowsChanged()) {
            rows.notifyDataSetChanged();
        }
        super.layoutChildren();
    }

    private boolean rowsChanged() {
        for (int i = 0; i < getChildCount(); i++) {
            if (getChildAt(i).isLayoutRequested()) {
                return true;
            }
        }
        return false;
    }

    /** Whether a list shows its end. */
    private boolean atEnd() {
        View last = getChildAt(getChildCount() - 1);
        return getCount() == 0 || (getLastVisiblePosition() >= getCount() - 1
            && (last == null || last.getBottom() <= getHeight() - getPaddingBottom()));
    }

    /** The callback for the position of the list. It is -1 if nobody watches the list. */
    private int callback = -1;
    /**
     * The last position that we sent to each callback, one of UI_LIST_*. Android can recreate the activity. The app
     * then still has the position of the old list.
     */
    private static final SparseIntArray SENT = new SparseIntArray();
    /** Whether the first items changed since the last layout. */
    private boolean changed;
    // The number of items and the keys of the first ones, as last seen.
    private int firstCount;
    private long[] firstKeys = new long[0];

    /**
     * Tell a callback when the list is near its start (within a screen, so
     * what comes before can be there before it is), at its end, both or
     * neither, and again when its items change while it is near its start.
     */
    void watch(int callback) {
        this.callback = callback;
        changed = false;
        setOnScrollListener(this);
    }

    /**
     * Whether the number of items or the keys of the first ones, up to
     * this many, changed since last asked.
     */
    private boolean firstItemsChanged(int upTo) {
        long[] now = new long[Math.min(upTo, rows.count)];
        boolean different = rows.count != firstCount;
        for (int position = 0; position < now.length; position++) {
            now[position] = rows.getItemId(position);
            different |= position < firstKeys.length && now[position] != firstKeys[position];
        }
        firstCount = rows.count;
        firstKeys = now;
        return different;
    }

    @Override
    public void onScrollStateChanged(AbsListView list, int state) {
        // The user takes over from a scroll to the end.
        if (state == SCROLL_STATE_TOUCH_SCROLL) {
            removeCallbacks(toEnd);
        }
    }

    @Override
    public void onScroll(AbsListView list, int first, int visible, int total) {
        boolean nearStart = first < visible;
        int position = atEnd() ? (nearStart ? UI_LIST_BOTH : UI_LIST_END) : nearStart ? UI_LIST_START : UI_LIST_MIDDLE;
        // Near the start again after its items change, as what came
        // in may not have taken it away from there.
        boolean again = changed && nearStart;
        changed = false;
        if (position != SENT.get(callback, UI_LIST_END) || again) {
            SENT.put(callback, position);
            int receiver = callback;
            // Later, as a list scrolls while it is laid out, which
            // can be while native code renders.
            post(() -> onScrolled(receiver, position));
        }
    }

    /** Scroll one step closer to the end. */
    private final Runnable toEnd = this::stepToEnd;
    // Where the list was, to stop if it can't go further.
    private int stepFirst;
    private int stepTop;
    private int steps;

    /**
     * Scroll a list to its end, the end of its last item too, also as items
     * come in on the way. From afar it jumps to a screen before the end
     * first.
     */
    void scrollToEnd() {
        removeCallbacks(toEnd);
        int screen = Math.max(1, getChildCount());
        if (getCount() - 1 - getLastVisiblePosition() > 2 * screen) {
            setSelection(getCount() - screen);
        }
        stepFirst = -1;
        steps = 0;
        postOnAnimation(toEnd);
    }

    private void stepToEnd() {
        if (!isAttachedToWindow() || ++steps > TO_END_FRAMES) {
            return;
        }
        // What came in shows after the layout, so where the list is now
        // says nothing yet.
        if (isLayoutRequested()) {
            postOnAnimation(toEnd);
            return;
        }
        View firstChild = getChildAt(0);
        int top = firstChild == null ? 0 : firstChild.getTop();
        if (atEnd() || (getFirstVisiblePosition() == stepFirst && top == stepTop)) {
            return;
        }
        stepFirst = getFirstVisiblePosition();
        stepTop = top;
        int stride = Math.max(1, getHeight() / 3);
        View last = getChildAt(getChildCount() - 1);
        int below = last == null ? stride : last.getBottom() - (getHeight() - getPaddingBottom());
        boolean lastShown = getLastVisiblePosition() >= getCount() - 1;
        scrollListBy(lastShown ? Math.max(1, Math.min(stride, below)) : stride);
        postOnAnimation(toEnd);
    }

    /** Scroll a list to an item. Does nothing if the item is fully visible. */
    void scrollToItem(int index) {
        removeCallbacks(toEnd);
        View item = getChildAt(index - getFirstVisiblePosition());
        boolean visible = item != null && item.getTop() >= getPaddingTop()
            && item.getBottom() <= getHeight() - getPaddingBottom();
        if (!visible) {
            setSelectionFromTop(index, getHeight() / 3);
        }
    }
}
