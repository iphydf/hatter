// Browser test: drives the demo page (browser/demo) in headless Chromium
// through buttons, the keyboard, typing, the lazy list, a new size, dark
// mode, Back, storage and a save that fails, a second tab, an app that
// doesn't load, and a browser that keeps no files. Things that aren't in the
// demo are tested without an app.
//
// Usage: node test.mjs CHROME PAGE_DIR
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize } from 'node:path';
import puppeteer from 'puppeteer-core';

const [chrome, pageDir] = process.argv.slice(2);

// The page under /demo/, as a site would have it, and under /broken/
// without its app.
const types = {
  '.html': 'text/html',
  '.js': 'text/javascript',
  '.mjs': 'text/javascript',
  '.css': 'text/css',
  '.wasm': 'application/wasm',
  '.woff2': 'font/woff2',
  '.woff': 'font/woff',
  '.svg': 'image/svg+xml',
};
const server = createServer(async (request, response) => {
  const path = new URL(request.url, 'http://localhost').pathname;
  const [, site, rest] = path.match(/^\/(demo|broken)\/(.*)$/) ?? [];
  if (!site || (site === 'broken' && rest === 'app.wasm')) {
    response.writeHead(404).end();
    return;
  }
  const file = normalize(rest || 'index.html');
  try {
    const data = await readFile(join(pageDir, file));
    response.writeHead(200, { 'content-type': types[extname(file)] ?? 'application/octet-stream' }).end(data);
  } catch {
    response.writeHead(404).end();
  }
});
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const url = `http://127.0.0.1:${server.address().port}/demo/`;

let failures = 0;
function check(ok, what) {
  console.log(`${ok ? 'PASS' : 'FAIL'}: ${what}`);
  if (!ok) failures++;
}

const browser = await puppeteer.launch({
  executablePath: chrome,
  headless: true,
  // CI runners don't allow Chromium's own sandbox.
  args: ['--no-sandbox'],
});

/** The start of the console errors that the test causes on purpose. */
let provoked;

/** A new tab, with what goes wrong in it counted as failures. */
async function open(errors = true) {
  const page = await browser.newPage();
  await page.setViewport({ width: 420, height: 760 });
  if (errors) {
    page.on('pageerror', (error) => check(false, `no page error (${error.message})`));
    page.on('console', (message) => {
      if (provoked && message.text().startsWith(provoked)) return;
      if (message.type() === 'error') check(false, `no console error (${message.text()})`);
    });
  }
  return page;
}

/** Waits for the app to show its counter. */
const started = (page) => page.waitForFunction(
  () => document.querySelector('hatter-text')?.textContent?.startsWith('Count:'),
  { timeout: 60000 },
);

const counter = (page) => page.$eval('hatter-text', (e) => e.textContent);
const notes = (page) => page.$$eval('hatter-lazy-column hatter-text', (es) => es.map((e) => e.textContent));
const button = async (page, label) => {
  for (const b of await page.$$('hatter-button button')) {
    if ((await b.evaluate((e) => e.textContent.trim())) === label) return b;
  }
  throw new Error(`no button ${label}`);
};
const tap = async (page, label) => (await button(page, label)).click();
const settled = (page, f, value) => page.waitForFunction(f, { timeout: 5000 }, value).then(() => true, () => false);
/** Whether a note with this text shows up. */
const noted = (page, text) => settled(page, (t) => document.querySelector('mat-snack-bar-container')?.textContent?.includes(t), text);

const page = await open();
await page.goto('about:blank');
await page.goto(url);
await started(page);
check(await counter(page) === 'Count: 0', 'Counter: 0 at start');
check(await settled(page, () => document.activeElement?.closest('hatter-text-input')), 'the text field has the focus at start');

/** Check if the counter has the soft accent of Material as the background. */
const themed = (tab) => tab.$eval('hatter-text', (counter) => {
  const same = document.body.appendChild(document.createElement('i'));
  same.style.backgroundColor = 'var(--mat-sys-primary-container)';
  const wanted = getComputedStyle(same).backgroundColor;
  same.remove();
  return getComputedStyle(counter).backgroundColor === wanted;
});
check(await themed(page), 'the app gets the colours of the page');

// The same taps as the Android buttons test.
let expected = 0;
for (const [label, step] of [['+', 1], ['+', 1], ['-', -1], ['-', -1], ['-', -1]]) {
  await tap(page, label);
  expected += step;
  check(await settled(page, (n) => document.querySelector('hatter-text').textContent === `Count: ${n}`, expected),
    `Counter: ${expected} after ${label}`);
}

// A tap by keyboard, on what isn't a button.
await page.focus('hatter-text');
await page.keyboard.press('Enter');
check(await settled(page, () => document.querySelector('hatter-text').textContent === 'Count: 0'),
  'Counter: 0 after Enter on it');

const says = (page, text) => settled(page, (t) => [...document.querySelectorAll('hatter-text')]
  .some((e) => e.textContent === t), text);

// The same radius on each corner rounds all four.
check(await page.$eval('hatter-text', (e) => {
  const style = getComputedStyle(e);
  return [style.borderTopLeftRadius, style.borderTopRightRadius, style.borderBottomRightRadius,
    style.borderBottomLeftRadius].every((r) => r === '16px');
}), 'the counter\'s corners are round');

// What the app handles a press of can't be selected by it.
check(await page.$eval('hatter-text', (e) => getComputedStyle(e).userSelect) === 'none',
  'the counter\'s text can\'t be selected');

// The app hears whether its tab is shown.
check(await says(page, 'Create Start Resume'), 'the app is told it is shown');
const show = (page, state) => page.evaluate((s) => {
  Object.defineProperty(document, 'visibilityState', { value: s, configurable: true });
  document.dispatchEvent(new Event('visibilitychange', { bubbles: true }));
}, state);
const before = await counter(page);
await show(page, 'hidden');
await tap(page, '+');
await new Promise((resolve) => setTimeout(resolve, 500));
check(await counter(page) === before, 'the page stays the same while its tab is hidden');
await show(page, 'visible');
check(await settled(page, (was) => document.querySelector('hatter-text').textContent !== was, before),
  'the page has what changed while its tab was hidden');
await tap(page, '-');
check(await says(page, 'Stop Start Resume'), 'the app is told its tab was hidden and is shown again');

// The app hears of the page's new size.
const wide = (page, width) => says(page, `${width} wide`);
check(await wide(page, 420), 'the app has the page\'s width');
await page.setViewport({ width: 600, height: 760 });
check(await wide(page, 600), 'the app has the page\'s new width');
await page.setViewport({ width: 420, height: 760 });

const typed = 'héllo ✓ 你好';
await page.type('hatter-text-input input', typed);
await tap(page, 'Add');
check(await settled(page, (t) => [...document.querySelectorAll('hatter-lazy-column hatter-text')]
  .some((e) => e.textContent === t), typed), 'a typed note shows in the list');
check(await page.$eval('hatter-text-input input', (e) => e.value) === '', 'the text field is empty after Add');
check(await page.evaluate(() => document.activeElement?.closest('hatter-text-input') !== null),
  'the text field keeps the focus after Add');

// Enough notes to scroll: the list keeps its last one in view.
const many = 40;
for (let i = 1; i <= many; i++) {
  await page.type('hatter-text-input input', `note ${i}`);
  await tap(page, 'Add');
}
check(await settled(page, (n) => document.querySelectorAll('hatter-lazy-column hatter-text').length === n, many + 1),
  `${many + 1} notes in the list`);
check(await settled(page, (t) => {
  const list = document.querySelector('hatter-lazy-column').getBoundingClientRect();
  const last = [...document.querySelectorAll('hatter-lazy-column hatter-text')].pop();
  const shown = last.getBoundingClientRect();
  return last.textContent === t && shown.bottom <= list.bottom + 1 && shown.top >= list.top;
}, `note ${many}`), 'the last note is in view');

// Saved soon after the change, then there again after a reload.
const draft = 'half a note';
await page.type('hatter-text-input input', draft);
await new Promise((resolve) => setTimeout(resolve, 2000));
await page.reload();
await started(page);
const kept = await notes(page);
check(kept.length === many + 1 && kept[0] === typed && kept[many] === `note ${many}`, 'the notes are there after a reload');
check(await settled(page, (t) => document.querySelector('hatter-text-input input')?.value === t, draft),
  'the note being written is there after a reload');

// The app says that a save failed, and the next one saves everything. The new
// note is as long as the old one, so the size of the file doesn't change.
provoked = 'Saving files failed';
await page.evaluate(() => {
  const { commit } = IDBTransaction.prototype;
  IDBTransaction.prototype.commit = function () { this.abort(); };
  window.makeRoom = () => { IDBTransaction.prototype.commit = commit; };
});
const again = draft.toUpperCase();
await page.$eval('hatter-text-input input', (e) => e.select());
await page.type('hatter-text-input input', again);
check(await noted(page, 'aren\'t saved'), 'the user hears that a save failed');
await page.evaluate(() => {
  makeRoom();
  dispatchEvent(new Event('pagehide'));
});
check(await noted(page, 'saved again'), 'the user hears that saving works again');
provoked = undefined;
await page.reload();
await started(page);
check(await settled(page, (t) => document.querySelector('hatter-text-input input')?.value === t, again),
  'a note whose save failed is there after the next save');

// The last change is saved when the page closes.
await tap(page, 'Add');
await settled(page, (t) => [...document.querySelectorAll('hatter-lazy-column hatter-text')].pop().textContent === t, again);
await page.goto('about:blank');
await page.goto(url);
await started(page);
check((await notes(page)).pop() === again, 'a note added just before leaving the page is there on return');

// One tab at a time.
const second = await open(false);
await second.goto(url);
check(await settled(second, () => document.querySelector('hatter-root')?.textContent?.includes('open in another tab')),
  'a second tab is turned away');
await second.close();

// An app that doesn't load says so.
const host = await open(false);
// This is how we recognise Safari on iOS.
await host.evaluateOnNewDocument(() => { window.ongesturestart = null; });
await host.goto(url.replace('/demo/', '/broken/'));
check(await settled(host, () => document.querySelector('hatter-root')?.textContent?.includes('didn\'t load')),
  'a page whose app doesn\'t load says so');

// The host works without an app, so we can test things that aren't in the demo.
await host.evaluate(() => hatter.openUri('http://example.com:99999'));
check(await noted(host, 'No app opens'), 'the user hears of a link that the browser can\'t read');

// The test is the app here. It records the calls.
await host.evaluate(() => {
  window.told = [];
  /** The keys of a list's items. Each item is a text that can be tapped. */
  window.items = [];
  let turn = false, render;
  const rows = {
    turn: async (action) => {
      await render;
      turn = true;
      action();
      turn = false;
    },
    key: (_list, position) => BigInt(items[position]),
    bind: (_list, row, position) => {
      if (!turn) told.push('a row in the middle of a render');
      row ||= hatter.createNode(0);
      hatter.setStrProp(row, 0, String(items[position]));
      hatter.setHandler(row, 0, 0);
      return row;
    },
  };
  hatter.start(new Proxy(rows, { get: (app, name) => app[name] ?? (async (...args) => void told.push([name, ...args])) }));
  const make = ([kind, texts = {}, numbers = {}, events = [], children = []]) => {
    const id = hatter.createNode(kind);
    for (const prop in texts) hatter.setStrProp(id, Number(prop), texts[prop]);
    for (const prop in numbers) hatter.setNumProp(id, Number(prop), numbers[prop]);
    for (const event of events) hatter.setHandler(id, event, event);
    children.forEach((child, i) => hatter.addChild(id, make(child), i));
    return id;
  };
  const frames = () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
  window.draw = async (...node) => {
    hatter.clear();
    told.length = 0;
    const { promise, resolve } = Promise.withResolvers();
    render = promise;
    const page = hatter.createNode(2);
    const id = make(node);
    hatter.addChild(page, id, 0);
    // The page also runs in the middle of a long render.
    await frames();
    hatter.setRoot(page);
    resolve();
    await frames();
    return id;
  };
});
/** Shows only this node. */
const draw = (...node) => host.evaluate((n) => window.draw(...n), node);
const told = (what) => settled(host, (w) => JSON.stringify(window.told) === w, JSON.stringify(what));

await draw(1, { 0: 'Save' }, {}, [0]);
await host.click('hatter-button');
check(await told([['event', 0]]), 'a button does its action');
await draw(1, { 0: 'Save' }, { 34: 0 }, [0]);
await host.click('hatter-button');
check(await told([]), 'a disabled button does nothing');
await draw(8, { 6: 'data:text/plain,' }, {}, [0]);
check(await told([['event', 0]]), 'the app hears that a web view has loaded');

await draw(0, { 0: 'x' }, {}, [2]);
await host.$eval('hatter-text', (target) => target.dispatchEvent(new TouchEvent('touchstart', {
  bubbles: true,
  touches: [new Touch({ identifier: 0, target, clientX: 9, clientY: 9 })],
})));
check(await told([['event', 2]]), 'a finger held in place is a long press in Safari on iOS too');
await draw(2, {}, {}, [4], [[0, { 0: 'x' }, {}, [4]]]);
await host.$eval('hatter-text', (target) => {
  for (const [type, clientX] of [['touchstart', 9], ['touchmove', 99], ['touchend', 99]]) {
    target.dispatchEvent(new TouchEvent(type, { bubbles: true, touches: [new Touch({ identifier: 0, target, clientX, clientY: 9 })] }));
  }
});
check(await told([['event', 4]]), 'a swipe goes to the innermost widget that handles it, and to no other');

const text = { 0: 'x', 1: '#ff102030' };
for (const [what, node, selector, property, expected] of [
  ['a button\'s text', [1, text], 'button', 'color', 'rgb(16, 32, 48)'],
  ['a button', [1, { 3: '#ff102030' }], 'button', 'backgroundColor', 'rgb(16, 32, 48)'],
  ['a button\'s font', [1, {}, { 0: 20 }], 'button', 'fontSize', '20px'],
  ['a field\'s text', [4, text], 'input', 'color', 'rgb(16, 32, 48)'],
  ['a field\'s font', [4, {}, { 0: 20 }], 'input', 'fontSize', '20px'],
  ['a border', [0, { 9: '#ff102030' }], 'hatter-text', 'boxShadow', 'rgb(16, 32, 48) 0px 0px 0px 1px inset'],
]) {
  await draw(...node);
  const look = await host.$eval(selector, (e, p) => getComputedStyle(e)[p], property);
  check(look === expected, `${what} has the app's look (${look})`);
}

// The label of each box says where it belongs (Hatter.LayoutCases).
for (const [rule, tree] of JSON.parse(await readFile(new URL('../../desktop/host/layout.json', import.meta.url), 'utf8'))) {
  await draw(...tree);
  const wrong = await host.$$eval('[aria-label]', ([screen, ...boxes]) => {
    const { x, y } = screen.getBoundingClientRect();
    return boxes.map((box) => {
      const at = box.getBoundingClientRect();
      return [box.ariaLabel, [at.x - x, at.y - y, at.width, at.height].join(' ')];
    }).filter(([label, place]) => label !== place);
  });
  check(wrong.length === 0, [rule, ...wrong.map(([label, place]) => `${label} is at ${place}`)].join('; '));
}

const place = (selector) => host.$eval(selector, (e) => {
  const { x, y, width, height } = e.getBoundingClientRect();
  return [x, y, width, height].join(' ');
});
await draw(2, {}, { 10: 30 }, [], [[2, {}, { 9: 5, 13: 40, 14: 20 }]]);
check(await place('hatter-column hatter-column hatter-column') === '5 30 40 20', 'a child of a node that is moved only moves with it');
const column = await draw(2, {}, {}, [], [[4]]);
await host.focus('hatter-text-input input');
await host.evaluate((id) => hatter.addChild(id, hatter.createNode(0), 0), column);
check(await host.$('hatter-text + hatter-text-input :focus') !== null, 'a field keeps the focus as a widget comes in before it');
const lines = await draw(0, { 0: 'one\ntwo' }, { 21: 1 });
await host.evaluate((id) => hatter.setNumProp(id, 19, 0), lines);
check(await host.$eval('hatter-text', (e) => getComputedStyle(e).overflow) === 'hidden', 'a text without corners still hides the lines after its last');
await host.evaluate(() => {
  const root = hatter.createNode(2);
  hatter.setRoot(root);
  hatter.setNumProp(root, 14, 10);
});
check(await place('hatter-root > *') === '0 0 420 760', 'the root fills the page, whatever its size is');

// Red in BT.601.
await draw(6, { 7: 'a call' });
const red = await host.evaluate(() => {
  hatter.callVideo.show('a call', 2, 2, new Uint8Array([81, 81, 81, 81, 90, 240]));
  return [...document.querySelector('canvas').getContext('2d').getImageData(0, 0, 1, 1).data];
});
check(red[0] > 240 && red[1] < 12 && red[2] < 12, `received video has its own colours (${red})`);

for (const [kind, role] of [[1, 'button'], [4, 'textbox'], [12, 'switch']]) {
  await draw(kind, { 8: 'A name' });
  check(await host.$(`::-p-aria([name="A name"][role="${role}"])`) !== null, `screen readers have the name of a ${role}`);
}
await draw(1, { 0: 'Behind a menu' }, { 36: 1 });
check(await host.$('::-p-aria([name="Behind a menu"])') === null, 'screen readers skip a button that something covers');

/** Item 0 is a heading. */
const list = async (from, to, numbers) => {
  await host.evaluate((a, b) => { items = [0, ...Array.from({ length: b - a }, (_, i) => a + i)]; }, from, to);
  return draw(11, {}, { 15: 1, 22: to - from + 1, ...numbers }, [3]);
};
/** Adds older items below the heading. */
const older = (id, from) => host.evaluate((i, a) => {
  items.splice(1, 0, ...Array.from({ length: items[1] - a }, (_, n) => a + n));
  hatter.setNumProp(i, 22, items.length);
}, id, from);
const both = ['scroll', 3, 3];
await older(await list(8, 10), 6);
check(await told([both, both]), 'the app hears that a short list is near its start, and again as its items change');

const long = await list(100, 200);
check(await told([['scroll', 3, 0]]), 'the app hears that a long list is at its start');
/** The top of an item on the screen. */
const top = (item) => host.$$eval('hatter-lazy-column hatter-text', (rows, t) =>
  rows.find((row) => row.textContent === t).getBoundingClientRect().top, String(item));
const was = await top(110);
await host.evaluate(() => [...document.querySelectorAll('hatter-lazy-column hatter-text')][11].focus());
await older(long, 50);
check(Math.abs(await top(110) - was) < 1, 'the items on the screen stay in their place as older ones come in');
check(await host.evaluate(() => document.activeElement.textContent) === '110', 'and the focus stays on its item');

check(await host.evaluate(async (id) => {
  const rows = document.querySelector('hatter-lazy-column');
  const isVisible = () => rows.firstElementChild.checkVisibility({ visibilityProperty: true });
  const hide = async (hidden) => {
    hatter.setNumProp(id, 37, hidden);
    await new Promise(requestAnimationFrame);
    return [isVisible(), rows.scrollTop];
  };
  rows.scrollTop = 500;
  return JSON.stringify([await hide(1), await hide(0)]);
}, await list(100, 200)) === '[[false,500],[true,500]]', 'a list keeps its position while it is hidden');

const field = await draw(4, {}, { 2: 2, 21: 3 });
const line = await host.$eval('textarea', (e) => e.clientHeight);
const tall = (lines) => settled(host, (h) => document.querySelector('textarea').clientHeight === h, lines * line);
await host.type('textarea', '1\n2\n3\n4\n5');
check(await tall(3), 'a text field grows to as many lines as the app lets it');
await host.evaluate((id) => hatter.setStrProp(id, 0, ''), field);
check(await tall(1), 'and shrinks to one as the app empties it');
await draw(4, { 0: 'two\nlines' }, { 2: 2 });
check(await tall(2), 'a text field starts as tall as its text');

await list(100, 200, { 20: 1 });
await host.setViewport({ width: 420, height: 400 });
check(await settled(host, () => {
  const { scrollTop, clientHeight, scrollHeight } = document.querySelector('hatter-lazy-column');
  return clientHeight <= 400 && scrollTop + clientHeight >= scrollHeight - 1;
}), 'a list kept at its end is still there as it gets smaller');
await host.setViewport({ width: 420, height: 760 });

await draw(0, { 0: 'x' }, { 0: 10 });
check(await host.$eval('hatter-text', (text) => {
  document.documentElement.style.fontSize = '32px';
  const { fontSize } = getComputedStyle(text);
  document.documentElement.style.fontSize = '';
  return fontSize;
}) === '20px', 'texts follow the user\'s text size');

await host.evaluate(() => {
  const answers = [async () => { throw new TypeError('no network'); }, async () => new Response('<svg></svg>')];
  window.fetch = () => answers.shift()();
});
await draw(6, { 4: 'icon' });
await draw(6, { 4: 'icon' });
check(await settled(host, () => document.querySelector('hatter-image svg') !== null), 'an icon that didn\'t load is asked for again');

await host.evaluate(() => {
  navigator.clipboard.writeText = () => Promise.reject(new DOMException('Not allowed', 'NotAllowedError'));
  hatter.copyText('x');
});
check(await noted(host, 'Couldn\'t copy'), 'the user hears that a copy failed');

// Material listens for Back from its first popup on, so it gets the event
// before the app here. The same happens if the browser keeps no files.
await draw(0);
await host.evaluate(() => hatter.dialog(5, 'Leave?', '', ['Yes', 'No', '']));
await host.waitForSelector('hatter-dialog');
await host.evaluate(() => history.back());
check(await told([['dialog', 5, 3]]), 'Back only closes the dialog');

await draw(0);
await host.evaluate(() => hatter.sheet(4, 'Pick one', 'this\nthat'));
await host.waitForSelector('hatter-sheet button');
check(await host.$$eval('hatter-sheet button', async ([, that]) => {
  that.click();
  await new Promise((resolve) => setTimeout(resolve));
  return JSON.stringify(told);
}) === '[["sheet",4,1]]', 'a sheet answers at the click');
await host.close();

// An exception in the page doesn't stop the app.
provoked = 'Hatter: setStrProp failed';
await page.evaluate(() => {
  hatter.setStrProp = () => {
    delete hatter.setStrProp;
    throw new Error('not now');
  };
});
await tap(page, '+');
await tap(page, '+');
check(await settled(page, () => document.querySelector('hatter-text').textContent === 'Count: 2'),
  'the app goes on after an exception in the page');
provoked = undefined;

// Delete the notes through the dialog.
await tap(page, 'Clear');
check(await settled(page, (t) => [...document.querySelectorAll('hatter-dialog :is(h2, mat-dialog-content, button)')]
  .map((e) => e.textContent.trim()).join('|') === t, 'Delete the notes?|You can’t undo this.|No|Yes'), 'a dialog shows the app\'s texts');
await page.$eval('hatter-dialog button:last-child', (yes) => yes.click());
check(await settled(page, () => !document.querySelector('hatter-lazy-column hatter-text')), 'the app does what the user answered');

// Back, which the demo doesn't handle, leaves the page.
await page.goBack();
check(await settled(page, () => location.href === 'about:blank'), 'Back leaves the app');

// Dark when the system is. This page is also in another language, and starts
// in the background.
const dark = await open();
await dark.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: 'dark' }]);
await dark.evaluateOnNewDocument(() => {
  Object.defineProperty(navigator, 'language', { value: 'de-AT' });
  Object.defineProperty(document, 'visibilityState', { value: 'hidden' });
});
await page.close();
await dark.goto(url);
await started(dark);
check(await says(dark, 'de-AT'), 'the app has the user\'s language');
check(await says(dark, 'Create'), 'an app started in a background tab isn\'t told that it\'s shown');
const light = (colour) => {
  const [r, g, b] = colour.match(/\d+/g).map(Number);
  return (r + g + b) / 3;
};
check(light(await dark.evaluate(() => getComputedStyle(document.body).backgroundColor)) < 64, 'dark background in dark mode');
check(light(await dark.$eval('hatter-text', (e) => getComputedStyle(e).color)) > 192, 'light text in dark mode');
check(await themed(dark), 'the app gets the colours of the page in dark mode, too');
await dark.close();

// A browser that keeps no files still runs the app, and the app says so.
// If site data is blocked, some also refuse Web Locks.
for (const locks of [false, true]) {
  const what = locks ? 'storage and locks' : 'storage';
  const unkept = await open();
  await unkept.evaluateOnNewDocument((refuseLocks) => {
    const refused = new DOMException('Access is denied for this document', 'SecurityError');
    IDBFactory.prototype.open = () => { throw refused; };
    if (refuseLocks) navigator.locks.request = () => Promise.reject(refused);
  }, locks);
  await unkept.goto(url);
  check(await started(unkept).then(() => true, () => false), `the app runs when the browser refuses ${what}`);
  check(await noted(unkept, 'Nothing here is kept'), `the app says nothing is kept when the browser refuses ${what}`);
  await unkept.close();
}

await browser.close();
server.close();
console.log(failures ? `${failures} failed` : 'All browser tests passed.');
process.exit(failures ? 1 : 0);
