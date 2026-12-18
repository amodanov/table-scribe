import { closeSync, openSync, writeSync } from 'node:fs';
import { join } from 'node:path';
import OpusScript from 'opusscript';

const sampleRate = 16_000;
const samplesPerMillisecond = sampleRate / 1_000;
const headerSize = 44;
const silencePacket = Buffer.from([0xf8, 0xff, 0xfe]);

export class Track {
  constructor(directory, number, id, name, elapsed) {
    this.info = {
      number, file: `track-${String(number).padStart(3, '0')}.wav`,
      trackIdentifier: id, startedAfterMilliseconds: Math.floor(elapsed), sourceName: name,
    };
    this.path = join(directory, this.info.file);
    this.samples = 0;
    this.lastPacket = elapsed;
  }

  append(packet, elapsed, onAudio) {
    if (packet.equals(silencePacket)) return true;
    this.decoder ??= new OpusScript(sampleRate, 1, OpusScript.Application.VOIP);
    let pcm;
    try { pcm = this.decoder.decode(packet); }
    catch { return false; }
    if (!pcm.length) return true;
    this.fd ??= openSync(this.path, 'wx', 0o600);
    if (this.samples === 0) this.info.startedAfterMilliseconds = Math.floor(elapsed);
    // Keep silences on the session timeline, but ignore normal packet arrival jitter.
    let position = this.samples;
    if (elapsed - this.lastPacket >= 160) {
      const onTimeline = Math.round((elapsed - this.info.startedAfterMilliseconds) * samplesPerMillisecond);
      position = Math.max(position, onTimeline);
    }
    const offset = position * 2;
    if (offset + pcm.length > 0xffffffff - headerSize) throw new Error('Дорожка превысила допустимый размер WAV.');
    writeAll(this.fd, pcm, headerSize + offset);
    this.samples = position + pcm.length / 2;
    this.lastPacket = elapsed;
    onAudio?.(pcm, this.info.startedAfterMilliseconds + position / samplesPerMillisecond);
    return true;
  }

  close() {
    this.decoder?.delete();
    if (this.fd === undefined) return null;
    const size = this.samples * 2;
    const header = Buffer.alloc(headerSize);
    header.write('RIFF', 0);
    header.writeUInt32LE(size + 36, 4);
    header.write('WAVEfmt ', 8);
    header.writeUInt32LE(16, 16);
    header.writeUInt16LE(1, 20);
    header.writeUInt16LE(1, 22);
    header.writeUInt32LE(sampleRate, 24);
    header.writeUInt32LE(sampleRate * 2, 28);
    header.writeUInt16LE(2, 32);
    header.writeUInt16LE(16, 34);
    header.write('data', 36);
    header.writeUInt32LE(size, 40);
    try { writeAll(this.fd, header, 0); } finally { closeSync(this.fd); }
    return this.info;
  }
}

function writeAll(fd, buffer, position) {
  let written = 0;
  while (written < buffer.length) {
    const count = writeSync(fd, buffer, written, buffer.length - written, position + written);
    if (!count) throw new Error('Запись аудиодорожки прервана.');
    written += count;
  }
}
