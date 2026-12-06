#!/usr/bin/env node
// VibesDeGoGo! — keep-alive SSE relay.
//
// A tiny dependency-free HTTP relay that sits between a coding-agent CLI
// (codex, claude, or anything else speaking HTTP/SSE) and a local model
// server (e.g. LM Studio's server). Its only job is to keep the connection
// alive while the upstream model thinks: when a streaming response goes
// silent for longer than KEEPALIVE_MS, the relay injects an SSE comment
// line (`: vdgg-keepalive`) so the client's idle timeout never fires.
//
// SSE comments are ignored by every conformant SSE parser (the OpenAI and
// Anthropic SDK parsers included), and this relay does not rewrite any
// payload bytes — so it works in front of any OpenAI- or
// Anthropic-compatible upstream without translating anything. Pair it
// with a translation proxy (e.g. mightyCode's anthropic_proxy.py) when
// the CLI and the upstream speak different dialects.
//
// Usage:
//   UPSTREAM=http://127.0.0.1:1234 PORT=8077 node relay/keepalive-relay.mjs
//
// Environment:
//   PORT          relay listen port (default 8077)
//   UPSTREAM      upstream base URL (default http://127.0.0.1:1234)
//   KEEPALIVE_MS  silence threshold in ms before a ping (default 5000)
//   RELAY_LOG     set to 1 to log one line per request to stderr
import http from 'node:http';
import process from 'node:process';
import { pathToFileURL } from 'node:url';

const PORT = Number(process.env.PORT) || 8077;
const UPSTREAM = process.env.UPSTREAM || 'http://127.0.0.1:1234';
const KEEPALIVE_MS = Number(process.env.KEEPALIVE_MS) || 5000;
const LOG = process.env.RELAY_LOG === '1';

export const KEEPALIVE_FRAME = ': vdgg-keepalive\n\n';

// Hop-by-hop headers must not be forwarded; Node manages the rest.
const DROP_HEADERS = new Set([
  'host', 'connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization',
  'te', 'trailer', 'transfer-encoding', 'upgrade', 'content-length',
]);

function log(...args) {
  if (LOG) console.error('[relay]', ...args);
}

// Forwards one request to `upstream` and streams the response back.
// When the response is an event-stream, every KEEPALIVE_MS of upstream
// silence writes an SSE comment; real bytes are forwarded verbatim.
function forward(req, res, upstream, keepaliveMs) {
  const target = new URL(req.url, upstream);
  const upstreamReq = http.request(
    {
      method: req.method,
      protocol: target.protocol,
      hostname: target.hostname,
      port: target.port,
      path: `${target.pathname}${target.search}`,
      headers: Object.fromEntries(
        Object.entries(req.headers).filter(([name]) => !DROP_HEADERS.has(name.toLowerCase())),
      ),
    },
    (upstreamRes) => {
      const isStream = String(upstreamRes.headers['content-type'] || '').includes('text/event-stream');
      const headers = Object.fromEntries(
        Object.entries(upstreamRes.headers).filter(([name]) => !DROP_HEADERS.has(name.toLowerCase())),
      );
      res.writeHead(upstreamRes.statusCode ?? 502, headers);
      if (isStream) res.flushHeaders();

      // Track whether the stream is currently at a safe SSE event boundary
      // (before any payload byte, or immediately after \n\n / \r\n\r\n) so we
      // never inject a comment mid-line and corrupt a split JSON data frame.
      let tail = '';
      let atEventBoundary = true;
      let timer = null;
      const stopTimer = () => {
        if (timer) clearTimeout(timer);
        timer = null;
      };
      const armTimer = () => {
        stopTimer();
        timer = setTimeout(() => {
          if (!res.writableEnded && !res.destroyed) {
            if (atEventBoundary) res.write(KEEPALIVE_FRAME);
            armTimer();
          }
        }, keepaliveMs);
      };

      upstreamRes.on('data', (chunk) => {
        stopTimer();
        if (isStream) {
          tail = (tail + chunk.toString('utf8')).slice(-4);
          atEventBoundary = tail.endsWith('\n\n') || tail.endsWith('\r\n\r\n');
        }
        if (!res.write(chunk)) upstreamRes.pause();
        if (isStream) armTimer();
      });
      res.on('drain', () => upstreamRes.resume());
      upstreamRes.on('end', () => {
        stopTimer();
        res.end();
      });
      upstreamRes.on('error', (error) => {
        stopTimer();
        log('upstream stream error:', error.message);
        res.destroy();
      });
      // IncomingMessage emits 'close' after a normal completion too, so only
      // tear down when the client request was cut short (a real abort).
      req.on('close', () => {
        if (req.complete) return;
        stopTimer();
        if (!upstreamRes.readableEnded) upstreamRes.destroy();
      });
      // The common failure mode is the client vanishing mid-stream: the
      // response closes before it ended, so drop the upstream stream too.
      res.on('close', () => {
        if (res.writableEnded) return;
        stopTimer();
        if (!upstreamRes.readableEnded) upstreamRes.destroy();
      });
      if (isStream) armTimer();
    },
  );

  upstreamReq.on('error', (error) => {
    log('upstream error:', error.message);
    if (!res.headersSent) {
      res.writeHead(502, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ error: { type: 'relay_upstream_error', message: error.message } }));
    } else {
      res.destroy();
    }
  });

  // The client going away must tear the upstream request down too — but a
  // plain 'close' also fires after a fully-read request, so check for an
  // abort explicitly.
  req.on('close', () => {
    if (!req.complete) upstreamReq.destroy();
  });
  req.pipe(upstreamReq);
}

export function createServer({ upstream = UPSTREAM, keepaliveMs = KEEPALIVE_MS } = {}) {
  return http.createServer((req, res) => {
    log(req.method, req.url);
    forward(req, res, upstream, keepaliveMs);
  });
}

const invokedDirectly = process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url;

if (invokedDirectly) {
  createServer().listen(PORT, '127.0.0.1', () => {
    log(`listening on 127.0.0.1:${PORT} -> ${UPSTREAM} (ping after ${KEEPALIVE_MS}ms of SSE silence)`);
  });
}
