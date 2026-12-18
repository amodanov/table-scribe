import { once } from 'node:events';
import { mkdirSync, renameSync, rmdirSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { createInterface } from 'node:readline';
import { ChannelType, Client, Events, GatewayIntentBits, PermissionFlagsBits } from 'discord.js';
import { entersState, joinVoiceChannel, VoiceConnectionDisconnectReason, VoiceConnectionStatus } from '@discordjs/voice';
import { Track } from './track.mjs';
import { Speech } from './speech.mjs';

const directory = process.argv[2];
const lines = createInterface({ input: process.stdin, crlfDelay: Infinity });
const input = lines[Symbol.asyncIterator]();
const stop = new AbortController();
const client = new Client({ intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildVoiceStates] });
const send = (kind, message = '', fields = {}) => console.log(JSON.stringify({ kind, message, ...fields }));
const tracks = new Map();
const subscriptions = new Map();
const warnings = new Set();
let token;
let partyName, campaignID;
let startedAt;
let connection;
let failure;
let pauseStarted;
let pausedFor = 0;
const clock = () => (pauseStarted ?? performance.now()) - pausedFor;
let activityTimer;
let utterance = 0;
const excluded = new Set();
const fragments = new Map();
const meters = new Map();
const meterBytes = 2048; // 64 ms of PCM16/16 kHz, the RunVoice spectrum window.

function publishMeter(id, pcm, elapsed) {
  const meter = meters.get(id) ?? { pcm: Buffer.alloc(meterBytes), sent: -Infinity };
  meters.set(id, meter);
  const tail = pcm.subarray(-meterBytes);
  meter.pcm.copyWithin(0, tail.length);
  tail.copy(meter.pcm, meterBytes - tail.length);
  if (elapsed - meter.sent >= 70 && process.stdout.writableLength < 1_000_000) {
    meter.sent = elapsed;
    send('audio', '', { id, data: meter.pcm.toString('base64') });
  }
}

async function readCommands() {
  try {
    for await (const line of input) {
      let command;
      try { command = JSON.parse(line); } catch { continue; }
      if (command.kind === 'pause') {
        if (command.paused && pauseStarted === undefined) {
          meters.clear();
          pauseStarted = performance.now();
          for (const speech of fragments.values()) speech.flush();
        } else if (!command.paused && pauseStarted !== undefined) {
          pausedFor += performance.now() - pauseStarted;
          pauseStarted = undefined;
        }
        send('pause', '', { paused: pauseStarted !== undefined });
      }
      if (command.kind === 'include' && typeof command.id === 'string') {
        if (command.included) excluded.delete(command.id);
        else {
          excluded.add(command.id);
          meters.delete(command.id);
          fragments.get(command.id)?.flush();
        }
      }
    }
  } finally { stop.abort(); }
}

function interrupted(message) {
  failure ??= message;
  stop.abort();
}

function describe(error) {
  const message = error instanceof Error ? error.message : String(error);
  return token ? message.replaceAll(token, '[токен скрыт]') : message;
}

function warnOnce(category, message) {
  if (warnings.has(category)) return;
  warnings.add(category);
  send('warning', message);
}

function connectionError(category, error) {
  const message = describe(error);
  if (startedAt) warnOnce(category, message);
  else interrupted(message);
}

function observeRecovery(connection, channel, label) {
  let deadline;
  let retry;
  const clear = () => {
    clearTimeout(deadline);
    clearInterval(retry);
    deadline = undefined;
    retry = undefined;
  };
  stop.signal.addEventListener('abort', clear, { once: true });
  connection.on('stateChange', (_, state) => {
    if (stop.signal.aborted) return;
    if (state.status === VoiceConnectionStatus.Ready) {
      if (deadline) send('recording', label);
      clear();
      return;
    }
    if (state.status === VoiceConnectionStatus.Destroyed) {
      interrupted('Голосовое соединение с Discord закрыто.');
      return;
    }
    if (deadline) return;
    send('reconnecting', 'Восстанавливаем голосовое соединение с Discord…');
    deadline = setTimeout(() => interrupted('Не удалось восстановить голосовое соединение с Discord.'), 20_000);
    retry = setInterval(() => {
      const current = connection.state;
      const botChannel = channel.guild.voiceStates.cache.get(client.user.id)?.channelId;
      if (current.status === VoiceConnectionStatus.Disconnected
           && current.reason === VoiceConnectionDisconnectReason.AdapterUnavailable && botChannel === channel.id) {
        connection.rejoin();
      }
    }, 2_000);
  });
}

async function findChannel(id) {
  if (!id) throw new Error('Выберите голосовой канал Discord.');
  const channel = await client.channels.fetch(id).catch(error => {
    if (error.code === 10003 || error.code === 50001 || error.code === 50013) return null;
    throw error;
  });
  if (channel?.type !== ChannelType.GuildVoice
      || !channel.permissionsFor(client.user)?.has([PermissionFlagsBits.ViewChannel, PermissionFlagsBits.Connect])) {
    throw new Error('Канал недоступен. Обновите список голосовых каналов на главном экране.');
  }
  return channel;
}

try {
  const first = await input.next();
  if (!first.done) {
    const config = JSON.parse(first.value);
    ({ token, partyName, campaignID } = config);
    const minimumDbfs = Number.isFinite(config.minimumDbfs) ? Math.min(-20, Math.max(-70, config.minimumDbfs)) : -55;
    process.once('SIGTERM', () => stop.abort());
    process.once('SIGINT', () => stop.abort());
    void readCommands().catch(error => interrupted(describe(error)));
    client.on(Events.Error, error => connectionError('gateway', error));

    const loggedIn = once(client, Events.ClientReady, { signal: AbortSignal.any([stop.signal, AbortSignal.timeout(20_000)]) });
    await Promise.all([loggedIn, client.login(token)]);
    const channel = await findChannel(config.channelID);
    stop.signal.throwIfAborted();
    connection = joinVoiceChannel({
      channelId: channel.id,
      guildId: channel.guild.id,
      adapterCreator: channel.guild.voiceAdapterCreator,
      selfDeaf: false,
      selfMute: true,
    });
    connection.on('error', error => connectionError('voice', error));
    await entersState(connection, VoiceConnectionStatus.Ready, AbortSignal.any([stop.signal, AbortSignal.timeout(20_000)]));
    stop.signal.throwIfAborted();
    mkdirSync(directory, { mode: 0o700 });
    startedAt = new Date();
    const started = clock();

    const subscribe = member => {
      if (!member || member.user.bot || subscriptions.has(member.id) || stop.signal.aborted) return;
      const stream = connection.receiver.subscribe(member.id);
      subscriptions.set(member.id, stream);
      let failed = false;
      stream.on('data', packet => {
        if (stop.signal.aborted || pauseStarted !== undefined || excluded.has(member.id)) return;
        try {
          const elapsed = clock() - started;
          let track = tracks.get(member.id);
          if (!track) {
            if (tracks.size >= 256) throw new Error('Достигнут предел числа дорожек в записи.');
            track = new Track(directory, tracks.size + 1, member.id, member.displayName, elapsed);
            tracks.set(member.id, track);
          }
          if (!track.append(packet, elapsed, (pcm, trackElapsed) => {
            publishMeter(member.id, pcm, elapsed);
            if (!fragments.has(member.id)) {
              fragments.set(member.id, new Speech(
                track.info, () => ++utterance, fragment => send('speech', '', fragment), minimumDbfs,
                since => {
                  for (const [id, speech] of fragments) {
                    if (id !== member.id && speech.lastVoiceEnd > since) return true;
                  }
                  return false;
                },
              ));
            }
            fragments.get(member.id).append(pcm, trackElapsed);
          })) {
            warnOnce('packet', 'Пропущен некорректный пакет Opus. Запись продолжается.');
          }
        } catch (error) { interrupted(`Ошибка записи дорожки: ${describe(error)}`); }
      });
      stream.on('error', error => {
        failed = true;
        warnOnce('stream', `Входящая дорожка Discord прервана: ${describe(error)}`);
      });
      stream.once('close', () => {
        if (subscriptions.get(member.id) !== stream) return;
        subscriptions.delete(member.id);
        if (failed) subscribe(channel.members.get(member.id));
      });
    };

    const reportMember = voiceState => {
      const member = voiceState?.member;
      if (!member || member.user.bot) return;
      send('participant', '', { id: member.id, name: member.displayName,
        muted: Boolean(voiceState.mute), present: voiceState.channelId === channel.id });
    };
    activityTimer = setInterval(() => {
      for (const speech of fragments.values()) speech.tick(clock() - started);
    }, 100);

    const channelLabel = `${channel.guild.name}  ›  ${channel.name}`;
    observeRecovery(connection, channel, channelLabel);
    connection.receiver.speaking.on('start', id => subscribe(channel.members.get(id)));
    client.on(Events.VoiceStateUpdate, (previous, current) => {
      if (current.id === client.user.id && previous.channelId === channel.id && current.channelId !== channel.id) {
        interrupted('Бот отключён от выбранного голосового канала Discord.');
        return;
      }
      if (previous.channelId === channel.id && current.channelId !== channel.id) {
        fragments.get(current.id)?.flush();
        meters.delete(current.id);
        subscriptions.get(current.id)?.destroy();
        subscriptions.delete(current.id);
      }
      if (previous.channelId === channel.id || current.channelId === channel.id) reportMember(current);
      if (current.channelId === channel.id) subscribe(current.member);
    });
    send('recording', channelLabel);
    for (const member of channel.members.values()) {
      reportMember(member.voice);
      subscribe(member);
    }
    if (!stop.signal.aborted) await new Promise(resolve => stop.signal.addEventListener('abort', resolve, { once: true }));
  }
} catch (error) {
  if (!stop.signal.aborted || failure) {
    failure ??= error.name === 'AbortError' || error.name === 'TimeoutError'
      ? 'Discord не подтвердил подключение вовремя.' : describe(error);
  }
} finally {
  stop.abort();
  clearInterval(activityTimer);
  if (connection && connection.state.status !== VoiceConnectionStatus.Destroyed) connection.destroy();
  lines.close();
  process.stdin.pause();
  await client.destroy();
}

if (startedAt) {
  for (const speech of fragments.values()) speech.flush();
  const completed = [];
  for (const track of tracks.values()) {
    try {
      const info = track.close();
      if (info) completed.push(info);
    } catch (error) { failure ??= describe(error); }
  }
  if (completed.length) {
    const date = value => value.toISOString().replace(/\.\d{3}Z$/, 'Z');
    const manifest = {
      id: basename(directory), startedAt: date(startedAt), endedAt: date(new Date()),
      source: 'discord', partyName, campaignID, interrupted: Boolean(failure), tracks: completed, pauses: [],
      interruptionReason: failure,
    };
    try {
      const temporary = join(directory, 'session.json.tmp');
      writeFileSync(temporary, JSON.stringify(manifest), { mode: 0o600, flag: 'wx' });
      renameSync(temporary, join(directory, 'session.json'));
      send('speechComplete', '', { utterance });
    } catch (error) { failure ??= describe(error); }
  } else {
    try { rmdirSync(directory); } catch { /* Leave any partially written audio recoverable. */ }
    failure ??= 'Discord не передал аудио для сохранения.';
  }
}

if (failure) {
  send('error', failure);
  process.exitCode = 1;
}
