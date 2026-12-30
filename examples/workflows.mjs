import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const workspace = dirname(dirname(fileURLToPath(import.meta.url)));
const launcher = join(workspace, 'bin', 'moonenvi.mjs');
const output = resolve(process.argv[2] ?? join(workspace, '_build', 'example-workflows'));
mkdirSync(dirname(output), { recursive: true });
mkdirSync(output);
const path = (name) => join(output, name);
const header = path('scene.hdr');
const raster = path('scene.bin');
writeFileSync(header, `ENVI
samples = 2
lines = 2
bands = 3
header offset = 0
file type = ENVI Standard
data type = 2
interleave = bip
byte order = 0
band names = {Blue, Green, Red}
wavelength units = Nanometers
wavelength = {470, 540, 650}
map info = {UTM, 1, 1, 500000, 4000000, 30, 30, 12, North, WGS-84}
`, { flag: 'wx' });
const values = [10, 20, 30, 11, 21, 31, 12, 22, 32, 13, 23, 33];
const payload = Buffer.alloc(values.length * 2);
values.forEach((value, index) => payload.writeInt16LE(value, index * 2));
writeFileSync(raster, payload, { flag: 'wx' });
const cli = (...args) => execFileSync(process.execPath, [launcher, ...args], { encoding: 'utf8' });

assert.match(cli('validate-strict', header, raster), /^OK 2x2x3/);
cli('rewrite', header, raster, path('rewrite.hdr'), path('rewrite.bin'));
cli('convert', header, raster, path('exchange.hdr'), path('exchange.bin'), 'bil', 'big');
for (const stem of ['rewrite', 'exchange']) {
  const report = JSON.parse(cli('compare', header, raster, path(`${stem}.hdr`), path(`${stem}.bin`)));
  assert.equal(report.equal, true);
  assert.equal(report.compared_samples, '12');
}
console.log('Exchange: 12 sample bit patterns preserved through rewrite and conversion');

cli('crop-map', header, raster, path('crop.hdr'), path('crop.bin'),
  '500030', '3999970', '500030', '4000000', '2,0');
assert.match(cli('validate-strict', path('crop.hdr'), path('crop.bin')), /^OK 1x2x2/);
assert.match(readFileSync(path('crop.hdr'), 'utf8'), /^x start = 1$/m);
const spectrum = JSON.parse(cli('extract', path('crop.hdr'), path('crop.bin'), '0', '1', 'json'));
assert.deepEqual(spectrum.spectrum.map(({ name, wavelength, real }) => [name, wavelength, real]),
  [['Red', 650, 33], ['Blue', 470, 13]]);
console.log('Extraction: map window preserved source coordinates, pixel values, band order and wavelengths');

writeFileSync(path('truncated.bin'), payload.subarray(0, -1), { flag: 'wx' });
writeFileSync(path('intake.json'), JSON.stringify({
  version: 1,
  policy: { expected_bands: 3, require_wavelengths: true },
  pairs: [
    { id: 'scene', header: 'scene.hdr', payload: 'scene.bin' },
    { id: 'truncated', header: 'scene.hdr', payload: 'truncated.bin' },
  ],
}), { flag: 'wx' });
const audit = spawnSync(process.execPath, [launcher, 'audit', path('intake.json')], { encoding: 'utf8' });
assert.equal(audit.status, 1);
const report = JSON.parse(audit.stdout);
assert.equal(report.passed, 1);
assert.equal(report.failed, 1);
assert.equal(report.pairs[1].report.problems[0].code, 'length_mismatch');
console.log('Intake: one valid pair and one diagnosed truncation');
