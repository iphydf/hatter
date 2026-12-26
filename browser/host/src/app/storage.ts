// The app's files, kept in the browser's database (IndexedDB) between
// visits. The app works on them in memory: SQLite reads and writes its files
// as it goes, and a page can only do that with storage in a worker. Each
// change is saved soon after, and when the page is hidden or closed.
//
// A save is one transaction, so all or nothing: a database and its journal
// are always saved as they were at the same moment. It only writes the blocks
// that changed, because a browser drops a save that isn't finished when the
// page is gone.
//
// A browser may keep no files for the page, e.g. if the user blocks site data:
// then the app still gets its files, but they last only as long as the page.

import { Directory, File, Inode, OpenFile, WASI } from '@bjorn3/browser_wasi_shim';

/**
 * The value of a path in the database: null for a directory, or the size of a
 * file. The blocks of `dir/file` are `dir/file/0`, `dir/file/1`, and so on.
 */
type Value = null | number | Uint8Array;

/** Bytes in a block. Chromium writes values above 64 KiB to files, and stops that when the page is gone. */
const blockSize = 32768;

/** Milliseconds from a change to saving it. */
const saveDelay = 200;

// WASI calls that change a file's contents, by their file descriptor.
const fileWrites = ['fd_write', 'fd_pwrite', 'fd_allocate', 'fd_filestat_set_size'];

// WASI calls that may add, remove, move or empty files.
const treeChanges = [
  'path_open',
  'path_unlink_file',
  'path_remove_directory',
  'path_rename',
  'path_create_directory',
  'path_link',
  'path_symlink',
];

/** Makes a file longer. We only copy it when its buffer is full, not for every write. */
function grow(file: File, size: number): void {
  const { data } = file;
  if (size <= data.length) return;
  let { buffer } = data;
  if (size > buffer.byteLength) {
    buffer = new ArrayBuffer(Math.max(size, 1.5 * data.length));
    new Uint8Array(buffer).set(data);
  }
  file.data = new Uint8Array(buffer, 0, size);
}

const { fd_write, fd_pwrite } = OpenFile.prototype;
OpenFile.prototype.fd_write = function (data) {
  grow(this.file, Number(this.file_pos) + data.length);
  return fd_write.call(this, data);
};
OpenFile.prototype.fd_pwrite = function (data, offset) {
  grow(this.file, Number(offset) + data.length);
  return fd_pwrite.call(this, data, offset);
};

export class Files {
  /** The files' tree, for the WASI directory the app gets. */
  readonly root = new Map<string, Inode>();
  /** Called with false if a save fails. Once saving works again, this is called with true. */
  onSaved: (saved: boolean) => void = () => {};
  /** An object for each block of a file. If the block changes, it gets a new one. */
  private readonly blocks = new WeakMap<File, object[]>();
  /**
   * The contents of the database: an object for each block, and the value of
   * everything else. This is undefined during a save or after a failed one.
   */
  private stored = new Map<string, unknown>();
  private lastSave?: IDBTransaction;
  /** Whether the last finished save worked. */
  private saved = true;
  private timer?: ReturnType<typeof setTimeout>;

  private constructor(private readonly db?: IDBDatabase) {}

  /** Whether the files are kept after the page closes. */
  get kept(): boolean {
    return this.db !== undefined;
  }

  /** Loads the files from the last visit. Each app has its own database. */
  static async open(app: string): Promise<Files> {
    let db: IDBDatabase;
    try {
      db = await new Promise((resolve, reject) => {
        const request = indexedDB.open(`hatter/${app}`);
        request.onupgradeneeded = () => request.result.createObjectStore('files');
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      });
    } catch (error) {
      console.warn('The browser keeps no files for this page:', error);
      return new Files();
    }
    const files = new Files(db);
    await files.load(db);
    // So the browser doesn't clear them when its disk fills.
    void navigator.storage?.persist?.();
    return files;
  }

  /** Saves the app's changes, as its WASI calls make them. */
  watch(wasi: WASI): void {
    if (!this.kept) return;
    for (const name of fileWrites) {
      const call = wasi.wasiImport[name];
      wasi.wasiImport[name] = (...args) => {
        const open = wasi.fds[args[0]];
        if (!(open instanceof OpenFile)) return call(...args);
        const size = open.file.data.length;
        const from = name === 'fd_write' ? Number(open.file_pos) : name === 'fd_pwrite' ? Number(args[3]) : size;
        const result = call(...args);
        // The last argument of a write points to the number of bytes written.
        const to = name.endsWith('write')
          ? from + new DataView(wasi.inst.exports.memory.buffer).getUint32(args[args.length - 1], true)
          : open.file.data.length;
        // A write past the end also fills the gap before it.
        this.change(open.file, Math.min(from, to, size), to);
        return result;
      };
    }
    for (const name of treeChanges) {
      const call = wasi.wasiImport[name];
      wasi.wasiImport[name] = (...args) => {
        this.saveSoon();
        return call(...args);
      };
    }
    // Use the first event we get, because there isn't much time when a page closes.
    for (const event of ['beforeunload', 'visibilitychange', 'pagehide']) addEventListener(event, () => this.save());
  }

  /** Saves the files a moment after their last change. */
  saveSoon(): void {
    if (this.kept) this.timer ??= setTimeout(() => this.save(), saveDelay);
  }

  /** Marks the blocks with these bytes as changed. */
  private change(file: File, from: number, to: number): void {
    const blocks = this.blocksOf(file);
    for (let n = Math.floor(from / blockSize); n * blockSize < to; n++) blocks[n] = {};
    this.saveSoon();
  }

  private blocksOf(file: File): object[] {
    let blocks = this.blocks.get(file);
    if (!blocks) this.blocks.set(file, (blocks = []));
    return blocks;
  }

  private load(db: IDBDatabase): Promise<void> {
    return new Promise((resolve, reject) => {
      const top = new Directory(this.root);
      const tx = db.transaction('files');
      const request = tx.objectStore('files').openCursor();
      request.onsuccess = () => {
        const cursor = request.result;
        if (!cursor) return;
        const value: Value = cursor.value;
        // The keys are sorted, so we already have the parent.
        const parts = (cursor.key as string).split('/');
        const name = parts.pop()!;
        const parent = parts.reduce<Inode>((inode, part) => (inode as Directory).contents.get(part)!, top);
        if (value instanceof Uint8Array) (parent as File).data.set(value, Number(name) * blockSize);
        else (parent as Directory).contents.set(name, value === null ? new Directory(new Map()) : new File(new ArrayBuffer(value)));
        cursor.continue();
      };
      tx.oncomplete = () => {
        for (const [path, state] of this.records()) this.stored.set(path, state);
        resolve();
      };
      tx.onabort = () => reject(tx.error);
    });
  }

  /** Everything that should be in the database: the path, the entry in `stored`, and the value. */
  private *records(contents = this.root, prefix = ''): Generator<[string, unknown, () => Value]> {
    for (const [name, inode] of contents) {
      const path = prefix + name;
      if (inode instanceof Directory) {
        yield [path, null, () => null];
        yield* this.records(inode.contents, `${path}/`);
      } else if (inode instanceof File) {
        const { data } = inode;
        yield [path, data.length, () => data.length];
        const blocks = this.blocksOf(inode);
        for (let n = 0; n * blockSize < data.length; n++) {
          yield [`${path}/${n}`, (blocks[n] ??= {}), () => data.slice(n * blockSize, (n + 1) * blockSize)];
        }
      }
    }
  }

  /**
   * Writes everything that may not be in the database yet. This includes what
   * an earlier save is still writing, because that one can still fail.
   */
  private save(): void {
    clearTimeout(this.timer);
    this.timer = undefined;
    const now = new Map<string, unknown>();
    const changes: [string, Value | undefined][] = [];
    for (const [path, state, value] of this.records()) {
      now.set(path, state);
      if (this.stored.get(path) !== state) changes.push([path, value()]);
    }
    for (const path of this.stored.keys()) if (!now.has(path)) changes.push([path, undefined]);
    if (!changes.length) return;
    let tx: IDBTransaction | undefined;
    try {
      tx = this.db!.transaction('files', 'readwrite');
      const store = tx.objectStore('files');
      for (const [path, value] of changes) {
        this.stored.set(path, undefined);
        if (value === undefined) store.delete(path);
        else store.put(value, path);
      }
      const save = (this.lastSave = tx);
      save.oncomplete = () => {
        if (this.lastSave === save) this.stored = now;
        this.tell(true);
      };
      save.onabort = () => this.tell(false, save.error);
      // Don't wait for the page, because it may be closing.
      save.commit();
    } catch (error) {
      tx?.abort();
      this.tell(false, error);
    }
  }

  private tell(saved: boolean, error?: unknown): void {
    if (!saved) console.error('Saving files failed:', error);
    if (saved === this.saved) return;
    this.saved = saved;
    this.onSaved(saved);
  }
}
