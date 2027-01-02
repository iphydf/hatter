// The number properties of nodes that are only CSS. The rules for children of
// columns and stacks are in styles.scss.

import { UI_ALIGN, UI_LIMIT, UI_PROP, UI_STYLE } from './bridge';

/** The CSS for the value of a property. An empty value goes back to the default. */
export type Styles = Partial<Record<UI_PROP, (value: number) => Record<string, string>>>;

const px = (n: number) => (isNaN(n) ? '' : `${n}px`);

const alignments: Record<UI_ALIGN, string> = {
  [UI_ALIGN.START]: 'start',
  [UI_ALIGN.CENTER]: 'center',
  [UI_ALIGN.END]: 'end',
  [UI_ALIGN.STRETCH]: 'stretch',
};

/** Set a CSS property for alignment. */
export const aligned = (property: string) => (align: UI_ALIGN) => ({ [property]: alignments[align] ?? '' });

const corner = (property: string) => (n: number) => (isNaN(n) ? {} : { [property]: px(n) });

/**
 * The styles of most nodes. These don't change each other, so their order doesn't matter. The
 * exceptions are the padding, the radius of all corners and the size of the font. The core
 * always sets them before the more specific ones.
 */
export const commonStyles: Styles = {
  // The text size of the browser is 16 pixels by default, but the user can change it.
  [UI_PROP.FONT_SIZE]: (n): Record<string, string> =>
    isNaN(n) ? { 'font-size': '', 'font-weight': '', 'font-family': '', 'font-style': '' } : { 'font-size': `${n / 16}rem` },
  [UI_PROP.FONT_STYLE]: (style) => ({
    'font-weight': style & UI_STYLE.BOLD ? '700' : style & UI_STYLE.MEDIUM ? '500' : '',
    'font-family': style & UI_STYLE.MONOSPACE ? 'monospace' : '',
    'font-style': style & UI_STYLE.ITALIC ? 'italic' : '',
  }),
  // Texts, columns and rows use this. Other nodes ignore it.
  [UI_PROP.GRAVITY]: () => ({}),
  [UI_PROP.PADDING]: (n) => ({ padding: n ? px(n) : '' }),
  [UI_PROP.PADDING_Y]: (n) => ({ 'padding-top': px(n), 'padding-bottom': px(n) }),
  [UI_PROP.WIDTH]: (n) => ({ width: px(n) }),
  [UI_PROP.HEIGHT]: (n) => ({ height: px(n) }),
  // We ignore the size of the node, because it only gets a share.
  [UI_PROP.WEIGHT]: (n) =>
    isNaN(n) ? { flex: '', 'min-width': '', 'min-height': '' } : { flex: `${n} 1 0%`, 'min-width': '0', 'min-height': '0' },
  [UI_PROP.ALIGN_SELF]: aligned('place-self'),
  [UI_PROP.MARGIN]: (n) => ({ margin: px(n) }),
  [UI_PROP.MAX_WIDTH]: (n) => ({ 'max-width': n >= UI_LIMIT.NONE ? '' : px(n) }),
  [UI_PROP.TRANSLATE_X]: (n) => ({ position: 'relative', left: px(n) }),
  [UI_PROP.TRANSLATE_Y]: (n) => ({ position: 'relative', top: px(n) }),
  [UI_PROP.CORNER_RADIUS]: (n) => ({ 'border-radius': n ? px(n) : '', overflow: n ? 'hidden' : '' }),
  [UI_PROP.CORNER_TOP_LEFT]: corner('border-top-left-radius'),
  [UI_PROP.CORNER_TOP_RIGHT]: corner('border-top-right-radius'),
  [UI_PROP.CORNER_BOTTOM_RIGHT]: corner('border-bottom-right-radius'),
  [UI_PROP.CORNER_BOTTOM_LEFT]: corner('border-bottom-left-radius'),
  [UI_PROP.TOUCH_PASSTHROUGH]: (on) => ({ 'pointer-events': on ? 'none' : '' }),
  // With `display: none`, lists would start at the top again.
  [UI_PROP.HIDDEN]: (on) => ({ visibility: on ? 'hidden' : '' }),
};
