import { execFileSync } from 'node:child_process';

const version = execFileSync('moonc', ['-v'], { encoding: 'utf8' }).trim();
console.log(`Detected ${version}; minimum is v1.0.0-rc3`);

const match = version.match(/^v?(\d+)\.(\d+)\.(\d+)(?:-rc(\d+))?(?:\+[^\s]+)?(?=\s|$)/);
if (!match) {
  throw new Error(`Unrecognized MoonBit compiler version: ${version}`);
}

const actual = [Number(match[1]), Number(match[2]), Number(match[3])];
const minimum = [1, 0, 0];
let comparison = 0;
for (let index = 0; index < minimum.length; index += 1) {
  if (actual[index] !== minimum[index]) {
    comparison = actual[index] < minimum[index] ? -1 : 1;
    break;
  }
}

const prerelease = match[4] === undefined ? Number.POSITIVE_INFINITY : Number(match[4]);
if (comparison < 0 || (comparison === 0 && prerelease < 3)) {
  process.exitCode = 1;
}
