import { once } from 'node:events';
import { readFileSync } from 'node:fs';
import { setTimeout as delay } from 'node:timers/promises';
import { ChannelType, Client, Events, GatewayIntentBits, PermissionFlagsBits } from 'discord.js';
import { entersState, joinVoiceChannel, VoiceConnectionStatus } from '@discordjs/voice';

const token = readFileSync(0, 'utf8').trim();
if (!token) {
  console.error('Введите токен бота.');
  process.exit(1);
}

const client = new Client({ intents: [GatewayIntentBits.Guilds, GatewayIntentBits.GuildVoiceStates] });
const stop = new AbortController();
const silencePacket = Buffer.from([0xf8, 0xff, 0xfe]);
const tracks = new Map();
const subscriptions = new Map();
let connection;

function showError(error) {
  const message = error instanceof Error ? error.message : String(error);
  console.error(message.replaceAll(token, '[токен скрыт]'));
}

async function findChannel(id) {
  const channels = id
    ? [await client.channels.fetch(id)]
    : (await Promise.all(client.guilds.cache.map(guild => guild.channels.fetch())))
        .flatMap(collection => [...collection.values()]);
  const available = channels.filter(channel => channel?.type === ChannelType.GuildVoice
    && channel.permissionsFor(client.user)?.has([PermissionFlagsBits.ViewChannel, PermissionFlagsBits.Connect]));

  if (available.length === 1) return available[0];
  if (!available.length) throw new Error('Не найден голосовой канал, доступный боту для подключения.');
  const choices = available.map(channel => `  ${channel.guild.name} → ${channel.name}: ${channel.id}`);
  throw new Error(`Укажите ID голосового канала после --:\n${choices.join('\n')}`);
}

function report() {
  const active = [...tracks.values()].filter(track => track.packets > 0);
  for (const track of active) console.log(`${track.id}: ${track.packets} аудиопакетов`);

  for (const [index, first] of active.entries()) {
    for (const second of active.slice(index + 1)) {
      const overlap = [...first.intervals].filter(interval => second.intervals.has(interval)).length;
      if (overlap >= 3) {
        console.log(`Получены отдельные потоки ${first.id} и ${second.id}: совпадение в ${overlap} интервалах по 250 мс.`);
        return;
      }
    }
  }

  console.error('Одновременный приём двух потоков не подтверждён. Повторите тест и говорите одновременно несколько секунд.');
  process.exitCode = 2;
}

try {
  process.on('SIGINT', () => stop.abort());
  const ready = once(client, Events.ClientReady, { signal: AbortSignal.any([stop.signal, AbortSignal.timeout(20_000)]) });
  await Promise.all([ready, client.login(token)]);
  const channel = await findChannel(process.argv[2]);
  connection = joinVoiceChannel({
    channelId: channel.id,
    guildId: channel.guild.id,
    adapterCreator: channel.guild.voiceAdapterCreator,
    selfDeaf: false,
    selfMute: true,
  });
  connection.on('error', error => {
    showError(error);
    process.exitCode = 1;
    stop.abort();
  });
  await entersState(connection, VoiceConnectionStatus.Ready, AbortSignal.any([stop.signal, AbortSignal.timeout(20_000)]));
  const started = performance.now();

  const subscribe = member => {
    if (!member || member.user.bot || subscriptions.has(member.id)) return;
    const stream = connection.receiver.subscribe(member.id);
    subscriptions.set(member.id, stream);
    const track = tracks.get(member.id) ?? { id: member.id, packets: 0, intervals: new Set() };
    tracks.set(member.id, track);
    stream.on('data', packet => {
      if (packet.equals(silencePacket)) return;
      track.packets += 1;
      track.intervals.add(Math.floor((performance.now() - started) / 250));
    });
    stream.on('error', showError);
    stream.once('close', () => {
      if (subscriptions.get(member.id) === stream) subscriptions.delete(member.id);
    });
  };

  connection.receiver.speaking.on('start', id => subscribe(channel.members.get(id)));
  client.on(Events.VoiceStateUpdate, (previous, current) => {
    if (previous.channelId === channel.id && current.channelId !== channel.id) {
      subscriptions.get(current.id)?.destroy();
      subscriptions.delete(current.id);
    }
    if (current.channelId === channel.id) subscribe(current.member);
  });
  for (const member of channel.members.values()) subscribe(member);

  console.log(`Бот подключился: ${channel.guild.name} → ${channel.name}.`);
  console.log('Говорите по очереди, затем одновременно несколько секунд. Тест завершится через 45 секунд.');
  await delay(45_000, undefined, { signal: stop.signal }).catch(error => {
    if (!stop.signal.aborted) throw error;
  });
  if (!process.exitCode) report();
} catch (error) {
  showError(error);
  process.exitCode = 1;
} finally {
  if (connection && connection.state.status !== VoiceConnectionStatus.Destroyed) connection.destroy();
  await client.destroy();
}
