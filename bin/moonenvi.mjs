import { closeSync, fstatSync, openSync, readSync, unlinkSync, writeFileSync } from 'node:fs';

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

globalThis.moonenviIO = { read, writePair, openSource, sourceLength, sourceRange, closeSource: closeSync };
try {
  await import('../_build/js/debug/build/cmd/moonenvi/moonenvi.js');
} catch (error) {
  console.error(error.message);
  process.exitCode = 1;
}
