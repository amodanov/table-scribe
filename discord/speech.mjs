const samplesPerMillisecond = 16;
const bytesPerMillisecond = samplesPerMillisecond * 2;
const frameSamples = 320;
const minimumVoicedSamples = 1280;
const updateBytes = 5_000 * bytesPerMillisecond;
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
      if (gap >= silenceTimeout
          || (voiced && gap >= interruptionGap && this.otherSpeakerSince(this.lastVoiceEnd))) this.flush(false);
    }

    if (!this.chunk) {
      this.preroll = this.preroll.filter(part => elapsed - part.elapsed <= padding);
      if (!voiced) {
        this.preroll.push({ pcm: Buffer.from(pcm), elapsed });
        return;
      }
      this.chunk = { elapsed: this.preroll[0]?.elapsed ?? elapsed, voicedStart: elapsed,
        voicedSamples: 0, buffers: [], bytes: 0, breakBefore: !!this.breakBefore };
      this.breakBefore = false;
      for (const part of this.preroll) this.add(part.pcm, part.elapsed);
      this.preroll = [];
    }
    const chunk = this.chunk;
    this.add(pcm, elapsed);
    if (voiced) {
      this.lastVoiceEnd = elapsed + samples / samplesPerMillisecond;
      chunk.voicedSamples += samples;
      // Send each sample once. Swift retains the overlapping recognition window.
      if (chunk.bytes >= updateBytes && chunk.voicedSamples >= minimumVoicedSamples) {
        const audio = Buffer.concat(chunk.buffers, chunk.bytes);
        this.publish(chunk, audio.subarray(0, updateBytes), false);
        chunk.elapsed += updateBytes / bytesPerMillisecond;
        chunk.bytes -= updateBytes;
        chunk.buffers = chunk.bytes ? [Buffer.from(audio.subarray(updateBytes))] : [];
      }
    }
  }

  add(pcm, elapsed) {
    const chunk = this.chunk;
    const expected = Math.round((elapsed - chunk.elapsed) * samplesPerMillisecond) * 2;
    if (expected > chunk.bytes) {
      chunk.buffers.push(Buffer.alloc(expected - chunk.bytes));
      chunk.bytes = expected;
    }
    chunk.buffers.push(Buffer.from(pcm));
    chunk.bytes += pcm.length;
  }

  tick(elapsed) {
    if (this.chunk && elapsed - this.lastVoiceEnd >= silenceTimeout) this.flush(false);
  }

  flush(forced = true) {
    if (forced) this.breakBefore = true;
    const chunk = this.chunk;
    this.chunk = undefined;
    this.preroll = [];
    if (!chunk || chunk.voicedSamples < minimumVoicedSamples) return;
    const limit = Math.round((this.lastVoiceEnd + padding - chunk.elapsed) * samplesPerMillisecond) * 2;
    // Even an empty tail closes a turn ending exactly on an update boundary.
    this.publish(chunk, Buffer.concat(chunk.buffers, chunk.bytes).subarray(0, limit), true);
  }

  publish(chunk, pcm, final) {
    const utterance = this.nextID();
    chunk.turnID ??= utterance;
    const end = Math.floor(chunk.elapsed + pcm.length / bytesPerMillisecond);
    this.send({
      track: this.track.trackIdentifier, number: this.track.number, utterance, turnID: chunk.turnID, final, breakBefore: chunk.breakBefore,
      elapsed: Math.floor(chunk.elapsed), end,
      voicedStart: Math.floor(chunk.voicedStart), voicedEnd: Math.min(end, Math.floor(this.lastVoiceEnd)),
      data: pcm.toString('base64'),
    });
  }
}
