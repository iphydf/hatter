package me.jappie.hatter;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Outline;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.text.Editable;
import android.text.InputType;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewOutlineProvider;
import android.view.ViewParent;
import android.view.ViewTreeObserver;
import android.view.inputmethod.InputMethodManager;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.CompoundButton;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import com.google.android.material.materialswitch.MaterialSwitch;
import java.util.Arrays;
import java.util.Locale;
import java.util.function.Consumer;

import static java.nio.charset.StandardCharsets.UTF_8;
import static me.jappie.hatter.UIBridge.*;

/**
 * A view from Haskell with all properties that the view itself doesn't keep.
 * The tag of the view is this node.
 */
final class HatterNode {
    /** A view that keeps the shape of Material and only takes colours from the app. */
    interface Shaped {
        /** Set the colours. If one is null, use the colour of the theme. */
        void setOwnColours(Integer background, Integer border);
    }

    private static final String TAG = "UIBridge";

    final int id;
    final View view;
    /** The view for texts, touches and the focus. Only a field has another one inside. */
    private final View inner;
    /** The key of the item, if this is the row of a lazy column. */
    long key;

    // We restore these when Haskell unsets a property.
    private final Drawable ownBackground;
    private ColorStateList ownTextColours;
    private float ownTextSize;
    private Typeface ownTypeface;

    // The colours are null if Haskell doesn't set them.
    private Integer background;
    private Integer border;
    private float radius;
    // The radii for GradientDrawable. It takes each one twice, clockwise from
    // the top left. They are 0 if all corners have the same radius.
    private final float[] corners = new float[8];

    // We keep each layout field at the index of its UI_PROP_*.
    // Set before a view has a parent, so applied in the kind of layout
    // parameters its parent takes once it has one. NaN for unset.
    private float[] layout;

    // True while Haskell changes a text or a switch. We only report changes by the user.
    private boolean quiet;
    // The callback for each UI_EVENT_*, or -1.
    private final int[] handlers = {-1, -1, -1, -1, -1};
    // This listens to all touches of the view if there is a handler for any of them.
    private HatterSwipe swipe;
    /** True if touches go through the view to the one below. */
    boolean passes;

    HatterNode(int id, View view) {
        this.id = id;
        this.view = view;
        inner = view instanceof HatterField ? ((HatterField) view).edit : view;
        view.setTag(this);
        ownBackground = view.getBackground();
        with(TextView.class, text -> {
            ownTextColours = text.getTextColors();
            ownTextSize = text.getTextSize();
            ownTypeface = text.getTypeface();
        });
        with(EditText.class, this::watchText);
        if (view instanceof HatterEdges.Scroller || view instanceof HorizontalScrollView) {
            HatterEdges.clip(view);
        }
    }

    /** Get the node of a view. Returns null if Haskell didn't make the view. */
    static HatterNode of(View view) {
        Object tag = view == null ? null : view.getTag();
        return tag instanceof HatterNode ? (HatterNode) tag : null;
    }

    /** Make a view, one of UI_NODE_*. */
    static View makeView(Context context, int type) {
        switch (type) {
            case UI_NODE_TEXT: return text(context);
            case UI_NODE_BUTTON: return new HatterButton(context);
            case UI_NODE_COLUMN: return line(context, LinearLayout.VERTICAL);
            case UI_NODE_ROW: return line(context, LinearLayout.HORIZONTAL);
            case UI_NODE_TEXT_INPUT: return new HatterField(context);
            case UI_NODE_SCROLL_VIEW: return around(line(context, LinearLayout.VERTICAL), new HatterScroll(context));
            case UI_NODE_IMAGE: return new HatterPicture(context);
            case UI_NODE_MAP_VIEW: return new Map(context);
            case UI_NODE_WEBVIEW:
                WebView web = new WebView(context);
                web.getSettings().setJavaScriptEnabled(true);
                return web;
            case UI_NODE_STACK: return new FrameLayout(context);
            case UI_NODE_HORIZONTAL_SCROLL_VIEW:
                return around(line(context, LinearLayout.HORIZONTAL), new HorizontalScrollView(context));
            case UI_NODE_LAZY_COLUMN: return new HatterList(context);
            case UI_NODE_SWITCH: return new MaterialSwitch(context);
            case UI_NODE_BADGE: return new HatterBadge(context);
            default: throw new IllegalArgumentException("Unknown node type: " + type);
        }
    }

    private static View text(Context context) {
        TextView text = new TextView(context);
        if (Build.VERSION.SDK_INT < 31) {
            // When Android 11 measures a text again, it adds the width of line breaks,
            // but not if the text can end in an ellipsis.
            text.setEllipsize(TextUtils.TruncateAt.END);
        }
        return text;
    }

    private static View line(Context context, int orientation) {
        HatterLinearLayout line = new HatterLinearLayout(context);
        line.setOrientation(orientation);
        return line;
    }

    /** Scroll views only take one child, so that has to hold all the others. */
    private static View around(View content, ViewGroup scroll) {
        scroll.addView(content);
        return scroll;
    }

    /** Get the view that holds the children. */
    private ViewGroup holder() {
        ViewGroup group = (ViewGroup) view;
        boolean scrolls = view instanceof ScrollView || view instanceof HorizontalScrollView;
        return scrolls ? (ViewGroup) group.getChildAt(0) : group;
    }

    void add(HatterNode child, int index) {
        holder().addView(child.view, index);
        child.applyLayout();
    }

    void remove(HatterNode child) {
        holder().removeView(child.view);
    }

    void destroy() {
        ViewParent parent = view.getParent();
        // Lists don't let anyone else remove a row.
        if (parent instanceof ViewGroup && !(parent instanceof HatterList)) {
            ((ViewGroup) parent).removeView(view);
        }
        with(HatterPicture.class, HatterPicture::forget);
    }

    /** Do something with the view if it's of this kind. The others don't have the property. */
    private <V extends View> void with(Class<V> kind, Consumer<V> change) {
        View match = kind.isInstance(view) ? view : inner;
        if (kind.isInstance(match)) {
            change.accept(kind.cast(match));
        }
    }

    /** Set a text property, one of UI_PROP_*. */
    void setText(int prop, String value) {
        switch (prop) {
            case UI_PROP_TEXT: with(TextView.class, text -> showText(text, value)); break;
            case UI_PROP_COLOR:
                with(TextView.class, text -> setTextColour(text, colour(value)));
                with(ImageView.class, image -> image.setImageTintList(ColorStateList.valueOf(colour(value))));
                break;
            case UI_PROP_HINT: with(HatterField.class, field -> field.setFieldHint(value)); break;
            case UI_PROP_BG_COLOR: background = colour(value); paint(); break;
            case UI_PROP_IMAGE_RESOURCE: with(HatterPicture.class, picture -> showResource(picture, value)); break;
            case UI_PROP_IMAGE_FILE: with(HatterPicture.class, picture -> picture.show(value)); break;
            case UI_PROP_WEBVIEW_URL: with(WebView.class, web -> web.loadUrl(value)); break;
            case UI_PROP_IMAGE_STREAM: with(HatterPicture.class, picture -> HatterCallVideo.attach(value, picture)); break;
            case UI_PROP_LABEL: inner.setContentDescription(value); break;
            case UI_PROP_BORDER_COLOR: border = colour(value); paint(); break;
            case UI_PROP_FIELD_LABEL: with(HatterField.class, field -> field.setFieldLabel(value)); break;
            default: Log.i(TAG, "Unknown text property: " + prop);
        }
    }

    /** Set a number property, one of UI_PROP_*. */
    void setNumber(int prop, double value) {
        int whole = (int) value;
        switch (prop) {
            case UI_PROP_FONT_SIZE: with(TextView.class, text -> setTextSize(text, (float) value)); break;
            case UI_PROP_PADDING: view.setPadding(whole, whole, whole, whole); break;
            case UI_PROP_INPUT_TYPE: with(HatterField.class, field -> field.setInputType(inputType(whole))); break;
            case UI_PROP_GRAVITY: setGravity(whole); break;
            case UI_PROP_SCALE_TYPE: with(ImageView.class, image -> image.setScaleType(scaleType(whole))); break;
            case UI_PROP_MAP_LAT:
            case UI_PROP_MAP_LON:
            case UI_PROP_MAP_ZOOM: with(Map.class, map -> map.show(prop, value)); break;
            case UI_PROP_MAP_SHOW_USER_LOC: break; // The placeholder has no location to show.
            case UI_PROP_TRANSLATE_X: view.setTranslationX((float) value); break;
            case UI_PROP_TRANSLATE_Y: view.setTranslationY((float) value); break;
            case UI_PROP_AUTO_FOCUS: focus(); break;
            case UI_PROP_TOUCH_PASSTHROUGH: letThrough(whole == 1); break;
            case UI_PROP_WIDTH:
            case UI_PROP_HEIGHT:
            case UI_PROP_WEIGHT:
            case UI_PROP_ALIGN_SELF:
            case UI_PROP_MARGIN:
            case UI_PROP_MAX_WIDTH: setLayoutField(prop, (float) value); break;
            case UI_PROP_CORNER_RADIUS: setRadius((float) value); break;
            case UI_PROP_KEEP_AT_END: if (whole == 1) with(HatterList.class, HatterList::keepAtEnd); break;
            case UI_PROP_MAX_LINES: with(TextView.class, text -> setMaxLines(text, whole)); break;
            case UI_PROP_ITEM_COUNT: with(HatterList.class, list -> list.setItemCount(whole)); break;
            case UI_PROP_SCROLL_TO_END: with(HatterList.class, HatterList::scrollToEnd); break;
            case UI_PROP_FONT_STYLE: with(TextView.class, text -> text.setTypeface(typeface(whole))); break;
            case UI_PROP_PADDING_Y: view.setPadding(view.getPaddingLeft(), whole, view.getPaddingRight(), whole); break;
            case UI_PROP_CORNER_TOP_LEFT:
            case UI_PROP_CORNER_TOP_RIGHT:
            case UI_PROP_CORNER_BOTTOM_RIGHT:
            case UI_PROP_CORNER_BOTTOM_LEFT: setCorner(prop - UI_PROP_CORNER_TOP_LEFT, (float) value); break;
            case UI_PROP_CHECKED: with(CompoundButton.class, toggle -> setChecked(toggle, whole != 0)); break;
            case UI_PROP_EMPHASIS: with(HatterButton.class, button -> button.setEmphasis(whole)); break;
            case UI_PROP_COUNT: with(HatterBadge.class, badge -> badge.setCount(whole)); break;
            case UI_PROP_QUIET: with(HatterBadge.class, badge -> badge.setQuiet(whole != 0)); break;
            case UI_PROP_ENABLED: with(HatterButton.class, button -> button.setUsable(whole != 0)); break;
            case UI_PROP_SCROLL_TO_ITEM: with(HatterList.class, list -> list.scrollToItem(whole)); break;
            case UI_PROP_COVERED:
                view.setImportantForAccessibility(whole != 0 ? View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                        : View.IMPORTANT_FOR_ACCESSIBILITY_AUTO);
                break;
            case UI_PROP_HIDDEN: setHidden(whole != 0); break;
            default: Log.i(TAG, "Unknown number property: " + prop);
        }
    }

    /** Hide or show the view. An invisible field would keep the keyboard open, so we close it. */
    private void setHidden(boolean hidden) {
        if (hidden && view.hasFocus()) {
            view.getContext().getSystemService(InputMethodManager.class)
                .hideSoftInputFromWindow(view.getWindowToken(), 0);
        }
        view.setVisibility(hidden ? View.INVISIBLE : View.VISIBLE);
    }

    private void letThrough(boolean touches) {
        passes = touches;
        inner.setClickable(!touches);
        inner.setFocusable(!touches);
    }

    void setImageData(byte[] data) {
        with(HatterPicture.class, picture -> picture.show(data));
    }

    /** Set the callback for an event, one of UI_EVENT_*. */
    void setHandler(int event, int callback) {
        handlers[event] = callback;
        switch (event) {
            case UI_EVENT_CLICK:
                if (view instanceof WebView) {
                    ((WebView) view).setWebViewClient(new WebViewClient() {
                        @Override
                        public void onPageFinished(WebView web, String url) {
                            click(callback);
                        }
                    });
                } else if (view instanceof CompoundButton) {
                    watchSwitch((CompoundButton) view, callback);
                } else {
                    takeTouches();
                    if (!(view instanceof HatterButton)) {
                        view.setForeground(view.getContext().getDrawable(
                            HatterTheme.resolve(view.getContext(), android.R.attr.selectableItemBackground)));
                    }
                }
                break;
            // Only fields use this because our map never moves.
            case UI_EVENT_TEXT_CHANGE: break;
            case UI_EVENT_LONG_PRESS:
            case UI_EVENT_SWIPE: takeTouches(); break;
            case UI_EVENT_SCROLLED: with(HatterList.class, list -> list.watch(callback)); break;
            default: Log.i(TAG, "Unknown event: " + event);
        }
    }

    /**
     * Listen to all touches that have a handler here or in a node around this one. Android only
     * sends them to the innermost view.
     */
    void takeTouches() {
        if (closest(UI_EVENT_CLICK) != null) {
            inner.setOnClickListener(clicked -> send(UI_EVENT_CLICK));
        }
        if (closest(UI_EVENT_LONG_PRESS) != null) {
            inner.setOnLongClickListener(held -> send(UI_EVENT_LONG_PRESS));
        }
        if (swipe == null) {
            swipe = new HatterSwipe(this);
            inner.setOnTouchListener(swipe);
        }
    }

    /** Call the closest handler for an event and return whether we found one. */
    boolean send(int event) {
        HatterNode node = closest(event);
        if (node == null) {
            return false;
        }
        if (event == UI_EVENT_CLICK) {
            click(node.handlers[event]);
        } else {
            HatterViews.onEvent(node.handlers[event]);
        }
        return true;
    }

    /** Get this node or the closest one around it that handles an event. May return null. */
    HatterNode closest(int event) {
        HatterNode node = this;
        ViewParent parent = view.getParent();
        while (node == null || node.handlers[event] < 0) {
            if (!(parent instanceof View)) {
                return null;
            }
            node = of((View) parent);
            parent = parent.getParent();
        }
        return node;
    }

    private static void click(int callback) {
        Log.i(TAG, "Click dispatched: callbackId=" + callback);
        HatterViews.onEvent(callback);
    }

    /** Change a view without telling Haskell. */
    private void quietly(Runnable change) {
        quiet = true;
        try {
            change.run();
        } finally {
            quiet = false;
        }
    }

    private void watchText(EditText field) {
        field.addTextChangedListener(new TextWatcher() {
            @Override
            public void beforeTextChanged(CharSequence text, int start, int count, int after) {}

            @Override
            public void onTextChanged(CharSequence text, int start, int before, int count) {}

            @Override
            public void afterTextChanged(Editable text) {
                int callback = handlers[UI_EVENT_TEXT_CHANGE];
                if (!quiet && callback >= 0) {
                    Log.i(TAG, "Text change dispatched: callbackId=" + callback);
                    HatterViews.onTextChange(callback, text.toString().getBytes(UTF_8));
                }
            }
        });
    }

    /**
     * Set the text unless it is the same. Setting it resets the input connection
     * of a field and hides the keyboard. We need this because Haskell also sets
     * the text that the user just typed.
     */
    private void showText(TextView view, String text) {
        if (!TextUtils.equals(view.getText(), text)) {
            // The label only moves slowly if the user does something.
            with(HatterField.class, field -> field.setHintAnimationEnabled(false));
            quietly(() -> view.setText(text));
            with(HatterField.class, field -> field.setHintAnimationEnabled(true));
        }
    }

    private void setChecked(CompoundButton toggle, boolean on) {
        quietly(() -> toggle.setChecked(on));
    }

    /**
     * Tells the app when the user flips a switch, by a tap or a drag. We undo the flip, because
     * only the app moves switches.
     */
    private void watchSwitch(CompoundButton toggle, int callback) {
        toggle.setOnCheckedChangeListener((button, on) -> {
            if (!quiet) {
                setChecked(button, !on);
                click(callback);
            }
        });
    }

    /** Parse a colour. Returns null if the string is empty. */
    private static Integer colour(String hex) {
        return hex.isEmpty() ? null : (Integer) Color.parseColor(hex);
    }

    private void setTextColour(TextView text, Integer colour) {
        if (text instanceof HatterButton) {
            ((HatterButton) text).setLabelColour(colour);
        } else {
            text.setTextColor(colour == null ? ownTextColours : ColorStateList.valueOf(colour));
        }
    }

    /** Set the size of a text. NaN brings back its own size and font. */
    private void setTextSize(TextView text, float size) {
        if (Float.isNaN(size)) {
            text.setTextSize(TypedValue.COMPLEX_UNIT_PX, ownTextSize);
            text.setTypeface(ownTypeface);
        } else {
            text.setTextSize(size);
        }
    }

    /** Get the font for a sum of UI_STYLE_*. */
    private static Typeface typeface(int style) {
        return Typeface.create(
            (style & UI_STYLE_MONOSPACE) != 0 ? Typeface.MONOSPACE
                : (style & UI_STYLE_MEDIUM) != 0 ? Typeface.create("sans-serif-medium", Typeface.NORMAL)
                : Typeface.DEFAULT,
            ((style & UI_STYLE_BOLD) != 0 ? Typeface.BOLD : 0)
                | ((style & UI_STYLE_ITALIC) != 0 ? Typeface.ITALIC : 0));
    }

    /**
     * Show at most this many lines of a view's text, ending in an ellipsis
     * where it is cut, unless it is being edited.
     */
    private static void setMaxLines(TextView text, int lines) {
        text.setMaxLines(lines);
        if (!(text instanceof EditText)) {
            text.setEllipsize(TextUtils.TruncateAt.END);
        }
    }

    /** Get the kind of text for one of UI_INPUT_*. */
    private static int inputType(int type) {
        switch (type) {
            case UI_INPUT_NUMBER: return InputType.TYPE_CLASS_NUMBER | InputType.TYPE_NUMBER_FLAG_DECIMAL;
            case UI_INPUT_MULTILINE:
                return InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                    | InputType.TYPE_TEXT_FLAG_MULTI_LINE;
            case UI_INPUT_PASSWORD: return InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD;
            case UI_INPUT_ADDRESS: return InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI;
            default: return InputType.TYPE_CLASS_TEXT;
        }
    }

    /** Align a text or the children of a column or row. The value is one of UI_ALIGN_*. */
    private void setGravity(int align) {
        int gravity = align == UI_ALIGN_CENTER ? Gravity.CENTER_HORIZONTAL
            : align == UI_ALIGN_END ? Gravity.END : Gravity.START;
        with(HatterLinearLayout.class, line -> line.setGravity(gravity));
        with(TextView.class, text -> text.setGravity(gravity));
    }

    /**
     * Focus the view and show the keyboard. We wait for that until the view is in the window and the
     * window has the focus. A closing menu or dialog keeps the focus for a moment.
     */
    private void focus() {
        inner.post(() -> {
            if (!inner.requestFocus()) {
                return;
            }
            if (inner.hasWindowFocus()) {
                showKeyboard();
                return;
            }
            inner.getViewTreeObserver().addOnWindowFocusChangeListener(
                new ViewTreeObserver.OnWindowFocusChangeListener() {
                    @Override
                    public void onWindowFocusChanged(boolean focused) {
                        if (focused) {
                            inner.getViewTreeObserver().removeOnWindowFocusChangeListener(this);
                            // Call the InputMethodManager later. It doesn't know of the focus yet.
                            inner.post(HatterNode.this::showKeyboard);
                        }
                    }
                });
        });
    }

    private void showKeyboard() {
        inner.getContext().getSystemService(InputMethodManager.class)
            .showSoftInput(inner, InputMethodManager.SHOW_IMPLICIT);
    }

    private static ImageView.ScaleType scaleType(int type) {
        return type == UI_SCALE_FILL ? ImageView.ScaleType.CENTER_CROP
            : type == UI_SCALE_NONE ? ImageView.ScaleType.CENTER : ImageView.ScaleType.FIT_CENTER;
    }

    private static void showResource(HatterPicture picture, String name) {
        Context context = picture.getContext();
        int resource = context.getResources().getIdentifier(name, "drawable", context.getPackageName());
        if (resource == 0) {
            Log.e(TAG, "Resource not found: " + name);
        }
        picture.forget();
        picture.setImageResource(resource);
    }

    /** Round all corners of the view, clipping its background and content. */
    private void setRadius(float radius) {
        if (view instanceof HatterField) {
            ((HatterField) view).setRadius(radius);
            return;
        }
        this.radius = radius;
        view.setOutlineProvider(radius <= 0 ? ViewOutlineProvider.BACKGROUND : new ViewOutlineProvider() {
            @Override
            public void getOutline(View view, Outline outline) {
                outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), radius);
            }
        });
        view.setClipToOutline(radius > 0);
        paint();
    }

    /** Round one corner of the background, clockwise from the top left, or square it again with NaN. */
    private void setCorner(int corner, float radius) {
        corners[2 * corner] = corners[2 * corner + 1] = Float.isNaN(radius) ? 0 : radius;
        paint();
    }

    /** Draw the background, the border and the corners that Haskell set. */
    private void paint() {
        boolean square = Arrays.equals(corners, new float[corners.length]);
        if (view instanceof Shaped) {
            ((Shaped) view).setOwnColours(background, border);
        } else if (background == null && border == null) {
            view.setBackground(ownBackground);
        } else if (border == null && square) {
            view.setBackgroundColor(background);
        } else {
            GradientDrawable shape = new GradientDrawable();
            shape.setColor(background == null ? Color.TRANSPARENT : background);
            if (square) {
                shape.setCornerRadius(radius);
            } else {
                shape.setCornerRadii(corners);
            }
            if (border != null) {
                shape.setStroke(HatterTheme.dp(view.getContext(), 1), border);
            }
            view.setBackground(shape);
        }
    }

    /** Get the background colour. Returns null if Haskell didn't set one, and for views with their own shape. */
    Integer fill() {
        return view instanceof Shaped ? null : background;
    }

    /** Whether both corners at an edge are square. The edges go clockwise from the top. */
    boolean isSquare(int edge) {
        return radius <= 0 && corners[2 * edge] <= 0 && corners[2 * ((edge + 1) % 4)] <= 0;
    }

    /**
     * Set one layout field of a view, one of UI_PROP_*. Widths and heights are pixels.
     */
    private void setLayoutField(int prop, float value) {
        if (layout == null) {
            layout = new float[UI_PROP_MAX_WIDTH + 1];
            Arrays.fill(layout, Float.NaN);
        }
        layout[prop] = value;
        if (prop == UI_PROP_MAX_WIDTH) {
            // We need this if the parent isn't a HatterLinearLayout.
            with(TextView.class, text -> text.setMaxWidth((int) value));
        }
        applyLayout();
    }

    /** Get the maximum width of a view in pixels. */
    static int maxWidth(View view) {
        HatterNode node = of(view);
        return node == null || node.layout == null || Float.isNaN(node.layout[UI_PROP_MAX_WIDTH])
            ? UI_LIMIT_NONE : (int) node.layout[UI_PROP_MAX_WIDTH];
    }

    /** Apply a view's layout fields over its parent's defaults. */
    private void applyLayout() {
        if (layout == null || !(view.getParent() instanceof ViewGroup)) {
            return;
        }
        ViewGroup parent = (ViewGroup) view.getParent();
        boolean linear = parent instanceof LinearLayout;
        boolean column = linear
            && ((LinearLayout) parent).getOrientation() == LinearLayout.VERTICAL;
        // The defaults the parent gives a child added without parameters.
        int width = linear && !column ? ViewGroup.LayoutParams.WRAP_CONTENT
                                      : ViewGroup.LayoutParams.MATCH_PARENT;
        int height = linear ? ViewGroup.LayoutParams.WRAP_CONTENT
                            : ViewGroup.LayoutParams.MATCH_PARENT;
        int gravity = -1;
        if (!Float.isNaN(layout[UI_PROP_ALIGN_SELF])) {
            int align = (int) layout[UI_PROP_ALIGN_SELF];
            if (align == UI_ALIGN_STRETCH) {
                // Stretch: fill across the axis, or all of a Stack.
                if (column || !linear) width = ViewGroup.LayoutParams.MATCH_PARENT;
                if (!column) height = ViewGroup.LayoutParams.MATCH_PARENT;
            } else if (column) {
                width = ViewGroup.LayoutParams.WRAP_CONTENT;
                gravity = align == UI_ALIGN_START ? Gravity.START
                        : align == UI_ALIGN_CENTER ? Gravity.CENTER_HORIZONTAL : Gravity.END;
            } else if (linear) {
                gravity = align == UI_ALIGN_START ? Gravity.TOP
                        : align == UI_ALIGN_CENTER ? Gravity.CENTER_VERTICAL : Gravity.BOTTOM;
            } else {
                width = ViewGroup.LayoutParams.WRAP_CONTENT;
                height = ViewGroup.LayoutParams.WRAP_CONTENT;
                gravity = align == UI_ALIGN_START ? Gravity.TOP | Gravity.START
                        : align == UI_ALIGN_CENTER ? Gravity.CENTER : Gravity.BOTTOM | Gravity.END;
            }
        }
        if (!Float.isNaN(layout[UI_PROP_WIDTH])) width = (int) layout[UI_PROP_WIDTH];
        if (!Float.isNaN(layout[UI_PROP_HEIGHT])) height = (int) layout[UI_PROP_HEIGHT];
        ViewGroup.MarginLayoutParams params;
        if (linear) {
            LinearLayout.LayoutParams linearParams = new LinearLayout.LayoutParams(width, height);
            linearParams.gravity = gravity;
            if (!Float.isNaN(layout[UI_PROP_WEIGHT])) {
                linearParams.weight = layout[UI_PROP_WEIGHT];
                // LinearLayout adds the share to the size, so we set that to 0.
                if (column) linearParams.height = 0;
                else linearParams.width = 0;
            }
            params = linearParams;
        } else if (parent instanceof FrameLayout) {
            params = new FrameLayout.LayoutParams(width, height, gravity);
        } else {
            return;
        }
        if (!Float.isNaN(layout[UI_PROP_MARGIN])) {
            int margin = (int) layout[UI_PROP_MARGIN];
            params.setMargins(margin, margin, margin, margin);
        }
        view.setLayoutParams(params);
    }

    /** A placeholder with the coordinates of the map. */
    private static final class Map extends FrameLayout {
        private final TextView label;
        // Latitude, longitude and zoom.
        private final double[] place = new double[3];

        Map(Context context) {
            super(context);
            label = new TextView(context);
            addView(label);
        }

        void show(int prop, double value) {
            place[prop - UI_PROP_MAP_LAT] = value;
            label.setText(String.format(Locale.ROOT, "Map placeholder (%.4f, %.4f) z%.1f",
                place[0], place[1], place[2]));
        }
    }
}
