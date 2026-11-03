# System Colours, Text Roles and Button Emphasis

## Problem

Apps style standard controls themselves: they pick colours, corner radii
and font sizes, so the platform design can't help. On Android, a "Pause"
button took the colour of the message bubble around it and vanished. Labels
also keep fixed colours when the system colours change, which on Android 12
and later happens with every new wallpaper.

## Principle

The API says what a part of the UI is and how much it matters. Each target
draws that part with the native components and design. Apps choose colours
and sizes only for content of their own, such as chat bubbles or avatars,
and even then take them from the system style where possible.

Android and the desktop share one design system already: Android uses
Material Components, and the desktop runs Qt Quick Controls in their Material
style. iOS will map the same meanings to UIKit.

## API

### The platform's style

Apps ask for the style while rendering, like `isDarkMode`, and Hatter
renders again when the style changes: dark mode, new system colours, a new
font size. The answer is plain values, so `Color` and `FontConfig` stay as
they are, animations can still interpolate colours, and apps can derive
shades of their own.

```haskell
-- | The platform's colours and text styles now.
systemStyle :: IO SystemStyle

-- | Material 3's baseline, for light or dark mode: the fallback, and a
-- fixed style for tests.
baselineStyle :: Bool -> SystemStyle

data SystemStyle = SystemStyle
  { ssColors :: SystemColors
  , ssFonts  :: SystemFonts
  }

data SystemColors = SystemColors
  { scAccent           :: Color  -- ^ Main actions and what is chosen.
  , scTextOnAccent     :: Color
  , scAccentSoft       :: Color  -- ^ A quieter accent.
  , scTextOnAccentSoft :: Color
  , scBackground       :: Color  -- ^ Behind everything.
  , scSurface          :: Color  -- ^ Bars, cards, sheets.
  , scText             :: Color
  , scSecondaryText    :: Color  -- ^ Times, hints, supporting text.
  , scSeparator        :: Color
  , scError            :: Color
  }

data SystemFonts = SystemFonts
  { sfTitle     :: FontConfig  -- ^ A screen's title.
  , sfHeading   :: FontConfig  -- ^ A section's or a list item's headline.
  , sfBody      :: FontConfig
  , sfSecondary :: FontConfig  -- ^ Supporting text, such as times and statuses.
  , sfLabel     :: FontConfig  -- ^ Buttons and other controls.
  , sfCaption   :: FontConfig  -- ^ Small print.
  }
```

The names say what each is for, not what Material calls it: iOS, Qt and the
terminal have their own words, and "primary" would also clash with button
emphasis. We add roles only when an app needs them.

### Button emphasis

```haskell
data Emphasis = Primary | Secondary | Plain

-- A new ButtonConfig field. 'button' makes Secondary buttons.
bcEmphasis :: Emphasis
```

The main action on a screen is Primary. Ordinary buttons stay Secondary, so
code that doesn't choose keeps compiling and gets the calm look that the
platform guidelines ask for. An explicit `wsBackgroundColor` still tints a
button.

## C bridge

`include/UIBridge.h` gets an order for the roles and two optional
callbacks. Targets can add the callbacks one at a time:

```c
/* Colour roles, in SystemColors' order. */
#define UI_COLOR_ACCENT               0
/* ... */
#define UI_COLOR_COUNT                10

/* Text roles, in SystemFonts' order. */
#define UI_FONT_TITLE                 0
/* ... */
#define UI_FONT_COUNT                 6

/* A button's emphasis, one of UI_EMPHASIS_*. */
#define UI_PROP_EMPHASIS              31
#define UI_EMPHASIS_PRIMARY           0
#define UI_EMPHASIS_SECONDARY         1
#define UI_EMPHASIS_PLAIN             2

/* Optional: the platform's colours, ARGB, UI_COLOR_COUNT of them. Returns
   whether it filled them. */
int32_t (*systemColors)(uint32_t *colors);
/* Optional: the platform's text sizes, UI_FONT_COUNT of them, in the units
   FontConfig's size uses. Returns whether it filled them. */
int32_t (*systemFonts)(double *sizes);
```

Without the callbacks, `systemStyle` gives the Material 3 baseline colours
for light or dark mode and the Material 3 type scale. Hatter sets the
weights: headings and labels bold, the rest regular.

## Targets

| Role | Android | Desktop (Qt Material) | iOS, later |
|---|---|---|---|
| accent / text on it | `colorPrimary` / `colorOnPrimary` | `Material.accentColor` / `Material.primaryHighlightedTextColor` | `tintColor` / white |
| accent soft / text on it | `colorPrimaryContainer` / `colorOnPrimaryContainer` | accent mixed into the background / `Material.foreground` | tint at low opacity / tint |
| background | `colorSurface` | `Material.backgroundColor` | `systemBackground` |
| surface | `colorSurfaceContainer` | `Material.dialogColor` | `secondarySystemBackground` |
| text / secondary text | `colorOnSurface` / `colorOnSurfaceVariant` | `Material.foreground` / `Material.secondaryTextColor` | `label` / `secondaryLabel` |
| separator / error | `colorOutlineVariant` / `colorError` | `Material.dividerColor` / Material 3's error colours | `separator` / `systemRed` |
| title, heading, body, secondary, label, caption | Title Large, Title Medium, Body Large, Body Medium, Label Large, Body Small | the baseline sizes | `title2`, `headline`, `body`, `subheadline`, `subheadline`, `caption1` |
| Primary, Secondary, Plain | filled, tonal, text button | `highlighted`, normal, `flat` | `.filled()`, `.tinted()`, `.plain()` |

### Android

The bridge calls two new methods of `HatterActivity`: `int[] systemColors()`
and `float[] systemFontSizes()`. The colours come from theme attributes
(`MaterialColors.getColor`), so from the wallpaper on Android 12 and later.
The sizes come in sp from the text appearances, read as `TypedValue`s, so the
user's font size applies once. Configuration changes recreate the activity,
which renders again, so apps see new values without more work.

`UI_PROP_EMPHASIS` colours a `MaterialButton` from the theme. Primary stays
filled. Secondary takes `colorSecondaryContainer` with
`colorOnSecondaryContainer` text. Plain gets a clear background with
`colorPrimary` text and no elevation.

Before Android 12, and where the user turns system colours off, the app
theme's colours apply. Apps that want their brand colours there set
`colorPrimary` and the other roles in the theme XML.

### Desktop

The host reads the attached Material properties from the window with
`QQmlProperty`, like `Material.foreground` today. `HatterButton.qml`
maps emphasis to `highlighted` and `flat`. Text sizes stay at the baseline.
The host renders again when the system switches between light and dark, and
when the window's palette brings a new accent.

### iOS, watchOS, terminal, browser

They use the fallback until their bridges (`UIBridgeIOS.m`,
`UIBridgeSetup.c`, `terminal_bridge.c`, `browser_bridge.c`) implement the
callbacks. The terminal draws emphasis as plain, bold and reverse text.

## Fallback values

| Role | Light | Dark |
|---|---|---|
| accent / text on it | `#6750A4` / `#FFFFFF` | `#D0BCFF` / `#381E72` |
| accent soft / text on it | `#EADDFF` / `#21005D` | `#4F378B` / `#EADDFF` |
| background / surface | `#FEF7FF` / `#F3EDF7` | `#141218` / `#211F26` |
| text / secondary text | `#1D1B20` / `#49454F` | `#E6E0E9` / `#CAC4D0` |
| separator / error | `#CAC4D0` / `#B3261E` | `#49454F` / `#F2B8B5` |

| Role | Size | Weight |
|---|---|---|
| title | 22 | regular |
| heading | 16 | bold |
| body | 16 | regular |
| secondary | 14 | regular |
| label | 14 | bold |
| caption | 12 | regular |

## Order of work

1. The Haskell API, the C bridge and the fallback. Tests check that the
   renderer sends emphasis on a change and that `systemStyle` falls back.
2. Android, and a demo page that shows every role and emphasis, checked on
   the emulator in light and dark mode.
3. The desktop.
4. Apps move to the roles (below).
5. Later: iOS, watchOS, the terminal and the browser.

Each of these is its own upstream pull request.

## Moving an app: hTox

The hTox palette already follows the Material 3 baseline, in blue, so the
fields map directly:

| hTox | Role |
|---|---|
| `pBackground` | `scBackground` |
| `pText` | `scText` |
| `pBar` | `scSurface` |
| `pMuted` | `scSecondaryText` |
| `pAccent` / `pOnAccent` | `scAccent` / `scTextOnAccent` |
| `pMine` | `scAccentSoft`, with `scTextOnAccentSoft` on it |
| `pTheirs` | `scSurface` |
| `pError` | `scError` |
| `pDivider` | `scSeparator` |
| `pOnline`, `pScrim` | stay hTox's: presence and the drawer's shade are its own |

Their bubbles and the message field sit on the background, never in a bar,
so sharing `scSurface` with the bars doesn't hide them. The message field
becomes a text field with a label in the next step anyway.

Text sizes become roles: 22 in app bars a title, names in lists a heading,
16 body text, 14 secondary text, and 12 and 13 captions. The few large
sizes (letters in avatars, a few emoji, the call screen) stay as hTox sets
them.

Accept, Download, Create, Join, Add, Save and Send again become Primary
buttons; Pause, Decline, Remove and the rest stay Secondary.

`Theme` takes the `SystemStyle` where it took the dark flag, and `themes.xml`
sets hTox's blue as the colours for phones without system colours.
