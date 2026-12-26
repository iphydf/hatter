package me.jappie.hatter;

import android.content.Context;
import android.graphics.Color;
import android.graphics.Typeface;
import com.google.android.material.R;
import com.google.android.material.textfield.TextInputEditText;
import com.google.android.material.textfield.TextInputLayout;

/** Material's outlined text field. */
final class HatterField extends TextInputLayout implements HatterNode.Shaped {
    // Half the height of a field with one line. Material can't draw a larger radius there.
    private static final int MAX_RADIUS = 28;

    final TextInputEditText edit;
    private final float ownRadius = getBoxCornerRadiusTopStart();
    private String hint = "";

    HatterField(Context context) {
        super(context, null, R.attr.textInputOutlinedStyle);
        // Material limits the width. We leave that to the app.
        setMaxWidth(-1);
        // The layout has a context with the style for the text.
        edit = new TextInputEditText(getContext());
        // We don't know what the field is for. Android would suggest addresses in a chat and
        // offer to save each password.
        edit.setImportantForAutofill(IMPORTANT_FOR_AUTOFILL_NO);
        // Without this, the hint has the colour of disabled text.
        edit.setHintTextColor(getPlaceholderTextColor());
        // Add this before we disable the label. The border never has a gap for the label otherwise.
        addView(edit, new LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT));
        setFieldLabel("");
    }

    /** Set the name of the field, or "" for none. */
    void setFieldLabel(String label) {
        setHintEnabled(!label.isEmpty());
        setHint(label);
        setFieldHint(hint);
    }

    /** Set the text to show while the field is empty. If there is a label, we only show it with the focus. */
    void setFieldHint(String hint) {
        this.hint = hint;
        setPlaceholderText(isHintEnabled() ? hint : null);
        edit.setHint(isHintEnabled() ? null : hint);
    }

    /** Set the kind of text and keep the font. Android changes it for passwords. */
    void setInputType(int type) {
        Typeface font = edit.getTypeface();
        edit.setInputType(type);
        edit.setTypeface(font);
    }

    /** Set the radius of the border. 0 means the default radius. */
    void setRadius(float radius) {
        float corner = radius > 0 ? Math.min(radius, HatterTheme.dp(getContext(), MAX_RADIUS)) : ownRadius;
        setBoxCornerRadii(corner, corner, corner, corner);
    }

    /** Set the colour inside the border. We ignore the other one because the border shows the focus. */
    @Override
    public void setOwnColours(Integer background, Integer border) {
        setBoxBackgroundColor(background == null ? Color.TRANSPARENT : background);
    }
}
