import { closeSync, fstatSync, openSync, readSync, realpathSync, unlinkSync, writeFileSync, writeSync } from 'node:fs';
import { dirname, isAbsolute, relative, resolve, sep } from 'node:path';

let pendingTransfer;

function openSource(path) {
  const file = openSync(path, 'r');
  try {
    if (!fstatSync(file).isFile()) throw new Error(`Expected a regular file: ${path}`);
    return file;
  } catch (error) {
    closeSync(file);
    throw error;
  }
}

function sourceLength(file) {
  return fstatSync(file, { bigint: true }).size;
}

function sourceRange(file, offset, length) {
  const bytes = new Uint8Array(length);
  let done = 0;
  while (done < length) {
    const count = readSync(file, bytes, done, length - done, offset + BigInt(done));
    if (count === 0) break;
    done += count;
  }
  return bytes.subarray(0, done);
}

function read(path, limit) {
  const file = openSource(path);
  try {
    const size = sourceLength(file);
    if (size > BigInt(limit)) throw new Error(`Input exceeds ${limit} bytes: ${path}`);
    const bytes = sourceRange(file, 0n, Number(size));
    if (BigInt(bytes.length) !== size || sourceLength(file) !== size) {
      throw new Error(`Input changed size: ${path}`);
    }
    return bytes;
  } finally {
    closeSync(file);
  }
}

function create(path, bytes, created) {
  const file = openSync(path, 'wx');
  created.push(path);
  try {
    writeFileSync(file, bytes);
  } finally {
    closeSync(file);
  }
}

function writePair(header, text, data, payload) {
  const created = [];
  try {
    create(data, payload, created);
    create(header, text, created);
  } catch (error) {
    for (const path of created.reverse()) {
      try {
        unlinkSync(path);
      } catch (cleanupError) {
        console.error(`Unable to remove partial output ${path}: ${cleanupError.message}`);
      }
    }
    throw error;
  }
}

function startTransfer(path, size) {
  if (size > BigInt(Number.MAX_SAFE_INTEGER)) throw new Error('Output exceeds the file-position limit');
  if (pendingTransfer) throw new Error('Another transfer is already open');
  pendingTransfer = { path, file: openSync(path, 'wx'), size };
}

function writeAt(position, bytes) {
  const { file, size } = pendingTransfer;
  if (position < 0n || position + BigInt(bytes.length) > size) {
    throw new Error('Write range outside the output file');
  }
  let done = 0;
  while (done < bytes.length) {
    const count = writeSync(file, bytes, done, bytes.length - done, Number(position) + done);
    if (count === 0) throw new Error('Zero-byte write during raster transfer');
    done += count;
  }
}

function finishTransfer(header, bytes) {
  const transfer = pendingTransfer;
  if (fstatSync(transfer.file, { bigint: true }).size !== transfer.size) {
    throw new Error('Transferred payload has the wrong length');
  }
  closeSync(transfer.file);
  transfer.file = undefined;
  const created = [];
  try {
    create(header, bytes, created);
  } catch (error) {
    for (const path of created) unlinkSync(path);
    throw error;
  }
  pendingTransfer = undefined;
}

function abandonTransfer() {
  if (!pendingTransfer) return;
  try {
    if (pendingTransfer.file !== undefined) closeSync(pendingTransfer.file);
    unlinkSync(pendingTransfer.path);
  } catch (error) {
    console.error(`Unable to remove partial output ${pendingTransfer.path}: ${error.message}`);
  }
}

function manifestEntry(manifest, entry, kind) {
  try {
    const root = realpathSync(dirname(resolve(manifest)));
    const path = realpathSync(resolve(root, entry));
    const inside = relative(root, path);
    if (!inside || inside === '..' || inside.startsWith(`..${sep}`) || isAbsolute(inside)) {
      throw new Error('Path resolves outside the manifest directory');
    }
    if (kind === 'header') {
      return 'O' + new TextDecoder('utf-8', { fatal: true }).decode(read(path, 1048576));
    }
    const file = openSource(path);
    try { return 'O' + sourceLength(file).toString(); }
    finally { closeSync(file); }
  } catch (error) {
    return 'E' + (error.code ?? error.message);
  }
}

globalThis.moonenviIO = {
  read, writePair, openSource, sourceLength, sourceRange, closeSource: closeSync,
  startTransfer, writeAt, finishTransfer,
  manifestEntry,
};
try {
  await import('../_build/js/debug/build/cmd/moonenvi/moonenvi.js');
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
} finally {
  abandonTransfer();
}
