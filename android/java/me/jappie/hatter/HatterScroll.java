package me.jappie.hatter;

import android.content.Context;
import android.widget.ScrollView;

/** A page that the user can scroll. If it's at the bottom of the screen, it continues under the system's bar. */
final class HatterScroll extends ScrollView implements HatterEdges.Scroller {
    private int under;

    HatterScroll(Context context) {
        super(context);
        // Draw the content under the bar too.
        setClipToPadding(false);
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
}
