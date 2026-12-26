package me.jappie.hatter;

import android.content.Context;
import android.content.res.Configuration;
import android.content.res.TypedArray;
import android.text.format.DateFormat;
import android.util.TypedValue;
import com.google.android.material.R;
import com.google.android.material.color.MaterialColors;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;

/** The theme of the activity. Our views and native code get colours and sizes from it. */
final class HatterTheme {
    // Theme attributes for each UI_COLOR_* colour, in order.
    private static final int[] COLOUR_ROLES = {
        R.attr.colorPrimary,
        R.attr.colorOnPrimary,
        R.attr.colorPrimaryContainer,
        R.attr.colorOnPrimaryContainer,
        R.attr.colorSurface,
        R.attr.colorSurfaceContainer,
        R.attr.colorOnSurface,
        R.attr.colorOnSurfaceVariant,
        R.attr.colorOutlineVariant,
        R.attr.colorError,
    };

    // Text appearances for each UI_FONT_* size, in order.
    private static final int[] TEXT_ROLES = {
        R.attr.textAppearanceTitleLarge,
        R.attr.textAppearanceTitleMedium,
        R.attr.textAppearanceBodyLarge,
        R.attr.textAppearanceBodyMedium,
        R.attr.textAppearanceLabelLarge,
        R.attr.textAppearanceBodySmall,
    };

    private HatterTheme() {}

    static int colour(Context context, int attribute) {
        return MaterialColors.getColor(context, attribute, context.getClass().getName());
    }

    /** Get the resource that a theme attribute stands for. */
    static int resolve(Context context, int attribute) {
        TypedValue value = new TypedValue();
        context.getTheme().resolveAttribute(attribute, value, true);
        return value.resourceId;
    }

    static int dp(Context context, int size) {
        return Math.round(size * context.getResources().getDisplayMetrics().density);
    }

    /** Whether the theme shows dark colours. Called from native code. */
    static boolean isNight() {
        HatterActivity activity = HatterActivity.current();
        return activity != null && (activity.getResources().getConfiguration().uiMode
            & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
    }

    /** Whether the user wants times on a 24-hour clock. Called from native code. */
    static boolean is24HourClock(Context context) {
        return DateFormat.is24HourFormat(context);
    }

    /** Get the colours of the theme as ARGB, or null without an activity. Called from native code. */
    static byte[] colours() {
        HatterActivity activity = HatterActivity.current();
        if (activity == null) {
            return null;
        }
        ByteBuffer colours = ByteBuffer.allocate(4 * COLOUR_ROLES.length).order(ByteOrder.nativeOrder());
        for (int role : COLOUR_ROLES) {
            colours.putInt(colour(activity, role));
        }
        return colours.array();
    }

    /**
     * Get the text sizes of the theme in sp, which the font scale applies
     * to later. Returns null without an activity. Called from native code.
     */
    static byte[] textSizes() {
        HatterActivity activity = HatterActivity.current();
        if (activity == null) {
            return null;
        }
        ByteBuffer sizes = ByteBuffer.allocate(8 * TEXT_ROLES.length).order(ByteOrder.nativeOrder());
        TypedValue size = new TypedValue();
        for (int role : TEXT_ROLES) {
            TypedArray appearance = activity.obtainStyledAttributes(
                resolve(activity, role), new int[] {android.R.attr.textSize});
            appearance.getValue(0, size);
            appearance.recycle();
            sizes.putDouble(TypedValue.complexToFloat(size.data));
        }
        return sizes.array();
    }
}
