import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { once } from 'node:events';
import { setTimeout as delay } from 'node:timers/promises';
import { createServer, KEEPALIVE_FRAME } from '../../relay/keepalive-relay.mjs';

// Starts an upstream server on an ephemeral port and a relay pointing at it.
async function withRelay(t, upstreamHandler, keepaliveMs = 50) {
  const upstream = http.createServer(upstreamHandler);
  upstream.listen(0, '127.0.0.1');
  await once(upstream, 'listening');
  t.after(async () => {
    upstream.close();
    await once(upstream, 'close');
  });

  const relay = createServer({
    upstream: `http://127.0.0.1:${upstream.address().port}`,
    keepaliveMs,
  });
  relay.listen(0, '127.0.0.1');
  await once(relay, 'listening');
  t.after(async () => {
    relay.close();
    await once(relay, 'close');
  });

  return relayPort(relay);
}

const relayPort = (relay) => relay.address().port;

// Performs one request through the relay and resolves with the raw response.
function request(port, { path = '/v1/chat/completions', method = 'POST', body = '{}', headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      { host: '127.0.0.1', port, path, method, headers },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks).toString('utf8') }));
        res.on('error', reject);
      },
    );
    req.on('error', reject);
    req.end(body);
  });
}

const stripKeepalives = (text) => text.split(KEEPALIVE_FRAME).join('');

test('SSE silence is filled with keepalive frames before the first byte', async (t) => {
  const payload = 'data: {"choices":[{"delta":{"content":"hi"}}]}\n\ndata: [DONE]\n\n';
  const port = await withRelay(t, async (req, res) => {
    res.writeHead(200, { 'content-type': 'text/event-stream' });
    // Real SSE servers flush headers immediately; without this Node holds
    // them until the first chunk and the silence window never opens.
    res.flushHeaders();
    await delay(200);
    res.write('data: {"choices":[{"delta":{"content":"hi"}}]}\n\n');
    await delay(200);
    res.end('data: [DONE]\n\n');
  }, 50);

  const r = await request(port);
  assert.equal(r.status, 200);
  // Payload survives byte-for-byte once the injected comments are removed.
  assert.equal(stripKeepalives(r.body), payload);
  // A keepalive landed before the first real chunk, and at least once more
  // between the two chunks (two silence windows).
  assert.ok(r.body.indexOf(KEEPALIVE_FRAME) < r.body.indexOf('data: {'));
  assert.ok(r.body.split(KEEPALIVE_FRAME).length - 1 >= 2);
});

test('fast SSE streams pass through with no injected frames', async (t) => {
  const payload = 'data: one\n\ndata: [DONE]\n\n';
  const port = await withRelay(t, (req, res) => {
    res.writeHead(200, { 'content-type': 'text/event-stream' });
    res.end(payload);
  }, 5000);

  const r = await request(port);
  assert.equal(r.body, payload);
  assert.ok(!r.body.includes(KEEPALIVE_FRAME));
});

test('non-stream responses keep status, headers and body byte-exact', async (t) => {
  const port = await withRelay(t, (req, res) => {
    res.writeHead(201, { 'content-type': 'application/json', 'x-upstream': 'yes' });
    res.end('{"ok":true}');
  });

  const r = await request(port);
  assert.equal(r.status, 201);
  assert.equal(r.headers['x-upstream'], 'yes');
  assert.equal(r.headers['content-type'], 'application/json');
  assert.equal(r.body, '{"ok":true}');
});

test('method, path, query and body are forwarded verbatim', async (t) => {
  const port = await withRelay(t, (req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ method: req.method, url: req.url, body: Buffer.concat(chunks).toString('utf8') }));
    });
  });

  const r = await request(port, { path: '/v1/messages?beta=true', method: 'POST', body: '{"model":"x"}' });
  const echoed = JSON.parse(r.body);
  assert.equal(echoed.method, 'POST');
  assert.equal(echoed.url, '/v1/messages?beta=true');
  assert.equal(echoed.body, '{"model":"x"}');
});

test('a dead upstream yields a 502 JSON error instead of a hang', async (t) => {
  // Point the relay at a port nothing listens on: the connect is refused.
  const dead = createServer({ upstream: 'http://127.0.0.1:1', keepaliveMs: 50 });
  dead.listen(0, '127.0.0.1');
  await once(dead, 'listening');
  t.after(async () => {
    dead.close();
    await once(dead, 'close');
  });

  const r = await request(dead.address().port, { body: '{}' });
  assert.equal(r.status, 502);
  assert.match(r.body, /relay_upstream_error/);
});

test('keepalive is not injected mid-event when a JSON data line is split across chunks', async (t) => {
  const part1 = 'data: {"choices":[{"delta":';
  const part2 = '{"content":"ok"}}]}\n\n';
  const port = await withRelay(t, async (req, res) => {
    res.writeHead(200, { 'content-type': 'text/event-stream' });
    res.flushHeaders();
    res.write(part1);
    await delay(150);
    res.write(part2);
    await delay(150);
    res.end('data: [DONE]\n\n');
  }, 50);

  const r = await request(port);
  assert.equal(r.status, 200);
  // The split JSON line must remain intact (no keepalive comment inserted between part1 and part2).
  assert.ok(r.body.includes(part1 + part2));
  // After the event boundary (\n\n), keepalive resumes normally.
  assert.ok(r.body.includes(KEEPALIVE_FRAME));
});
