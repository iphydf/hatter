package me.jappie.hatter;

import android.annotation.SuppressLint;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewGroup;
import android.view.ViewParent;
import android.widget.AbsListView;
import android.widget.ScrollView;

/** Handle the touches of a node. Move the closest node that can be swiped with the finger. */
final class HatterSwipe implements View.OnTouchListener {
    // A swipe moves the view at most this far (in dp).
    private static final int DISTANCE = 48;
    // Part of the distance needed for the action.
    private static final float ENOUGH = 0.8f;

    private final HatterNode node;
    private final float distance;
    private final int slop;
    // We move this view with the finger. It's null if nothing handles swipes.
    private View moving;
    private float startX;
    private float startY;
    private boolean swiping;

    HatterSwipe(HatterNode node) {
        this.node = node;
        distance = DISTANCE * node.view.getResources().getDisplayMetrics().density;
        slop = ViewConfiguration.get(node.view.getContext()).getScaledTouchSlop();
    }

    @Override
    @SuppressLint("ClickableViewAccessibility")
    public boolean onTouch(View view, MotionEvent event) {
        float moved = event.getRawX() - startX;
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                swiping = false;
                moving = null;
                if (node.passes) {
                    return false;
                }
                node.takeTouches();
                HatterNode swiped = node.closest(UIBridge.UI_EVENT_SWIPE);
                moving = swiped == null ? null : swiped.view;
                startX = event.getRawX();
                startY = event.getRawY();
                // We need to handle the start of the touch to get the rest.
                // Clickable views already do that.
                return moving != null && !(view.isClickable() || view.isLongClickable());
            case MotionEvent.ACTION_MOVE:
                if (moving != null && !swiping && moved > slop && moved > 2 * Math.abs(event.getRawY() - startY)) {
                    start(view, event);
                }
                if (swiping) {
                    moving.setTranslationX(Math.max(0, Math.min(distance, moved - slop)));
                }
                return swiping;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_CANCEL:
                if (!swiping) {
                    return false;
                }
                swiping = false;
                boolean enough = moving.getTranslationX() >= ENOUGH * distance;
                moving.animate().translationX(0);
                if (enough && event.getActionMasked() == MotionEvent.ACTION_UP) {
                    node.send(UIBridge.UI_EVENT_SWIPE);
                }
                return true;
            default:
                return swiping;
        }
    }

    private void start(View view, MotionEvent event) {
        swiping = true;
        view.getParent().requestDisallowInterceptTouchEvent(true);
        // Allow drawing the view outside the row.
        for (ViewParent parent = moving.getParent(); parent instanceof ViewGroup; parent = parent.getParent()) {
            ((ViewGroup) parent).setClipChildren(false);
            if (parent instanceof AbsListView || parent instanceof ScrollView) {
                break;
            }
        }
        // Cancel the tap or long press for this touch.
        MotionEvent cancel = MotionEvent.obtain(event);
        cancel.setAction(MotionEvent.ACTION_CANCEL);
        view.onTouchEvent(cancel);
        cancel.recycle();
    }
}
