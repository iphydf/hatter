#ifndef UI_BRIDGE_H
#define UI_BRIDGE_H

#include <stdint.h>

/* Node types */
#define UI_NODE_TEXT       0
#define UI_NODE_BUTTON     1
#define UI_NODE_COLUMN     2
#define UI_NODE_ROW        3
#define UI_NODE_TEXT_INPUT  4
#define UI_NODE_SCROLL_VIEW 5
#define UI_NODE_IMAGE       6
#define UI_NODE_MAP_VIEW    7
#define UI_NODE_WEBVIEW     8
#define UI_NODE_STACK       9
#define UI_NODE_HORIZONTAL_SCROLL_VIEW 10
#define UI_NODE_LAZY_COLUMN 11
/* An on/off switch: UI_PROP_CHECKED, and UI_EVENT_CLICK as the user flips it.
 * Platforms report flips without applying them. */
#define UI_NODE_SWITCH      12
/* A badge: UI_PROP_COUNT and UI_PROP_QUIET. */
#define UI_NODE_BADGE       13

/* Property IDs for string properties */
#define UI_PROP_TEXT            0
/* A text's colour, or "" for the one it was made with. */
#define UI_PROP_COLOR           1
#define UI_PROP_HINT            2
/* A background colour, or "" to clear it. */
#define UI_PROP_BG_COLOR        3
#define UI_PROP_IMAGE_RESOURCE  4
#define UI_PROP_IMAGE_FILE      5
#define UI_PROP_WEBVIEW_URL     6
#define UI_PROP_IMAGE_STREAM    7
/* What screen readers say for a node. */
#define UI_PROP_LABEL           8
/* Colour of a thin line around the background, or "" for none. */
#define UI_PROP_BORDER_COLOR    9
/* Name of a text field. Empty means no name. */
#define UI_PROP_FIELD_LABEL     10

/* Property IDs for numeric properties */
/* A text's size, or NaN for the font it was made with. */
#define UI_PROP_FONT_SIZE   0
#define UI_PROP_PADDING     1
#define UI_PROP_INPUT_TYPE  2
#define UI_PROP_GRAVITY     3
#define UI_PROP_SCALE_TYPE          4
#define UI_PROP_MAP_LAT             5
#define UI_PROP_MAP_LON             6
#define UI_PROP_MAP_ZOOM            7
#define UI_PROP_MAP_SHOW_USER_LOC   8
#define UI_PROP_TRANSLATE_X         9
#define UI_PROP_TRANSLATE_Y         10
#define UI_PROP_AUTO_FOCUS          11
#define UI_PROP_TOUCH_PASSTHROUGH   12
#define UI_PROP_WIDTH               13
#define UI_PROP_HEIGHT              14
#define UI_PROP_WEIGHT              15
#define UI_PROP_ALIGN_SELF          16
#define UI_PROP_MARGIN              17
#define UI_PROP_MAX_WIDTH           18
#define UI_PROP_CORNER_RADIUS       19
#define UI_PROP_KEEP_AT_END         20
#define UI_PROP_MAX_LINES           21
/* A lazy column's number of items, which also has it show them again. */
#define UI_PROP_ITEM_COUNT          22
/* A ListView scrolls to its end when this changes. */
#define UI_PROP_SCROLL_TO_END       23
/* Font style of a text: UI_STYLE_*. */
#define UI_PROP_FONT_STYLE          24
/* Padding at the top and bottom, after UI_PROP_PADDING set all four. */
#define UI_PROP_PADDING_Y           25
/* A corner's radius of the background, clockwise from the top left; NaN
 * goes back to UI_PROP_CORNER_RADIUS. */
#define UI_PROP_CORNER_TOP_LEFT     26
#define UI_PROP_CORNER_TOP_RIGHT    27
#define UI_PROP_CORNER_BOTTOM_RIGHT 28
#define UI_PROP_CORNER_BOTTOM_LEFT  29
/* A switch is on (1) or off (0). */
#define UI_PROP_CHECKED             30
/* Emphasis of a button: UI_EMPHASIS_*. */
#define UI_PROP_EMPHASIS            31
/* The count in a badge. */
#define UI_PROP_COUNT               32
/* Draw a badge quietly (1) or not (0). */
#define UI_PROP_QUIET               33
/* Whether a button takes taps (1) or not (0). */
#define UI_PROP_ENABLED             34
/* Scroll a list to show the item at this index. */
#define UI_PROP_SCROLL_TO_ITEM      35
/* Hide a view from screen readers (1) or not (0). */
#define UI_PROP_COVERED             36
/* Hide a view (1) or show it (0). A hidden list keeps the scroll position. */
#define UI_PROP_HIDDEN              37

/* UI_PROP_INPUT_TYPE takes one of these. */
#define UI_INPUT_TEXT                 0
#define UI_INPUT_NUMBER               1
#define UI_INPUT_MULTILINE            2
#define UI_INPUT_PASSWORD             3
#define UI_INPUT_ADDRESS              4

/* UI_PROP_ALIGN_SELF takes one of these. UI_PROP_GRAVITY only takes the first
 * three. */
#define UI_ALIGN_START                0
#define UI_ALIGN_CENTER               1
#define UI_ALIGN_END                  2
#define UI_ALIGN_STRETCH              3

/* UI_PROP_SCALE_TYPE takes one of these. */
#define UI_SCALE_FIT                  0
#define UI_SCALE_FILL                 1
#define UI_SCALE_NONE                 2

/* UI_PROP_FONT_STYLE takes the sum of some of these. */
#define UI_STYLE_BOLD                 1
#define UI_STYLE_MONOSPACE            2
#define UI_STYLE_ITALIC               4
#define UI_STYLE_MEDIUM               8

/* UI_PROP_EMPHASIS takes one of these. */
#define UI_EMPHASIS_PRIMARY           0
#define UI_EMPHASIS_SECONDARY         1
#define UI_EMPHASIS_PLAIN             2
#define UI_EMPHASIS_DESTRUCTIVE       3

/* UI_PROP_MAX_WIDTH and UI_PROP_MAX_LINES take this for no limit. */
#define UI_LIMIT_NONE                 2147483647

/* Indices of the colours systemColors fills. */
#define UI_COLOR_ACCENT               0
#define UI_COLOR_TEXT_ON_ACCENT       1
#define UI_COLOR_ACCENT_SOFT          2
#define UI_COLOR_TEXT_ON_ACCENT_SOFT  3
#define UI_COLOR_BACKGROUND           4
#define UI_COLOR_SURFACE              5
#define UI_COLOR_TEXT                 6
#define UI_COLOR_SECONDARY_TEXT       7
#define UI_COLOR_SEPARATOR            8
#define UI_COLOR_ERROR                9
#define UI_COLOR_COUNT                10

/* Indices into the sizes systemFonts fills. */
#define UI_FONT_TITLE                 0
#define UI_FONT_HEADING               1
#define UI_FONT_BODY                  2
#define UI_FONT_SECONDARY             3
#define UI_FONT_LABEL                 4
#define UI_FONT_CAPTION               5
#define UI_FONT_COUNT                 6

/* Event types */
#define UI_EVENT_CLICK       0
#define UI_EVENT_TEXT_CHANGE  1
#define UI_EVENT_LONG_PRESS   2
/* Position of a list: UI_LIST_*. This goes to haskellOnUIScroll. */
#define UI_EVENT_SCROLLED     3
/* The user swiped a node to the right. */
#define UI_EVENT_SWIPE        4

/* UI_EVENT_SCROLLED sends one of these. */
#define UI_LIST_START         0
#define UI_LIST_MIDDLE        1
#define UI_LIST_END           2
#define UI_LIST_BOTH          3

/* We don't show pictures with more pixels, because decoding takes too long and
 * needs too much memory. Anyone can send us a picture. */
#define UI_PICTURE_MAX_PIXELS 67108864

/*
 * Function pointer table filled by the platform (Android/iOS).
 * Haskell calls through these pointers via ui_* wrappers.
 * When NULL (desktop), stubs log to stderr and return dummy IDs.
 */
typedef struct UIBridgeCallbacks {
    int32_t (*createNode)(int32_t nodeType);
    void    (*setStrProp)(int32_t nodeId, int32_t propId, const char *value);
    void    (*setNumProp)(int32_t nodeId, int32_t propId, double value);
    void    (*setImageData)(int32_t nodeId, const uint8_t *data, int32_t length);
    void    (*setHandler)(int32_t nodeId, int32_t eventType, int32_t callbackId);
    /* Insert a child at this index. 0 is before all others. */
    void    (*addChild)(int32_t parentId, int32_t childId, int32_t index);
    void    (*removeChild)(int32_t parentId, int32_t childId);
    void    (*destroyNode)(int32_t nodeId);
    void    (*setRoot)(int32_t nodeId);
    void    (*clear)(void);
    /* Optional: whether the platform shows dark colours. */
    int32_t (*darkMode)(void);
    /* Optional: put text on the clipboard, and tell the user so where the
       system doesn't, as Android does from 13 on. */
    void    (*copyText)(const char *text);
    /* Optional: let the user pick a file of a MIME type, reported to the
       app once the platform copied it where the app can read it. The app
       gets the purpose back with the file. */
    void    (*pickFile)(const char *purpose, const char *mimeType);
    /* Optional: open a file of the app in another app, which sees this name.
       The path and the name are in UTF-8. */
    void    (*openFile)(const char *path, const char *name);
    /* Optional: whether the user wants times on a 24-hour clock. */
    int32_t (*clock24)(void);
    /* Optional: open a web or mail address, in UTF-8, in another app. */
    void    (*openUri)(const char *uri);
    /* Optional: as pickFile, letting the user pick several. */
    void    (*pickFiles)(const char *purpose, const char *mimeType);
    /* Optional: take a picture with the platform's camera app, reported
       as a picked file. */
    void    (*capturePicture)(const char *purpose);
    /* Optional: let the user pick a picture, cut to a square PNG of the
       first of the sides with at most limit bytes, reported to the app. */
    void    (*pickPicture)(const int32_t *sides, int32_t count, int32_t limit);
    /* Optional: let the user save a copy of one of the app's files where
       they choose, under a suggested name, all in UTF-8. */
    void    (*saveFile)(const char *path, const char *name, const char *mimeType);
    /* Optional: the width and height a picture file shows at, the way its
       camera turned it, or 0 if it isn't one. */
    int32_t (*imageSize)(const char *path, int32_t *width, int32_t *height);
    /* Optional: fill UI_COLOR_COUNT ARGB colours from the system theme.
       Returns 0 if there is none. */
    int32_t (*systemColors)(uint32_t *colors);
    /* Optional: fill UI_FONT_COUNT text sizes from the system theme, in
       the units of a font's size. Returns 0 if there is none. */
    int32_t (*systemFonts)(double *sizes);
} UIBridgeCallbacks;

/* Register platform callbacks. Ownership is NOT transferred. */
void ui_register_callbacks(UIBridgeCallbacks *callbacks);

/* Check if someone asked for a log of each change to a view before the app
 * started. On Android, "adb shell setprop log.tag.UIBridge D" does that. The other
 * platforms look for HATTER_LOG_CHANGES in the environment. */
int32_t ui_logs_changes(void);

/* Check if texts may go into this log. Android keeps the log and texts can be
 * messages. We only log their length there. */
int32_t ui_logs_texts(void);

/* Platform-agnostic wrappers (delegate to callbacks or desktop stubs) */
int32_t ui_create_node(int32_t nodeType);
void    ui_set_str_prop(int32_t nodeId, int32_t propId, const char *value);
void    ui_set_num_prop(int32_t nodeId, int32_t propId, double value);
void    ui_set_image_data(int32_t nodeId, const uint8_t *data, int32_t length);
void    ui_set_handler(int32_t nodeId, int32_t eventType, int32_t callbackId);
void    ui_add_child(int32_t parentId, int32_t childId, int32_t index);
void    ui_remove_child(int32_t parentId, int32_t childId);
void    ui_destroy_node(int32_t nodeId);
void    ui_set_root(int32_t nodeId);
void    ui_clear(void);
int32_t ui_dark_mode(void);
int32_t ui_clock24(void);
void    ui_copy_text(const char *text);
void    ui_pick_file(const char *purpose, const char *mimeType);
void    ui_open_file(const char *path, const char *name);
void    ui_open_uri(const char *uri);
void    ui_pick_files(const char *purpose, const char *mimeType);
void    ui_capture_picture(const char *purpose);
void    ui_pick_picture(const int32_t *sides, int32_t count, int32_t limit);
void    ui_save_file(const char *path, const char *name, const char *mimeType);
int32_t ui_image_size(const char *path, int32_t *width, int32_t *height);
int32_t ui_system_colors(uint32_t *colors);
int32_t ui_system_fonts(double *sizes);

#endif /* UI_BRIDGE_H */
