import assert from 'node:assert/strict';
import { Speech } from '../../discord/speech.mjs';

const fragments = [];
let nextID = 0;
const speech = (trackIdentifier, number) => new Speech(
  { trackIdentifier, number }, () => ++nextID, fragment => fragments.push(fragment),
);
function pcm(amplitude) {
  const frame = Buffer.alloc(640);
  for (let offset = 0; offset < frame.length; offset += 2) frame.writeInt16LE(amplitude, offset);
  return frame;
}
const first = speech('first', 1);
const second = speech('second', 2);
const loud = pcm(120);
const quiet = pcm(40);
const other = pcm(-140);
for (let time = 0; time < 2_000; time += 20) {
  first.append(loud, time);
  second.append(other, time + 31);
}
first.tick(3_199);
second.tick(3_199);
assert.equal(fragments.length, 0, 'Wait for 1.2 seconds after the last voiced sample.');
first.tick(3_200);
second.tick(3_230);
assert.equal(fragments.length, 1, 'Silence is tracked independently for each speaker.');
second.tick(3_231);
assert.deepEqual(fragments.map(({ track, elapsed }) => [track, elapsed]), [['first', 0], ['second', 31]]);
assert(Buffer.from(fragments[0].data, 'base64').equals(Buffer.concat(Array(100).fill(loud))));
assert(Buffer.from(fragments[1].data, 'base64').equals(Buffer.concat(Array(100).fill(other))));

for (let time = 4_000; time < 36_000; time += 20) first.append(loud, time);
first.flush();
assert.equal(fragments.length, 5);
assert(fragments.every(fragment => fragment.end - fragment.elapsed <= 15_000));
assert.equal(fragments.at(-1).voicedEnd, 36_000, 'Stopping publishes audio since the last automatic split.');

for (let time = 40_000; time < 42_000; time += 20) first.append(quiet, time);
first.flush();
assert.equal(fragments.length, 5, 'Continuous quiet audio does not enter the transcript.');

for (let frame = 0; frame < 3; frame++) first.append(loud, 43_000 + frame * 20);
first.flush();
assert.equal(fragments.length, 5, 'An impulse shorter than 80 ms is discarded.');

for (let frame = 0; frame < 10; frame++) first.append(quiet, 44_000 + frame * 20);
for (let frame = 0; frame < 4; frame++) first.append(loud, 44_200 + frame * 20);
for (let frame = 0; frame < 61; frame++) first.append(quiet, 44_280 + frame * 20);
assert.equal(fragments.length, 6);
assert.equal(fragments.at(-1).elapsed, 44_000, 'Quiet onset before the voice is preserved.');
assert.equal(fragments.at(-1).end, 44_480, 'Continuous quiet background does not keep a chunk open.');
assert.equal(fragments.at(-1).voicedStart, 44_200);
assert.equal(fragments.at(-1).voicedEnd, 44_280);

for (const interrupted of [false, true]) {
  const firstChunks = [];
  const speaker = new Speech({ trackIdentifier: 'A', number: 1 }, () => ++nextID,
    chunk => firstChunks.push(chunk), -55, since => second.lastVoiceEnd > since);
  for (let time = 50_000; time < 50_200; time += 20) speaker.append(loud, time);
  if (interrupted) {
    for (let time = 50_300; time < 50_500; time += 20) second.append(other, time);
  }
  for (let time = 50_600; time < 50_800; time += 20) speaker.append(loud, time);
  speaker.flush();
  assert.deepEqual(firstChunks.map(({ voicedStart, voicedEnd }) => [voicedStart, voicedEnd]),
    interrupted ? [[50_000, 50_200], [50_600, 50_800]] : [[50_000, 50_800]]);
}
console.log('Discord: separate speech, 20 ms RMS, 80 ms gate, quiet padding and bounded windows.');
