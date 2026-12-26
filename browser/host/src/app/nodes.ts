// A component for each kind of Hatter node. The host sets their properties
// and puts their children in their slot.

import { TextFieldModule } from '@angular/cdk/text-field';
import {
  Component, ElementRef, Injector, OutputEmitterRef, WritableSignal, afterNextRender, computed, inject, output, signal, viewChild,
} from '@angular/core';
import { DomSanitizer, SafeHtml, SafeResourceUrl } from '@angular/platform-browser';
import { MatButton } from '@angular/material/button';
import { MatFormField, MatLabel } from '@angular/material/form-field';
import { MatInput } from '@angular/material/input';
import { MAT_SLIDE_TOGGLE_DEFAULT_OPTIONS, MatSlideToggle } from '@angular/material/slide-toggle';

import { UI_EMPHASIS, UI_INPUT, UI_NODE, UI_PROP } from './bridge';
import { Styles, aligned, commonStyles } from './styles';

export abstract class HatterNode {
  readonly element: HTMLElement = inject(ElementRef).nativeElement;
  /** Where the node's children go. */
  slot: HTMLElement = this.element;
  /** Text, for those that show it. */
  readonly text = signal('');
  /** The maximum number of lines of the text, or 0 for no limit. */
  readonly lines = signal(0);
  /** The CSS for number properties. */
  readonly css: Styles = commonStyles;
  /** Set for kinds that know when they're pressed. The host listens for clicks on the others. */
  readonly pressed?: OutputEmitterRef<void>;
  /** The name for screen readers, set for kinds where it belongs on a control inside. */
  readonly name?: WritableSignal<string | null>;
}

@Component({
  selector: 'hatter-text',
  template: '{{ text() }}',
  host: { '[class.cut]': 'lines()', '[style.-webkit-line-clamp]': 'lines() || null' },
  // A line as tall as its font makes it, as Android's, whatever the page's is.
  styles: `
    :host { display: block; white-space: pre-wrap; overflow-wrap: anywhere; line-height: normal; }
    :host(.cut) { display: -webkit-box; -webkit-box-orient: vertical; overflow: hidden; }`,
})
export class TextNode extends HatterNode {
  override readonly css: Styles = { ...commonStyles, [UI_PROP.GRAVITY]: aligned('text-align') };
}

/** Material has a button for each emphasis. */
const looks = {
  [UI_EMPHASIS.PRIMARY]: 'filled',
  [UI_EMPHASIS.SECONDARY]: 'tonal',
  [UI_EMPHASIS.PLAIN]: 'text',
  [UI_EMPHASIS.DESTRUCTIVE]: 'outlined',
} as const;

@Component({
  selector: 'hatter-button',
  imports: [MatButton],
  template: `
    <button [matButton]="look()" [disabled]="!enabled()" [class.destructive]="look() === 'outlined'"
            [style.color]="enabled() ? colour() : ''" [style.background-color]="enabled() ? background() : ''"
            [attr.aria-label]="name()" (click)="pressed.emit()">{{ text() }}</button>`,
  // Don't send taps on the button to its parent, even if the button is disabled.
  host: { '(click)': '$event.stopPropagation()' },
  // The app's font is set on the host element. By default, we use the one from Material.
  styles: `
    :host { display: block; font: var(--mat-sys-label-large); }
    button { width: 100%; font: inherit; }
    .destructive:not(:disabled) { color: var(--mat-sys-error); }`,
})
export class ButtonNode extends HatterNode {
  readonly emphasis = signal(UI_EMPHASIS.SECONDARY);
  readonly enabled = signal(true);
  /** The app's colours. By default, these depend on the emphasis. */
  readonly colour = signal('');
  readonly background = signal('');
  readonly look = computed(() => looks[this.emphasis()]);
  override readonly pressed = output();
  override readonly name = signal<string | null>(null);
}

/** Shows the state set by the app. Flips are reported but not applied. */
@Component({
  selector: 'hatter-switch',
  imports: [MatSlideToggle],
  providers: [{ provide: MAT_SLIDE_TOGGLE_DEFAULT_OPTIONS, useValue: { disableToggleValue: true } }],
  // Its own taps, not those of what it's in.
  template: `
    <mat-slide-toggle [checked]="checked()" [aria-label]="name()"
                      (toggleChange)="pressed.emit()" (click)="$event.stopPropagation()" />`,
  styles: ':host { display: block; }',
})
export class SwitchNode extends HatterNode {
  readonly checked = signal(false);
  /** Sent when the user flips it. */
  override readonly pressed = output();
  override readonly name = signal<string | null>(null);
}

/** A count in a Material badge, a pill no narrower than it is tall. */
@Component({
  selector: 'hatter-badge',
  template: '{{ label() }}',
  host: { '[class.quiet]': 'quiet()', '[class.one]': 'label().length === 1' },
  styles: `
    :host {
      display: flex; align-items: center; justify-content: center; box-sizing: border-box;
      width: max-content; min-width: 16px; height: 16px; padding: 0 4px; border-radius: 8px;
      font: var(--mat-sys-label-small); background: var(--mat-sys-primary); color: var(--mat-sys-on-primary);
    }
    :host(.quiet) { background: var(--mat-sys-outline); color: var(--mat-sys-surface); }
    /* Material draws a single character in a circle, and pads longer text. */
    :host(.one) { padding: 0; }`,
})
export class BadgeNode extends HatterNode {
  readonly count = signal(0);
  readonly quiet = signal(false);
  // Badges stop counting at 999, like Material.
  private static readonly max = 999;
  protected readonly label = computed(() => {
    const digits = new Intl.NumberFormat();
    const count = this.count();
    return count > BadgeNode.max ? `${digits.format(BadgeNode.max)}+` : digits.format(count);
  });
}

/**
 * Text the app sets back to what the user typed doesn't overwrite what they
 * typed since.
 */
@Component({
  selector: 'hatter-text-input',
  imports: [MatFormField, MatInput, MatLabel, TextFieldModule],
  template: `
    <mat-form-field appearance="outline" subscriptSizing="dynamic">
      @if (label()) {
        <mat-label>{{ label() }}</mat-label>
      }
      @if (inputType() === UI_INPUT.MULTILINE) {
        <textarea #field matInput cdkTextareaAutosize [style.max-height.lh]="lines() || null" [attr.aria-label]="name()"
                  [value]="text()" [placeholder]="hint()" (input)="typed($event)"></textarea>
      } @else {
        <input #field matInput [type]="inputType() === UI_INPUT.PASSWORD ? 'password' : 'text'" [attr.aria-label]="name()"
               [attr.inputmode]="inputType() === UI_INPUT.NUMBER ? 'decimal' : null"
               [attr.autocapitalize]="inputType() === UI_INPUT.ADDRESS ? 'none' : null"
               [attr.autocorrect]="inputType() === UI_INPUT.ADDRESS ? 'off' : null"
               [attr.spellcheck]="inputType() === UI_INPUT.ADDRESS ? 'false' : null"
               [attr.autocomplete]="inputType() === UI_INPUT.PASSWORD ? 'one-time-code' : null"
               [value]="text()" [placeholder]="hint()" (input)="typed($event)" />
      }
    </mat-form-field>`,
  // The app's font and colour are set on the host element. The default comes from the page.
  styles: `
    :host { display: block; }
    mat-form-field { width: 100%; font: inherit; line-height: 1.5; --mat-form-field-outlined-input-text-color: currentcolor; }`,
})
export class TextInputNode extends HatterNode {
  readonly label = signal('');
  readonly hint = signal('');
  readonly inputType = signal(UI_INPUT.TEXT);
  protected readonly UI_INPUT = UI_INPUT;
  override readonly name = signal<string | null>(null);
  // Material draws the border.
  override readonly css: Styles = {
    ...commonStyles,
    [UI_PROP.CORNER_RADIUS]: (n) => ({ '--mat-form-field-outlined-container-shape': n ? `${n}px` : '', 'border-radius': '' }),
  };
  /** Called with what the user typed. */
  onText: (value: string) => void = () => {};
  private readonly sent: string[] = [];

  setText(value: string): void {
    const echo = this.sent.indexOf(value);
    if (echo >= 0) {
      this.sent.splice(0, echo + 1);
      return;
    }
    this.sent.length = 0;
    const field = this.field()?.nativeElement;
    if (field && field.value !== value) field.value = value;
    this.text.set(value);
  }

  focus(): void {
    afterNextRender(() => this.field()?.nativeElement.focus(), { injector: this.injector });
  }

  protected typed(event: Event): void {
    const value = (event.target as HTMLInputElement).value;
    this.sent.push(value);
    this.text.set(value);
    this.onText(value);
  }

  private readonly injector = inject(Injector);
  private readonly field = viewChild<ElementRef<HTMLInputElement | HTMLTextAreaElement>>('field');
}

/** The app's resources by name, as SVG markup. */
const resources = new Map<string, Promise<string>>();

/**
 * A picture, or one of the app's resources (res/<name>.svg), drawn inline
 * so that it takes the colour of the text around it, as Android tints them.
 * A resource is 24 pixels square, centred, unless the app sizes the node,
 * and padding goes around it. A stream's frames are drawn on a canvas.
 */
@Component({
  selector: 'hatter-image',
  template: `
    @if (svg(); as markup) {
      <span [innerHTML]="markup"></span>
    } @else if (source()) {
      <img [src]="source()" [style.object-fit]="fit()" alt="" />
    } @else if (streaming()) {
      <canvas #canvas [style.object-fit]="fit()"></canvas>
    }`,
  styles: `
    :host { display: block; }
    img, canvas, span, span ::ng-deep svg { display: block; width: 100%; height: 100%; }
    :host(.resource:not(.has-width):not(.has-height)) span { width: 24px; height: 24px; margin: 0 auto; }`,
  host: { '[class.resource]': 'svg() !== null' },
})
export class ImageNode extends HatterNode {
  private readonly sanitizer = inject(DomSanitizer);
  readonly source = signal('');
  readonly fit = signal('contain');
  readonly svg = signal<SafeHtml | null>(null);
  readonly streaming = signal(false);
  private readonly canvas = viewChild<ElementRef<HTMLCanvasElement>>('canvas');
  private shown = '';
  /** The stream it shows, if it shows one. */
  stream?: string;

  showResource(name: string): void {
    this.stopStream();
    this.shown = name;
    if (!resources.has(name)) {
      const markup = fetch(`res/${name}.svg`).then((r) => (r.ok ? r.text() : ''));
      // Try again next time if there was no network.
      resources.set(name, markup.catch(() => (resources.delete(name), '')));
    }
    void resources.get(name)!.then((markup) => {
      // The app's own files.
      if (this.shown === name) this.svg.set(markup ? this.sanitizer.bypassSecurityTrustHtml(markup) : null);
    });
  }

  showPicture(url: string): void {
    this.stopStream();
    this.shown = '';
    this.svg.set(null);
    this.source.set(url);
  }

  showStream(key: string): void {
    this.shown = '';
    this.svg.set(null);
    this.source.set('');
    this.stream = key;
    this.streaming.set(true);
  }

  /** A stream's frame, in place of the last. */
  draw(frame: VideoFrame): void {
    const canvas = this.canvas()?.nativeElement;
    if (!canvas) return;
    if (canvas.width !== frame.displayWidth || canvas.height !== frame.displayHeight) {
      canvas.width = frame.displayWidth;
      canvas.height = frame.displayHeight;
    }
    canvas.getContext('2d')?.drawImage(frame, 0, 0);
  }

  /** Stops showing a stream, which then lets go of it. */
  stopStream(): void {
    this.stream = undefined;
    this.streaming.set(false);
  }
}

@Component({
  selector: 'hatter-web-view',
  // The first `load` is for an empty page, because the frame has no address yet.
  template: '<iframe #frame [src]="url()" (load)="frame.src && pressed.emit()"></iframe>',
  styles: ':host { display: block; } iframe { width: 100%; height: 100%; border: 0; }',
})
export class WebViewNode extends HatterNode {
  private readonly sanitizer = inject(DomSanitizer);
  readonly url = signal<SafeResourceUrl>('');
  /** Sent when the page has loaded, because Hatter uses the click event for that. */
  override readonly pressed = output();

  /** The app chose the page. */
  load(url: string): void {
    this.url.set(this.sanitizer.bypassSecurityTrustResourceUrl(url));
  }
}

@Component({ selector: 'hatter-column', template: '', styles: ':host { display: flex; flex-direction: column; }' })
export class ColumnNode extends HatterNode {
  override readonly css: Styles = { ...commonStyles, [UI_PROP.GRAVITY]: aligned('align-items') };
}

@Component({ selector: 'hatter-row', template: '', styles: ':host { display: flex; flex-direction: row; align-items: flex-start; }' })
export class RowNode extends HatterNode {
  override readonly css: Styles = { ...commonStyles, [UI_PROP.GRAVITY]: aligned('justify-content') };
}

@Component({ selector: 'hatter-stack', template: '', styles: ':host { display: grid; }' })
export class StackNode extends HatterNode {}

/** A scrolling view, with its children in a column or row inside. */
abstract class ScrollingNode extends HatterNode {
  constructor(direction: 'column' | 'row') {
    super();
    this.slot = document.createElement('div');
    this.slot.style.display = 'flex';
    this.slot.style.flexDirection = direction;
    this.element.appendChild(this.slot);
  }
}

@Component({ selector: 'hatter-scroll-view', template: '', styles: ':host { display: block; overflow-y: auto; }' })
export class ScrollViewNode extends ScrollingNode {
  constructor() {
    super('column');
  }
}

@Component({ selector: 'hatter-horizontal-scroll-view', template: '', styles: ':host { display: block; overflow-x: auto; }' })
export class HorizontalScrollViewNode extends ScrollingNode {
  constructor() {
    super('row');
  }
}

@Component({ selector: 'hatter-lazy-column', template: '', styles: ':host { display: block; overflow-y: auto; }' })
export class LazyColumnNode extends ScrollingNode {
  constructor() {
    super('column');
  }
}

@Component({
  selector: 'hatter-map-view',
  template: 'Map',
  styles: ':host { display: grid; place-items: center; background: var(--mat-sys-surface-variant); }',
})
export class MapViewNode extends HatterNode {}

export const nodeComponents = {
  [UI_NODE.TEXT]: TextNode,
  [UI_NODE.BUTTON]: ButtonNode,
  [UI_NODE.COLUMN]: ColumnNode,
  [UI_NODE.ROW]: RowNode,
  [UI_NODE.TEXT_INPUT]: TextInputNode,
  [UI_NODE.SCROLL_VIEW]: ScrollViewNode,
  [UI_NODE.IMAGE]: ImageNode,
  [UI_NODE.MAP_VIEW]: MapViewNode,
  [UI_NODE.WEBVIEW]: WebViewNode,
  [UI_NODE.STACK]: StackNode,
  [UI_NODE.HORIZONTAL_SCROLL_VIEW]: HorizontalScrollViewNode,
  [UI_NODE.LAZY_COLUMN]: LazyColumnNode,
  [UI_NODE.SWITCH]: SwitchNode,
  [UI_NODE.BADGE]: BadgeNode,
} as const;
