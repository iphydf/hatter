// The functions that the app's WebAssembly imports (browser_bridge.c). They get
// texts as pointers to UTF-8, or 0 for no text. They get bytes as a pointer and
// a length.

import { Host } from './host';

const utf8 = new TextDecoder('utf-8', { ignoreBOM: true });

/** Get the imports for the host. The buffer of the app's memory changes when it grows. */
export function pageImports(host: Host, memory: () => ArrayBuffer): WebAssembly.ModuleImports {
  const text = (at: number) => {
    if (!at) return '';
    const rest = new Uint8Array(memory(), at);
    return utf8.decode(rest.subarray(0, rest.indexOf(0)));
  };
  /** We copy the bytes because the app reuses the memory. */
  const bytes = (at: number, length: number) => new Uint8Array(memory(), at, length).slice();

  const functions: Record<string, (...args: number[]) => unknown> = {
    createNode: (type) => host.createNode(type),
    setStrProp: (node, prop, value) => host.setStrProp(node, prop, text(value)),
    setNumProp: (node, prop, value) => host.setNumProp(node, prop, value),
    setImageData: (node, data, length) => host.setImageData(node, bytes(data, length)),
    setHandler: (node, event, callback) => host.setHandler(node, event, callback),
    addChild: (parent, child, index) => host.addChild(parent, child, index),
    removeChild: (parent, child) => host.removeChild(parent, child),
    destroyNode: (node) => host.destroyNode(node),
    setRoot: (node) => host.setRoot(node),
    clear: () => host.clear(),
    darkMode: () => host.darkMode(),
    systemColors: (colors) => {
      new Uint32Array(memory(), colors).set(host.systemColors());
      return 1;
    },
    clock24: () => host.clock24(),
    copyText: (value) => host.copyText(text(value)),
    openUri: (uri) => host.openUri(text(uri)),
    pickFile: (purpose, type) => host.pickFiles(text(purpose), text(type), false, false),
    pickFiles: (purpose, type) => host.pickFiles(text(purpose), text(type), true, false),
    capturePicture: (purpose) => host.pickFiles(text(purpose), 'image/*', false, true),
    pickPicture: (sides, count, limit) => host.pickPicture(new Int32Array(bytes(sides, 4 * count).buffer), limit),
    saveFile: (path, name, type) => host.saveFile(text(path), text(name), text(type)),
    openFile: (path, name) => host.openFile(text(path), text(name)),
    imageSize: (path, width, height) => host.imageSize(text(path), new DataView(memory()), width, height),
    redraw: () => host.redraw(),
    dialog: (_ctx, request, title, message, ...buttons) => host.dialog(request, text(title), text(message), buttons.map(text)),
    sheet: (_ctx, request, title, items) => host.sheet(request, text(title), text(items)),
    callAudioStart: (rate, frameSamples) => host.callAudioStart(rate, frameSamples),
    callAudioStop: () => host.callAudio.stop(),
    callAudioPlay: (rate, channels, samples, count) =>
      host.callAudio.play(rate, channels, new Int16Array(bytes(samples, 2 * count).buffer)),
    callAudioLatency: () => host.callAudio.latency(),
    callAudioTone: (tone) => host.callAudio.tone(tone),
    cameraStart: (front) => host.cameraStart(front !== 0),
    cameraStop: () => host.callVideo.stopCamera(),
    showFrame: (key, width, height, i420, length) => host.callVideo.show(text(key), width, height, bytes(i420, length)),
  };

  const imports: WebAssembly.ModuleImports = {};
  for (const [name, call] of Object.entries(functions)) {
    imports[`page_${name}`] = (...args: number[]) => {
      // An exception in here would stop the app for good, because Haskell can't catch it.
      try {
        return call(...args);
      } catch (error) {
        console.error(`Hatter: ${name} failed:`, error);
        return 0;
      }
    };
  }
  return imports;
}
