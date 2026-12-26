package me.jappie.hatter;

import android.content.Context;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.widget.TextView;
import com.google.android.material.R;
import java.text.NumberFormat;

/** Draw a count as Material's badge. The pill is at least as wide as it is tall. */
final class HatterBadge extends TextView implements HatterNode.Shaped {
    // Badges stop counting at 999, like Material.
    private static final int MOST = 999;

    private final GradientDrawable pill = new GradientDrawable();
    private boolean quiet;
    private Integer ownBackground;

    HatterBadge(Context context) {
        super(context);
        setTextAppearance(HatterTheme.resolve(context, R.attr.textAppearanceLabelSmall));
        setGravity(Gravity.CENTER);
        setMinHeight(HatterTheme.dp(context, 16));
        setMinWidth(HatterTheme.dp(context, 16));
        // A radius over half the height rounds the ends fully.
        pill.setCornerRadius(HatterTheme.dp(context, 100));
        setBackground(pill);
        dress();
    }

    void setCount(int count) {
        NumberFormat digits = NumberFormat.getIntegerInstance();
        String text = count > MOST ? digits.format(MOST) + "+" : digits.format(count);
        setText(text);
        // Material draws a single character in a circle, and pads longer text.
        int padding = text.length() > 1 ? HatterTheme.dp(getContext(), 4) : 0;
        setPadding(padding, 0, padding, 0);
    }

    /** Colour the badge in the primary colour, or in the outline colour when quiet. */
    void setQuiet(boolean quiet) {
        this.quiet = quiet;
        dress();
    }

    @Override
    public void setOwnColours(Integer background, Integer border) {
        ownBackground = background;
        pill.setStroke(border == null ? 0 : HatterTheme.dp(getContext(), 1), border == null ? 0 : border);
        dress();
    }

    private void dress() {
        pill.setColor(ownBackground != null ? ownBackground : colour(quiet ? R.attr.colorOutline : R.attr.colorPrimary));
        setTextColor(colour(quiet ? R.attr.colorSurface : R.attr.colorOnPrimary));
    }

    private int colour(int attribute) {
        return HatterTheme.colour(getContext(), attribute);
    }
}
