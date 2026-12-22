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
const monologue = fragments.splice(2);
assert.deepEqual(monologue.map(part => part.end), [9000, 14000, 19000, 24000, 29000, 34000, 36000]);
assert(monologue.every(part => part.turnID === monologue[0].utterance && part.voicedStart === 4000));
assert.deepEqual(monologue.map(part => part.final), [false, false, false, false, false, false, true]);
assert(Buffer.concat(monologue.map(part => Buffer.from(part.data, 'base64'))).equals(Buffer.concat(Array(1600).fill(loud))));
for (const duration of [5000, 25000, 30060, 300000]) {
  const events = [];
  const speaker = new Speech({ trackIdentifier: 'long', number: 3 }, () => ++nextID, event => events.push(event));
  for (let t = 0; t < duration; t += 20) speaker.append(loud, t);
  speaker.tick(duration + 1200);
  assert.equal(events.at(-1).voicedEnd, duration);
  assert.equal(events.filter(event => event.final).length, 1);
  assert.equal(new Set(events.map(event => event.turnID)).size, 1);
  assert.equal(Buffer.from(events.at(-1).data, 'base64').length, (duration % 5000) * 32);
  assert.equal(events.reduce((n, event) => n + Buffer.from(event.data, 'base64').length, 0), duration * 32);
}
assert.equal(monologue.at(-1).voicedEnd, 36_000);

for (let time = 40_000; time < 42_000; time += 20) first.append(quiet, time);
first.flush();
assert.equal(fragments.length, 2, 'Continuous quiet audio does not enter the transcript.');

for (let frame = 0; frame < 3; frame++) first.append(loud, 43_000 + frame * 20);
first.flush();
assert.equal(fragments.length, 2, 'An impulse shorter than 80 ms is discarded.');

for (let frame = 0; frame < 10; frame++) first.append(quiet, 44_000 + frame * 20);
for (let frame = 0; frame < 4; frame++) first.append(loud, 44_200 + frame * 20);
for (let frame = 0; frame < 61; frame++) first.append(quiet, 44_280 + frame * 20);
assert.equal(fragments.length, 3);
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
// A short pause straddles the 5 s boundary. Keep the samples on both
// sides of it, including the missing packets represented by zeroes.
const pauses = [];
const paused = new Speech({ trackIdentifier: 'P', number: 4 }, () => ++nextID, e => pauses.push(e));
for (let time = 0; time < 4800; time += 20) paused.append(loud, time);
for (let time = 5300; time < 5600; time += 20) paused.append(other, time);
paused.flush();
assert.equal(pauses.length, 2);
assert.equal(pauses[0].turnID, pauses[1].turnID);
assert(Buffer.concat(pauses.map(p => Buffer.from(p.data, 'base64'))).equals(
  Buffer.concat([...Array(240).fill(loud), Buffer.alloc(500 * 32), ...Array(15).fill(other)])));
for (let time = 5600; time < 5800; time += 20) paused.append(loud, time);
paused.flush();
assert.notEqual(pauses[1].turnID, pauses[2].turnID);
assert(pauses[2].breakBefore);
console.log('Discord: separate speech, 5 s updates, stable turn IDs, exact stops, short tails and pauses.');
