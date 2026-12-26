// The page's side of Hatter's UI bridge (UIBridge.h), as the app calls it
// through page.ts. It follows what Hatter's Android platform does with each
// call.

import { ApplicationRef, ComponentRef, EnvironmentInjector, Injectable, createComponent, inject } from '@angular/core';

import { UI_EVENT, UI_LIMIT, UI_LIST, UI_NODE, UI_PROP, UI_SCALE } from './bridge';
import { CallAudio } from './callaudio';
import { CallVideo } from './callvideo';
import { Disk } from './disk';
import { imageSize, openFile, pickFiles, pickPicture, saveFile } from './files';
import {
  ButtonNode,
  HatterNode,
  ImageNode,
  LazyColumnNode,
  SwitchNode,
  BadgeNode,
  TextInputNode,
  WebViewNode,
  nodeComponents,
} from './nodes';
import { Popups } from './popups';

/** What Hatter.Browser gives the page to call. */
export interface App {
  render(): Promise<void>;
  /** Run a function of the page while the app isn't rendering. */
  turn(action: () => void): Promise<void>;
  event(callback: number): Promise<void>;
  text(callback: number, value: string): Promise<void>;
  scroll(callback: number, position: number): Promise<void>;
  back(): Promise<number>;
  dialog(request: number, action: number): Promise<void>;
  sheet(request: number, action: number): Promise<void>;
  picked(purpose: string, path: string, name: string, size: number): Promise<void>;
  picture(png: Uint8Array): Promise<void>;
  callFrame(samples: Int16Array): Promise<void>;
  cameraFrame(width: number, height: number, i420: Uint8Array): Promise<void>;
  size(width: number, height: number): Promise<void>;
  shown(shown: boolean): Promise<void>;
  bind(list: number, row: number, position: number): number;
  key(list: number, position: number): bigint;
}

interface Node {
  type: UI_NODE;
  ref: ComponentRef<HatterNode>;
  handlers: Map<UI_EVENT, number>;
  /** Whether presses on it are set up. */
  pressable?: boolean;
  /** True if a list shows the end. We only set this if the app wants to stay there. */
  pinned?: boolean;
  /** For a lazy column: its rows by item key, rows free for other items,
   * and how many items it has. */
  rows?: Map<bigint, number>;
  spare?: number[];
  count?: number;
  /** For a list whose position the app watches: the last it was told. */
  position?: UI_LIST;
  /** An object URL this node shows, to let go of with it. */
  objectUrl?: string;
}

/** The colours of Material for UI_COLOR_*. We use the same ones on Android. */
const colorRoles = [
  'primary', 'on-primary', 'primary-container', 'on-primary-container', 'surface', 'surface-container',
  'on-surface', 'on-surface-variant', 'outline-variant', 'error',
];

/** Hatter's #AARRGGBB (or #RGB, #RRGGBB) as CSS. */
function cssColor(value: string): string {
  return /^#[0-9a-fA-F]{8}$/.test(value) ? `#${value.slice(3)}${value.slice(1, 3)}` : value;
}

/** Sends `contextmenu` when a finger is held in place, because Safari on iOS doesn't. */
function holdForContextMenu(): void {
  let held: Touch;
  let timer: ReturnType<typeof setTimeout>;
  let handled = false;
  addEventListener('touchstart', (e) => {
    clearTimeout(timer);
    handled = false;
    held = e.touches[0];
    // Ignore zooming with two fingers.
    if (e.touches.length > 1) return;
    timer = setTimeout(() => {
      handled = !held.target.dispatchEvent(new Event('contextmenu', { bubbles: true, cancelable: true }));
    }, 500);
  }, { passive: true });
  addEventListener('touchmove', (e) => {
    const { clientX, clientY } = e.touches[0];
    // Allow small movements.
    if (Math.hypot(clientX - held.clientX, clientY - held.clientY) > 10) clearTimeout(timer);
  }, { passive: true });
  addEventListener('touchend', (e) => {
    clearTimeout(timer);
    // Don't send a click as well.
    if (handled) e.preventDefault();
  });
  addEventListener('touchcancel', () => clearTimeout(timer));
}

@Injectable({ providedIn: 'root' })
export class Host {
  private readonly appRef = inject(ApplicationRef);
  private readonly injector = inject(EnvironmentInjector);
  private readonly popups = inject(Popups);
  private readonly nodes = new Map<number, Node>();
  /** New nodes that Angular doesn't draw yet. */
  private undrawn: ComponentRef<HatterNode>[] = [];
  private nextId = 1;
  private app?: App;
  /** The last touch of a node that can be swiped. */
  private taken?: TouchEvent;
  /** The colours of the page, by whether it's dark. */
  private readonly colors = new Map<boolean, number[]>();
  private rendering = false;
  /** Where the app's root goes. */
  rootElement?: HTMLElement;
  /** The app's files. */
  disk?: Disk;
  readonly callAudio = new CallAudio();
  readonly callVideo = new CallVideo();

  constructor() {
    // Hatter.Browser starts the host through this.
    (globalThis as unknown as { hatter: Host }).hatter = this;
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => this.redraw());
    // Only Safari has this event. It doesn't send touches on macOS.
    if ('ongesturestart' in window) holdForContextMenu();
  }

  start(app: App): void {
    this.app = app;
    // The browser's Back goes to the app first, as Android's does: an
    // entry of our own to come back to, kept while the app handles it.
    history.pushState(null, '');
    // A dialog or sheet closes first, as on Android.
    addEventListener('popstate', async () => {
      if (this.popups.close() || (await app.back())) history.pushState(null, '');
      else history.back();
    });
    // Shown while the tab is, as Android's activity between Start and Stop.
    addEventListener('visibilitychange', () => void app.shown(document.visibilityState === 'visible'));
    // The app lays out for the page's size, so it draws again for a new one.
    addEventListener('resize', () => void app.size(innerWidth, innerHeight).then(() => this.redraw()));
  }

  /** Renders on the next frame, once however often it's asked. */
  redraw(): void {
    if (this.rendering || !this.app) return;
    this.rendering = true;
    requestAnimationFrame(() => {
      this.rendering = false;
      void this.app?.render();
    });
  }

  /** Run something after the current render. A long render lets the page run in the middle of it. */
  private afterRender(action: () => void): void {
    queueMicrotask(() => void this.app?.turn(action));
  }

  /** Let Angular draw the new nodes. */
  private draw(): void {
    for (const { hostView } of this.undrawn.splice(0)) {
      if (!hostView.destroyed) this.appRef.attachView(hostView);
    }
  }

  /** A dialog with up to three buttons. A button the app doesn't give is empty. */
  dialog(request: number, title: string, message: string, buttons: string[]): void {
    void this.popups.dialog(title, message, buttons).then((action) => this.app?.dialog(request, action));
  }

  /** A bottom sheet of items, one a line. */
  sheet(request: number, title: string, items: string): void {
    void this.popups.sheet(title, items.split('\n')).then((action) => this.app?.sheet(request, action));
  }

  /** Files the user picks, of a MIME type, or a picture they take. The app gets the purpose back with each. */
  pickFiles(purpose: string, type: string, multiple: boolean, camera: boolean): void {
    if (!this.disk) return;
    void pickFiles(this.disk, type, multiple, camera).then(async (files) => {
      for (const { path, name, size } of files) await this.app?.picked(purpose, path, name, size);
    });
  }

  pickPicture(sides: Int32Array, limit: number): void {
    void pickPicture(sides, limit).then((png) => png && this.app?.picture(png));
  }

  saveFile(path: string, name: string, type: string): void {
    if (this.disk) saveFile(this.disk, path, name, type);
  }

  openFile(path: string, name: string): void {
    if (this.disk) openFile(this.disk, path, name);
  }

  /** A picture file's width and height, written where the app asks, or false if it isn't one. */
  imageSize(path: string, memory: DataView, width: number, height: number): boolean {
    const file = this.disk?.file(path);
    const size = file && imageSize(file.data);
    if (!size) return false;
    memory.setInt32(width, size[0], true);
    memory.setInt32(height, size[1], true);
    return true;
  }

  callAudioStart(rate: number, frameSamples: number): void {
    this.callAudio.start(rate, frameSamples, (frame) => void this.app?.callFrame(frame));
  }

  cameraStart(front: boolean): void {
    this.callVideo.startCamera(front, (width, height, i420) => void this.app?.cameraFrame(width, height, i420));
  }

  createNode(type: UI_NODE): number {
    const component = nodeComponents[type];
    if (!component) return 0;
    const ref: ComponentRef<HatterNode> = createComponent<HatterNode>(component, { environmentInjector: this.injector });
    // Fields measure themselves when Angular first draws them, so they have to be in the page.
    if (this.undrawn.push(ref) === 1) this.afterRender(() => this.draw());
    ref.location.nativeElement.style.boxSizing = 'border-box';
    const id = this.nextId++;
    const node: Node = {
      type,
      ref,
      handlers: new Map(),
    };
    this.nodes.set(id, node);
    if (type === UI_NODE.TEXT_INPUT) {
      (ref.instance as TextInputNode).onText = (value) => {
        const callback = node.handlers.get(UI_EVENT.TEXT_CHANGE);
        if (callback !== undefined) void this.app?.text(callback, value);
      };
    }
    if (type === UI_NODE.LAZY_COLUMN) {
      node.rows = new Map();
      node.spare = [];
      const { element, slot } = ref.instance;
      element.addEventListener('scroll', () => this.scrolled(node), { passive: true });
      // This also runs if the view shrinks, e.g. when the keyboard opens.
      const sizes = new ResizeObserver(() => {
        if (node.pinned) element.scrollTop = element.scrollHeight;
        this.scrolled(node);
      });
      sizes.observe(element);
      sizes.observe(slot);
    }
    return id;
  }

  setStrProp(id: number, prop: UI_PROP, value: string): void {
    const node = this.nodes.get(id);
    if (!node) return;
    const instance = node.ref.instance;
    const style = instance.element.style;
    switch (prop) {
      case UI_PROP.TEXT:
        if (instance instanceof TextInputNode) instance.setText(value);
        else instance.text.set(value);
        break;
      case UI_PROP.COLOR:
        if (instance instanceof ButtonNode) instance.colour.set(cssColor(value));
        else style.color = cssColor(value);
        break;
      case UI_PROP.HINT:
        if (instance instanceof TextInputNode) instance.hint.set(value);
        break;
      case UI_PROP.FIELD_LABEL:
        if (instance instanceof TextInputNode) instance.label.set(value);
        break;
      case UI_PROP.BG_COLOR:
        if (instance instanceof ButtonNode) instance.background.set(cssColor(value));
        else style.backgroundColor = cssColor(value);
        break;
      case UI_PROP.IMAGE_RESOURCE:
        if (instance instanceof ImageNode) instance.showResource(value);
        break;
      case UI_PROP.IMAGE_FILE: {
        const file = this.disk?.file(value);
        if (file) this.showBytes(node, file.data as Uint8Array<ArrayBuffer>);
        break;
      }
      case UI_PROP.IMAGE_STREAM:
        if (instance instanceof ImageNode) this.callVideo.watch(value, instance);
        break;
      case UI_PROP.WEBVIEW_URL:
        if (instance instanceof WebViewNode) instance.load(value);
        break;
      case UI_PROP.BORDER_COLOR:
        // Unlike a border, a shadow takes no room.
        style.boxShadow = value ? `inset 0 0 0 1px ${cssColor(value)}` : '';
        break;
      case UI_PROP.LABEL:
        if (instance.name) {
          instance.name.set(value);
          break;
        }
        instance.element.setAttribute('aria-label', value);
        // Screen readers ignore the name of an element without a role.
        instance.element.role ??= instance instanceof ImageNode ? 'img' : 'group';
        break;
      default:
        console.warn(`Hatter: no string property ${prop} in browsers`);
    }
  }

  setNumProp(id: number, prop: UI_PROP, value: number): void {
    const node = this.nodes.get(id);
    if (!node) return;
    const instance = node.ref.instance;
    const element = instance.element;
    const css = instance.css[prop]?.(value);
    for (const [name, to] of Object.entries(css ?? {})) element.style.setProperty(name, to);
    switch (prop) {
      case UI_PROP.WIDTH:
      case UI_PROP.HEIGHT:
        // Our CSS rules depend on this.
        element.classList.toggle(prop === UI_PROP.WIDTH ? 'has-width' : 'has-height', !isNaN(value));
        break;
      case UI_PROP.CHECKED:
        if (instance instanceof SwitchNode) instance.checked.set(value !== 0);
        break;
      case UI_PROP.COUNT:
        if (instance instanceof BadgeNode) instance.count.set(value);
        break;
      case UI_PROP.QUIET:
        if (instance instanceof BadgeNode) instance.quiet.set(value !== 0);
        break;
      case UI_PROP.EMPHASIS:
        if (instance instanceof ButtonNode) instance.emphasis.set(value);
        break;
      case UI_PROP.ENABLED:
        if (instance instanceof ButtonNode) instance.enabled.set(value !== 0);
        break;
      case UI_PROP.INPUT_TYPE:
        if (instance instanceof TextInputNode) instance.inputType.set(value);
        break;
      case UI_PROP.SCALE_TYPE:
        if (instance instanceof ImageNode) {
          instance.fit.set(value === UI_SCALE.FILL ? 'cover' : value === UI_SCALE.NONE ? 'none' : 'contain');
        }
        break;
      case UI_PROP.AUTO_FOCUS:
        // A field can't take the focus before it's in the page.
        if (instance instanceof TextInputNode) this.afterRender(() => this.nodes.has(id) && instance.focus());
        break;
      case UI_PROP.MAX_LINES:
        instance.lines.set(value >= UI_LIMIT.NONE ? 0 : value);
        break;
      case UI_PROP.KEEP_AT_END:
        if (value === 1) this.keepAtEnd(node);
        break;
      case UI_PROP.ITEM_COUNT:
        if (node.type === UI_NODE.LAZY_COLUMN) {
          node.count = value;
          // Android binds the rows once it lays the list out, after the
          // render that set the count.
          this.afterRender(() => this.bindRows(id, node));
        }
        break;
      case UI_PROP.SCROLL_TO_ITEM:
        // After the rows are bound, because new items may come first.
        this.afterRender(() => {
          if (node.pinned !== undefined) node.pinned = false;
          instance.slot.children[value]?.scrollIntoView({ block: 'center', behavior: 'smooth' });
        });
        break;
      case UI_PROP.COVERED:
        element.inert = value !== 0;
        break;
      case UI_PROP.SCROLL_TO_END:
        this.afterRender(() => element.scrollTo({ top: element.scrollHeight, behavior: 'smooth' }));
        break;
      default:
        if (!css) console.warn(`Hatter: no number property ${prop} in browsers`);
    }
  }

  setImageData(id: number, bytes: Uint8Array<ArrayBuffer>): void {
    const node = this.nodes.get(id);
    if (node) this.showBytes(node, bytes);
  }

  private showBytes(node: Node, bytes: Uint8Array<ArrayBuffer>): void {
    if (!(node.ref.instance instanceof ImageNode)) return;
    if (node.objectUrl) URL.revokeObjectURL(node.objectUrl);
    node.objectUrl = URL.createObjectURL(new Blob([bytes]));
    node.ref.instance.showPicture(node.objectUrl);
  }

  setHandler(id: number, event: UI_EVENT, callback: number): void {
    const node = this.nodes.get(id);
    if (!node) return;
    const element = node.ref.instance.element;
    const first = !node.handlers.has(event);
    node.handlers.set(event, callback);
    if (!first) return;
    if (event === UI_EVENT.CLICK || event === UI_EVENT.LONG_PRESS) this.pressable(node);
    switch (event) {
      case UI_EVENT.CLICK: {
        const press = () => void this.app?.event(node.handlers.get(UI_EVENT.CLICK)!);
        if (node.ref.instance.pressed) {
          node.ref.instance.pressed.subscribe(press);
          break;
        }
        element.addEventListener('click', (e) => {
          e.stopPropagation();
          press();
        });
        element.style.cursor = 'pointer';
        element.tabIndex = 0;
        element.role = 'button';
        element.addEventListener('keydown', (e) => {
          // Keys typed into something inside it aren't taps.
          if (e.target !== element || (e.key !== 'Enter' && e.key !== ' ')) return;
          e.preventDefault();
          element.click();
        });
        break;
      }
      case UI_EVENT.LONG_PRESS:
        // A long press on a touch screen, or the secondary button.
        element.addEventListener('contextmenu', (e) => {
          e.preventDefault();
          e.stopPropagation();
          void this.app?.event(node.handlers.get(UI_EVENT.LONG_PRESS)!);
        });
        break;
      case UI_EVENT.SCROLLED:
        node.position = UI_LIST.END;
        break;
      case UI_EVENT.SWIPE:
        this.swipeable(node);
        break;
    }
  }

  /** Move a node with the finger. A long enough swipe to the right tells the app. */
  private swipeable(node: Node): void {
    const element = node.ref.instance.element;
    const distance = 48;
    let start: Touch | undefined;
    let moved = 0;
    element.style.touchAction = 'pan-y';
    element.addEventListener('touchstart', (e) => {
      // The innermost node gets the event first.
      start = e === this.taken ? undefined : e.touches[0];
      this.taken = e;
      moved = 0;
    }, { passive: true });
    element.addEventListener('touchmove', (e) => {
      if (!start) return;
      const x = e.touches[0].clientX - start.clientX;
      const y = Math.abs(e.touches[0].clientY - start.clientY);
      moved = moved > 0 || x > 2 * y ? Math.max(0, Math.min(distance, x)) : 0;
      element.style.transform = moved > 0 ? `translateX(${moved}px)` : '';
    }, { passive: true });
    const end = (swiped: boolean) => {
      start = undefined;
      element.style.transform = '';
      if (swiped) void this.app?.event(node.handlers.get(UI_EVENT.SWIPE)!);
    };
    element.addEventListener('touchend', () => end(moved >= 0.8 * distance));
    element.addEventListener('touchcancel', () => end(false));
  }

  addChild(parentId: number, childId: number, index: number): void {
    const slot = this.nodes.get(parentId)?.ref.instance.slot;
    const child = this.nodes.get(childId);
    if (slot && child) slot.insertBefore(child.ref.instance.element, slot.children[index] ?? null);
  }

  removeChild(_parentId: number, childId: number): void {
    this.nodes.get(childId)?.ref.instance.element.remove();
  }

  destroyNode(id: number): void {
    const node = this.nodes.get(id);
    if (!node) return;
    this.nodes.delete(id);
    if (node.objectUrl) URL.revokeObjectURL(node.objectUrl);
    if (node.ref.instance instanceof ImageNode) node.ref.instance.stopStream();
    node.ref.instance.element.remove();
    node.ref.destroy();
  }

  setRoot(id: number): void {
    const node = this.nodes.get(id);
    if (node) this.rootElement?.replaceChildren(node.ref.instance.element);
  }

  clear(): void {
    for (const id of [...this.nodes.keys()]) this.destroyNode(id);
  }

  darkMode(): boolean {
    return matchMedia('(prefers-color-scheme: dark)').matches;
  }

  /** Get the colours of the page as ARGB. Apps ask for them in each render, so we remember them. */
  systemColors(): number[] {
    const dark = this.darkMode();
    let colors = this.colors.get(dark);
    if (colors) return colors;
    const probe = document.body.appendChild(document.createElement('i'));
    colors = colorRoles.map((role) => {
      probe.style.color = `var(--mat-sys-${role})`;
      // This is "rgb(1, 2, 3)" for all colours without transparency.
      return getComputedStyle(probe).color.match(/\d+/g)!.reduce((argb, part) => argb * 256 + Number(part), 255);
    });
    probe.remove();
    this.colors.set(dark, colors);
    return colors;
  }

  clock24(): boolean {
    const parts = new Intl.DateTimeFormat(undefined, { hour: 'numeric' }).resolvedOptions();
    return parts.hourCycle === 'h23' || parts.hourCycle === 'h24';
  }

  async copyText(text: string): Promise<void> {
    // Said once it's done, as Android's system says so, and browsers don't.
    try {
      await navigator.clipboard.writeText(text);
      this.popups.note('Copied');
    } catch {
      this.popups.note("Couldn't copy");
    }
  }

  openUri(uri: string): void {
    // `window.open` throws if it can't parse the address.
    if (URL.canParse(uri)) window.open(uri, '_blank', 'noopener');
    else this.popups.note('No app opens this link');
  }

  /**
   * A press on a node the app handles presses of is only that, as on
   * Android: it doesn't take the keyboard from a text field, or select text.
   */
  private pressable(node: Node): void {
    if (node.pressable) return;
    node.pressable = true;
    const element = node.ref.instance.element;
    element.style.userSelect = 'none';
    element.style.setProperty('-webkit-touch-callout', 'none');
    element.addEventListener('mousedown', (e) => {
      // A field inside it still takes the keyboard.
      if (!(e.target as Element).closest('input, textarea')) e.preventDefault();
    });
  }

  /** Show the end of a list until the user scrolls away. */
  private keepAtEnd(node: Node): void {
    if (node.pinned !== undefined) return;
    const { element, slot } = node.ref.instance;
    slot.style.minHeight = '100%';
    slot.style.justifyContent = 'flex-end';
    node.pinned = true;
    element.scrollTop = element.scrollHeight;
    element.addEventListener('scroll', () => {
      node.pinned = element.scrollTop + element.clientHeight >= element.scrollHeight - 1;
    }, { passive: true });
  }

  /**
   * Tells the app where a list it watches is when that changes. Near the
   * start (within a screen of it), we also tell it when the items change.
   */
  private scrolled(node: Node, renewed = false): void {
    const callback = node.handlers.get(UI_EVENT.SCROLLED);
    if (callback === undefined) return;
    const { scrollTop, clientHeight, scrollHeight } = node.ref.instance.element;
    // A list taken out of the page has no height.
    if (!clientHeight) return;
    const start = scrollTop <= clientHeight;
    const end = scrollTop + clientHeight >= scrollHeight - 1;
    const position = end ? (start ? UI_LIST.BOTH : UI_LIST.END) : start ? UI_LIST.START : UI_LIST.MIDDLE;
    if (position === node.position && !(renewed && start)) return;
    node.position = position;
    void this.app?.scroll(callback, position);
  }

  /**
   * Binds every item of a lazy column to a row: the same row for the same
   * item key, and rows of items gone for new ones, as Android reuses a
   * list's rows. The last item on the screen stays where it is, unless the
   * list is kept at its end. We can't use the first one, because it can be a
   * heading, and older items are added below it.
   */
  private bindRows(id: number, node: Node): void {
    const app = this.app;
    if (!app || !this.nodes.has(id) || node.count === undefined || !node.rows || !node.spare) return;
    const keys = Array.from({ length: node.count }, (_, position) => app.key(id, position));
    const kept = new Set(keys);
    const { element, slot } = node.ref.instance;
    const { bottom } = element.getBoundingClientRect();
    const elementOf = (row: number) => this.nodes.get(row)!.ref.instance.element;
    const last = [...node.rows].filter(([key]) => kept.has(key)).map(([, row]) => elementOf(row))
      .filter((row) => row.getBoundingClientRect().top < bottom).pop();
    const top = () => last?.getBoundingClientRect().top ?? 0;
    const was = top();
    const spare = [...node.spare, ...[...node.rows].filter(([key]) => !kept.has(key)).map(([, row]) => row)];
    const rows = new Map<bigint, number>();
    const elements: HTMLElement[] = [];
    keys.forEach((key, position) => {
      const row = app.bind(id, node.rows!.get(key) ?? spare.pop() ?? 0, position);
      const bound = this.nodes.get(row);
      if (!bound) return;
      rows.set(key, row);
      elements.push(bound.ref.instance.element);
    });
    node.rows = rows;
    node.spare = spare;
    // Only move rows that are in the wrong place, because a moved row loses the focus.
    for (const row of spare) elementOf(row).remove();
    elements.forEach((row, at) => {
      if (slot.children[at] !== row) slot.insertBefore(row, slot.children[at]);
    });
    // This gives the new rows their heights.
    this.draw();
    this.appRef.tick();
    if (node.pinned) element.scrollTop = element.scrollHeight;
    else if (top() !== was) element.scrollTop += top() - was;
    this.scrolled(node, true);
  }
}
