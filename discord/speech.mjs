const samplesPerMillisecond = 16;
const bytesPerMillisecond = samplesPerMillisecond * 2;
const frameSamples = 320;
const minimumVoicedSamples = 1280;
const maximumDuration = 15_000;
const silenceTimeout = 1_200;
const interruptionGap = 80;
const padding = 200;

export class Speech {
  constructor(track, nextID, send, minimumDbfs = -55, otherSpeakerSince = () => false) {
    this.track = track;
    this.nextID = nextID;
    this.send = send;
    this.minimumPower = (32768 * 10 ** (minimumDbfs / 20)) ** 2;
    this.otherSpeakerSince = otherSpeakerSince;
    this.lastVoiceEnd = -Infinity;
    this.preroll = [];
  }

  append(pcm, elapsed) {
    // Opus can group multiple frames into one packet. Check each 20 ms window separately.
    for (let offset = 0; offset < pcm.length; offset += frameSamples * 2) {
      this.appendFrame(pcm.subarray(offset, offset + frameSamples * 2), elapsed + offset / bytesPerMillisecond);
    }
  }

  appendFrame(pcm, elapsed) {
    let energy = 0;
    const samples = pcm.length / 2;
    for (let i = 0; i < pcm.length; i += 2) energy += pcm.readInt16LE(i) ** 2;
    const voiced = energy >= samples * this.minimumPower;
    if (this.chunk) {
      const gap = elapsed - this.lastVoiceEnd;
      if (gap >= silenceTimeout || elapsed - this.chunk.elapsed >= maximumDuration
          || (voiced && gap >= interruptionGap && this.otherSpeakerSince(this.lastVoiceEnd))) this.flush();
    }

    const frame = { pcm: Buffer.from(pcm), elapsed };
    this.preroll = this.preroll.filter(part => elapsed - part.elapsed <= padding);
    if (!this.chunk && voiced) {
      this.chunk = { elapsed: this.preroll[0]?.elapsed ?? elapsed, voicedStart: elapsed, voicedSamples: 0, frames: this.preroll };
      this.preroll = [];
    }
    const chunk = this.chunk;
    if (chunk) {
      if (voiced) {
        this.lastVoiceEnd = elapsed + samples / samplesPerMillisecond;
        chunk.voicedSamples += samples;
      }
      chunk.frames.push(frame);
    } else {
      this.preroll.push(frame);
    }
  }

  tick(elapsed) {
    if (this.chunk && elapsed - this.lastVoiceEnd >= silenceTimeout) this.flush();
  }

  flush() {
    const chunk = this.chunk;
    this.chunk = undefined;
    this.preroll = [];
    if (!chunk || chunk.voicedSamples < minimumVoicedSamples) return;

    const frames = chunk.frames.filter(frame => frame.elapsed < this.lastVoiceEnd + padding);
    let bytes = 0;
    const buffers = [];
    for (const frame of frames) {
      const expected = Math.round((frame.elapsed - chunk.elapsed) * samplesPerMillisecond) * 2;
      if (expected > bytes) {
        buffers.push(Buffer.alloc(expected - bytes));
        bytes = expected;
      }
      buffers.push(frame.pcm);
      bytes += frame.pcm.length;
    }
    this.send({
      track: this.track.trackIdentifier, number: this.track.number, utterance: this.nextID(),
      elapsed: Math.floor(chunk.elapsed), end: Math.floor(chunk.elapsed + bytes / bytesPerMillisecond),
      voicedStart: Math.floor(chunk.voicedStart), voicedEnd: Math.floor(this.lastVoiceEnd),
      data: Buffer.concat(buffers, bytes).toString('base64'),
    });
  }
}
