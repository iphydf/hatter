package me.jappie.hatter;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Color;
import com.google.android.material.R;
import com.google.android.material.button.MaterialButton;
import com.google.android.material.color.MaterialColors;

import static me.jappie.hatter.UIBridge.*;

/**
 * A filled, tonal, text or outlined button of Material. The emphasis decides
 * which one. The app can set other colours.
 */
final class HatterButton extends MaterialButton implements HatterNode.Shaped {
    // Opacity of the label colour on a pressed button (Material's state layer).
    private static final int PRESSED_ALPHA = 26;
    // Opacities of a disabled button in Material (12% and 38%).
    private static final int DISABLED_BACKGROUND_ALPHA = 31;
    private static final int DISABLED_LABEL_ALPHA = 97;

    // We don't use the context of the button because Material changes some colours there.
    private final Context theme;
    private int emphasis = UI_EMPHASIS_PRIMARY;
    private Integer ownBackground;
    private Integer ownLabel;
    private Integer ownBorder;

    HatterButton(Context context) {
        super(context);
        theme = context;
    }

    /** Set the emphasis, one of UI_EMPHASIS_*. */
    void setEmphasis(int emphasis) {
        this.emphasis = emphasis;
        dress();
    }

    @Override
    public void setOwnColours(Integer background, Integer border) {
        ownBackground = background;
        ownBorder = border;
        dress();
    }

    void setLabelColour(Integer label) {
        ownLabel = label;
        dress();
    }

    /** Let a button take taps, or draw it faded. */
    void setUsable(boolean usable) {
        setEnabled(usable);
        dress();
    }

    private int colour(int attribute) {
        return HatterTheme.colour(theme, attribute);
    }

    private void dress() {
        boolean filled = emphasis == UI_EMPHASIS_PRIMARY;
        boolean tonal = emphasis == UI_EMPHASIS_SECONDARY;
        boolean outlined = emphasis == UI_EMPHASIS_DESTRUCTIVE;
        int background = ownBackground != null ? ownBackground
            : filled ? colour(R.attr.colorPrimary) : tonal ? colour(R.attr.colorSecondaryContainer) : Color.TRANSPARENT;
        int label = ownLabel != null ? ownLabel
            : colour(filled ? R.attr.colorOnPrimary : tonal ? R.attr.colorOnSecondaryContainer : outlined ? R.attr.colorError : R.attr.colorPrimary);
        if (!isEnabled()) {
            int content = colour(R.attr.colorOnSurface);
            background = background == Color.TRANSPARENT ? background
                : MaterialColors.compositeARGBWithAlpha(content, DISABLED_BACKGROUND_ALPHA);
            label = MaterialColors.compositeARGBWithAlpha(content, DISABLED_LABEL_ALPHA);
        }
        setStrokeWidth(outlined || ownBorder != null ? HatterTheme.dp(theme, 1) : 0);
        setStrokeColor(ColorStateList.valueOf(ownBorder != null ? ownBorder : colour(R.attr.colorOutline)));
        // A button keeps the platform's background, with its insets and its
        // pressed look, and only takes the colour.
        setBackgroundTintList(ColorStateList.valueOf(background));
        setTextColor(label);
        setRippleColor(ColorStateList.valueOf(MaterialColors.compositeARGBWithAlpha(label, PRESSED_ALPHA)));
    }
}
