package me.jappie.hatter;

import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ColorFilter;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.drawable.Drawable;
import android.view.View;
import android.view.View.MeasureSpec;
import android.view.ViewGroup;
import android.view.ViewParent;
import android.view.Window;
import android.widget.HorizontalScrollView;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import androidx.core.view.WindowInsetsControllerCompat;
import com.google.android.material.color.MaterialColors;
import java.util.ArrayList;
import java.util.List;

/**
 * Fill the space under the bars of the system. If a box is at an edge of our part of the screen, we continue it to the
 * edge of the screen, like the bars of other apps. A view that scrolls continues under the bar at the bottom.
 */
final class HatterEdges extends Drawable {
    /** A view that scrolls vertically. */
    interface Scroller {
        /**
         * Make the view taller by the height of the bar at the bottom of the screen, or 0. The content still ends
         * above the bar. Returns whether something changed.
         */
        boolean continueUnder(int bar);
    }

    private final ViewGroup content;
    private final WindowInsetsControllerCompat bars;
    private final Paint paint = new Paint();
    // The boxes and their colours. The one on top comes last.
    private List<RectF> boxes = new ArrayList<>();
    private List<Integer> colours = new ArrayList<>();
    private List<Scroller> scrollers = new ArrayList<>();

    private HatterEdges(ViewGroup content, Window window) {
        this.content = content;
        bars = WindowCompat.getInsetsController(window, content);
    }

    /** Fill the padding of this view, which keeps our views clear of the bars. */
    static void fill(ViewGroup content, Window window) {
        HatterEdges edges = new HatterEdges(content, window);
        content.setBackground(edges);
        content.setClipToPadding(false);
        // Check the views before each frame. The app and animations may have moved them.
        content.getViewTreeObserver().addOnPreDrawListener(edges::update);
    }

    /** Returns false if we have to lay out the views again before we draw them. */
    private boolean update() {
        List<RectF> oldBoxes = boxes;
        List<Integer> oldColours = colours;
        List<Scroller> oldScrollers = scrollers;
        boxes = new ArrayList<>();
        colours = new ArrayList<>();
        scrollers = new ArrayList<>();
        addChildren(content, 0, 0, 1);
        if (!boxes.equals(oldBoxes) || !colours.equals(oldColours)) {
            invalidateSelf();
            setIconColour();
        }
        WindowInsetsCompat insets = ViewCompat.getRootWindowInsets(content);
        boolean keyboard = insets != null && insets.isVisible(WindowInsetsCompat.Type.ime());
        boolean changed = false;
        for (Scroller scroller : scrollers) {
            changed |= scroller.continueUnder(keyboard ? 0 : content.getPaddingBottom());
        }
        oldScrollers.removeAll(scrollers);
        for (Scroller scroller : oldScrollers) {
            changed |= scroller.continueUnder(0);
        }
        return !changed;
    }

    /** Use light or dark icons in the status bar, depending on the box behind them. */
    private void setIconColour() {
        boolean light = !HatterTheme.isNight();
        for (int i = 0; i < boxes.size(); i++) {
            if (boxes.get(i).contains(content.getWidth() / 2f, 0) && Color.alpha(colours.get(i)) == 255) {
                light = MaterialColors.isColorLight(colours.get(i));
            }
        }
        bars.setAppearanceLightStatusBars(light);
    }

    /** Get a larger size to measure a view with. */
    static int taller(int spec, int more) {
        return MeasureSpec.makeMeasureSpec(MeasureSpec.getSize(spec) + more, MeasureSpec.getMode(spec));
    }

    private void addChildren(ViewGroup parent, float left, float top, float alpha) {
        for (int i = 0; i < parent.getChildCount(); i++) {
            View child = parent.getChildAt(i);
            if (child.getVisibility() == View.VISIBLE) {
                add(child, left + child.getX(), top + child.getY(), alpha * child.getAlpha());
            }
        }
    }

    /** Add the boxes of this view and its children. The position is relative to {@link #content}. */
    private void add(View view, float left, float top, float alpha) {
        float right = left + view.getWidth(), bottom = top + view.getHeight();
        boolean atLeft = left < content.getPaddingLeft() + 0.5f, atTop = top < content.getPaddingTop() + 0.5f;
        boolean atRight = right > content.getWidth() - content.getPaddingRight() - 0.5f;
        boolean atBottom = bottom > content.getHeight() - content.getPaddingBottom() - 0.5f;
        if (!atLeft && !atTop && !atRight && !atBottom) {
            return;
        }
        HatterNode node = HatterNode.of(view);
        Integer colour = node == null ? null : node.fill();
        if (colour != null) {
            // We keep round corners.
            boxes.add(new RectF(
                atLeft && node.isSquare(3) ? 0 : left,
                atTop && node.isSquare(0) ? 0 : top,
                atRight && node.isSquare(1) ? content.getWidth() : right,
                atBottom && node.isSquare(2) ? content.getHeight() : bottom));
            colours.add(colour & 0xffffff | Math.round(Color.alpha(colour) * alpha) << 24);
        }
        // We can't look into these views, because the user can scroll them.
        if (view instanceof Scroller) {
            if (atBottom) {
                scrollers.add((Scroller) view);
                showOutside(view);
            }
        } else if (view instanceof ViewGroup && !(view instanceof HorizontalScrollView)) {
            addChildren((ViewGroup) view, left, top, alpha);
        }
    }

    /** Clip a view that scrolls to its size. The views around it may not do that (see showOutside). */
    static void clip(View view) {
        view.addOnLayoutChangeListener((changed, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom) ->
            changed.setClipBounds(new Rect(0, 0, right - left, bottom - top)));
    }

    /** Allow a view to draw outside of the views around it. */
    private void showOutside(View view) {
        for (ViewParent parent = view.getParent(); parent != content.getParent(); parent = parent.getParent()) {
            ((ViewGroup) parent).setClipChildren(false);
        }
    }

    @Override
    public void draw(Canvas canvas) {
        canvas.save();
        canvas.clipOutRect(content.getPaddingLeft(), content.getPaddingTop(),
            content.getWidth() - content.getPaddingRight(), content.getHeight() - content.getPaddingBottom());
        for (int i = 0; i < boxes.size(); i++) {
            paint.setColor(colours.get(i));
            canvas.drawRect(boxes.get(i), paint);
        }
        canvas.restore();
    }

    @Override
    public void setAlpha(int alpha) {
    }

    @Override
    public void setColorFilter(ColorFilter filter) {
    }

    @Override
    public int getOpacity() {
        return PixelFormat.TRANSLUCENT;
    }
}
