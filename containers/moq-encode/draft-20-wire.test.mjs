// The client must speak the relay's MoQ draft 20. A fake WebSocket stands in for the relay, so no port is
// opened. The bytes are written out here on purpose: the codec cannot confirm its own mistakes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const STRAND = fileURLToPath(new URL('./moq-strand.mjs', import.meta.url));
const FAKE_RELAY = 'data:text/javascript,' + encodeURIComponent(`
  globalThis.WebSocket = class extends EventTarget {
    constructor() { super(); setTimeout(() => this.dispatchEvent(new Event('open'))); }
    close() {}
    answer(hex) { setTimeout(() => this.dispatchEvent(new MessageEvent('message', { data: new Uint8Array(Buffer.from(hex, 'hex')).buffer }))); }
    send(bytes) {
      const hex = Buffer.from(bytes).toString('hex');
      process.stderr.write('SENT ' + hex + '\\n');
      if (hex.startsWith('00af00')) this.answer(hex);             // SETUP
      if (hex.startsWith('0006')) this.answer('0007000101');      // PUBLISH_NAMESPACE: REQUEST_OK
      if (hex.startsWith('0003')) { this.answer('000400020100'); setTimeout(() => this.answer('01080100000003010203'), 50); }
    }
  };`);

/** Run the client until its output holds what the test waits for, then return everything it wrote. */
async function run(mode, { input, until }) {
  const env = { ...process.env };
  for (const name of Object.keys(env)) if (name.startsWith('WAVE_MOQ_')) delete env[name];
  const client = spawn(process.execPath, ['--import', FAKE_RELAY, STRAND, mode, 'ns', 't'], { env });
  let err = '', out = Buffer.alloc(0);
  try {
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('timed out: ' + err)), 8000);
      const check = () => { if (until({ err, out })) { clearTimeout(timer); resolve(); } };
      client.stderr.on('data', (d) => { err += d; if (input && err.includes('MOQ_STRAND_READY')) { client.stdin.write(input); input = undefined; } check(); });
      client.stdout.on('data', (d) => { out = Buffer.concat([out, d]); check(); });
      client.on('exit', (code) => { clearTimeout(timer); reject(new Error('ended with ' + code + ': ' + err)); });
    });
  } finally { client.removeAllListeners('exit'); client.kill('SIGKILL'); }
  return { sent: err.split('\n').filter((l) => l.startsWith('SENT ')).map((l) => l.slice(5)), out };
}

test('a subscribe request ends with the parameter count, and a received unit is read', async () => {
  const { sent, out } = await run('sub', { until: ({ out }) => out.length >= 7 });
  // control, SUBSCRIBE, length 8, request 1, one namespace field "ns", track "t", 0 parameters
  assert.equal(sent[1], '00' + '03' + '0008' + '01' + '01026e73' + '0174' + '00');
  assert.equal(out.toString('hex'), '00000003010203');
});

test('a sent unit starts with its type byte', async () => {
  const { sent } = await run('pub', { input: Buffer.from('00000003010203', 'hex'), until: ({ err }) => /SENT 01/.test(err) });
  // object, type 0x08 (default priority), alias 0, group 0, object 0, status normal, length 3, payload
  assert.equal(sent.at(-1), '01' + '08' + '00' + '00' + '00' + '00' + '03' + '010203');
});
