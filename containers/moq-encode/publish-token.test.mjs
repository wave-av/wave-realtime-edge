// The live relay refuses a publisher without a join token. Each participant's track needs its own, and the gateway gives one
// out only for names of a-z, 0-9 and -, up to 64 characters. Stand-ins replace the gateway, the relay and ffmpeg.
import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnParticipant } from './participant.mjs';
import { defaultSession } from './session.mjs';

const KEY = 'test-key';
const NAME = /^[a-z0-9-]{1,64}$/;
const dir = mkdtempSync(join(tmpdir(), 'moq-encode-'));
const STAND_INS = 'data:text/javascript,' + encodeURIComponent(`
  import { appendFileSync } from 'node:fs';
  const note = (entry) => appendFileSync(process.env.CALLS, JSON.stringify(entry) + '\\n');
  globalThis.fetch = async (url, { method, headers }) => {
    note({ method, url: String(url), authorization: headers.authorization });
    new Headers(headers); // refuses a malformed key, as the real fetch does
    await new Promise((resolve) => setTimeout(resolve, Number(process.env.GATEWAY_DELAY_MS)));
    const [, ns, track] = String(url).match(/publish\\/([^/]+)\\/([^/]+)$/);
    const status = Number(process.env.GATEWAY_STATUS);
    return { ok: status === 200, status, json: async () => ({ relayWsUrl: 'wss://moq.wave.online/v1/publish/' + ns + '/' + track, joinToken: 'for-' + track }) };
  };
  globalThis.WebSocket = class extends EventTarget {
    constructor(url) { super(); note({ socket: String(url) }); setTimeout(() => this.dispatchEvent(new Event('open'))); }
    close() {}
    answer(hex) { setTimeout(() => this.dispatchEvent(new MessageEvent('message', { data: new Uint8Array(Buffer.from(hex, 'hex')).buffer })), Number(process.env.RELAY_DELAY_MS)); }
    send(bytes) {
      const hex = Buffer.from(bytes).toString('hex');
      if (hex.startsWith('00af00')) this.answer(hex);         // SETUP
      if (hex.startsWith('0006')) this.answer('0007000101');  // PUBLISH_NAMESPACE: REQUEST_OK
    }
  };`);
writeFileSync(join(dir, 'ffmpeg'), '#!/bin/sh\necho "{\\"ffmpegKey\\":\\"$WAVE_MOQ_TOKEN\\"}" >> "$CALLS"\nexec cat > /dev/null\n', { mode: 0o755 });
for (const name of Object.keys(process.env)) if (name.startsWith('WAVE_MOQ_')) delete process.env[name];
// What the Worker hands to the container (src/encoders/moq-publish-container.ts).
Object.assign(process.env, { WAVE_MOQ_JOIN: '1', WAVE_MOQ_TOKEN: KEY, NODE_OPTIONS: `--import=${STAND_INS}`, PATH: `${dir}:${process.env.PATH}` });

let runs = 0;
async function publish(uids, { status = 200, delay = 0, relayDelay = 0, until, frames = 1, spawn = spawnParticipant }) {
  process.env.CALLS = join(dir, `calls-${++runs}`);
  process.env.GATEWAY_STATUS = String(status);
  process.env.GATEWAY_DELAY_MS = String(delay);
  process.env.RELAY_DELAY_MS = String(relayDelay);
  writeFileSync(process.env.CALLS, '');
  const calls = () => readFileSync(join(dir, `calls-${runs}`), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
  const logs = [];
  const participants = uids.map((uid) => spawn(uid, 'default:Meeting_1', (line) => logs.push(line)));
  try {
    for (let i = 0; i < 400 && !until(calls(), logs); i++) {
      if (i < frames) for (const p of participants) p.writeVideo(Buffer.from([1]));
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    return { calls: calls(), logs, callsNow: calls };
  } finally { await Promise.all(participants.map((p) => p.stop())); }
}
const started = (count) => (calls) => calls.filter((c) => 'ffmpegKey' in c).length === count;

test('every participant publishes with a token for its own track', async () => {
  const { calls } = await publish(['101', '102'], { until: started(2) });
  const asked = calls.filter((c) => c.method).sort((a, b) => a.url.localeCompare(b.url));
  assert.deepEqual(asked.map((c) => [c.method, c.authorization, c.url.split('/').pop()]), [['POST', `Bearer ${KEY}`, 'v-101'], ['POST', `Bearer ${KEY}`, 'v-102']]);
  const ns = asked[0].url.split('/').at(-2);
  assert.match(ns, NAME);
  assert.deepEqual(calls.filter((c) => c.socket).map((c) => c.socket).sort(), [
    `wss://moq.wave.online/v1/publish/${ns}/v-101?join=for-v-101`, `wss://moq.wave.online/v1/publish/${ns}/v-102?join=for-v-102`,
  ]);
});

test('names the gateway refuses are replaced, and stay different', async () => {
  const { calls } = await publish(['User_1', 'user_1'], { until: started(2) });
  const tracks = calls.filter((c) => c.method).map((c) => c.url.split('/').pop());
  for (const track of tracks) assert.match(track, NAME);
  assert.equal(new Set(tracks).size, 2);
});

test('ffmpeg does not get the key, for video or audio', async () => {
  const both = (...args) => {
    const p = spawnParticipant(...args);
    return { stop: p.stop, writeVideo(frame) { p.writeVideo(frame); p.writeAudio(frame); } };
  };
  const { calls } = await publish(['101'], { until: started(2), spawn: both });
  assert.deepEqual(calls.filter((c) => 'ffmpegKey' in c), [{ ffmpegKey: '' }, { ffmpegKey: '' }]);
  assert.deepEqual(calls.filter((c) => c.method).map((c) => c.url.split('/').pop()).sort(), ['a-101', 'v-101']);
});

test('a participant who leaves while the token is pending does not start publishing', async () => {
  const { callsNow, logs } = await publish(['101'], { delay: 700, until: (calls) => calls.some((c) => c.method) });
  await new Promise((resolve) => setTimeout(resolve, 1500));
  assert.deepEqual(callsNow().filter((c) => !c.method), []);
  assert.deepEqual(logs, []);
});

test('a participant who leaves just as the publisher is ready does not start ffmpeg', async () => {
  const { callsNow } = await publish(['101'], { relayDelay: 300, until: (calls) => {
    if (!calls.some((c) => c.socket)) return false;
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1500); // "ready" arrives while the server is busy
    return true;
  } });
  await new Promise((resolve) => setTimeout(resolve, 1000));
  assert.deepEqual(callsNow().filter((c) => 'ffmpegKey' in c), []);
});

test('a malformed key does not reach the log', async () => {
  process.env.WAVE_MOQ_TOKEN = 'secret-start\nsecret-end\n';
  try {
    const { logs } = await publish(['101'], { until: (_calls, log) => log.length > 0 });
    assert.match(logs[0], /join exchange/);
    assert.doesNotMatch(logs[0], /secret-/);
  } finally { process.env.WAVE_MOQ_TOKEN = KEY; }
});

test('the server writes a refused token to its log, without the key', async (t) => {
  const written = t.mock.method(console, 'error', () => {});
  const lines = () => written.mock.calls.map((c) => c.arguments.join(' '));
  const ws = new EventEmitter();
  defaultSession.attach(ws, 'meeting-1');
  const session = () => ({ stop: async () => ws.emit('close'), writeVideo: () => ws.emit('message', Buffer.from([1, 3, 49, 48, 49, 0, 0, 0, 0, 0, 0, 0, 1, 1])) });
  await publish(['101'], { status: 403, until: () => lines().length > 0, spawn: session });
  assert.equal(lines().length, 1);
  assert.match(lines()[0], /uid=101.*HTTP 403/s);
  assert.ok(!lines()[0].includes(KEY));
});

test('after a refused token it does not ask again with every frame', async () => {
  let refusedAt;
  const { calls, logs } = await publish(['101'], { status: 403, frames: 400, until: (_calls, log) => {
    if (log.length) refusedAt ??= Date.now();
    return Date.now() - refusedAt > 1500;
  } });
  assert.equal(calls.filter((c) => c.method).length, 1);
  assert.equal(logs.length, 1);
  assert.match(logs[0], /HTTP 403/);
  assert.ok(!logs[0].includes(KEY));
});
