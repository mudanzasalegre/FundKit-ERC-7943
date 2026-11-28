import http from 'node:http';
import { timingSafeEqual, randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { FundKitClient, createProvider, exactKeys, toJSON, validateDeployment, gasPolicyFromEnvironment } from '../sdk/src/index.js';

const USER_ACTIONS = new Set(['approveAsset', 'approveShares', 'deposit', 'redeem', 'requestDeposit', 'requestRedeem', 'cancelDeposit', 'cancelRedeem', 'claimCanceledDeposit', 'claimCanceledRedeem', 'transfer', 'claimYield']);
class HttpError extends Error { constructor(status, code) { super(code); this.status = status; } }

function tokenMatches(received, expected) {
  if (!expected) return true;
  if (typeof received !== 'string' || received.length > 1024) return false;
  const a = Buffer.from(received), b = Buffer.from(`Bearer ${expected}`);
  return a.length === b.length && timingSafeEqual(a, b);
}

async function jsonBody(req, limit) {
  if ((req.headers['content-type'] ?? '').split(';')[0].trim().toLowerCase() !== 'application/json') throw new HttpError(415, 'json_content_type_required');
  if (req.headers['content-encoding'] && req.headers['content-encoding'] !== 'identity') throw new HttpError(415, 'compressed_body_not_supported');
  const declared = req.headers['content-length'];
  if (declared && (!/^\d+$/.test(declared) || Number(declared) > limit)) throw new HttpError(413, 'body_too_large');
  let size = 0; const chunks = [];
  for await (const chunk of req) {
    size += chunk.length;
    if (size > limit) throw new HttpError(413, 'body_too_large');
    chunks.push(chunk);
  }
  try { return JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { throw new HttpError(400, 'invalid_json'); }
}

/** Read-only and unsigned-payload HTTP API. No private keys, signing, sending, RPC forwarding or arbitrary contract calls. */
export function createApiServer({ clients, token = '', allowedOrigins = [], rateLimit = 60, windowMs = 60000, maxBodyBytes = 16384, timeoutMs = 10000, maxActive = 64, maxRateBuckets = 10000, log = () => {} }) {
  if (!(clients instanceof Map) || !clients.size) throw new TypeError('At least one configured fund client is required');
  for (const n of [rateLimit, windowMs, maxBodyBytes, timeoutMs, maxActive, maxRateBuckets]) if (!Number.isSafeInteger(n) || n <= 0) throw new TypeError('API limits must be positive safe integers');
  if (token && (typeof token !== 'string' || token.length < 32 || token.length > 512)) throw new TypeError('API token must have 32–512 characters');
  const origins = new Set(allowedOrigins.map(value => {
    const url = new URL(value);
    if (!['https:', 'http:'].includes(url.protocol) || url.origin !== value || value === '*') throw new TypeError('CORS origins must be exact HTTP(S) origins');
    return value;
  }));
  const buckets = new Map(); let active = 0;
  const server = http.createServer(async (req, res) => {
    const requestId = randomUUID();
    let timeout;
    res.setHeader('X-Request-ID', requestId);
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Content-Security-Policy', "default-src 'none'; frame-ancestors 'none'");
    res.setHeader('Referrer-Policy', 'no-referrer');
    const respond = (status, body) => {
      if (res.writableEnded || res.destroyed) return;
      res.statusCode = status;
      if (body !== undefined) {
        res.setHeader('Content-Type', 'application/json; charset=utf-8');
        res.end(JSON.stringify(toJSON(body)));
      } else res.end();
    };
    const run = async () => {
      if (!req.url || req.url.length > 2048) throw new HttpError(414, 'uri_too_long');
      const origin = req.headers.origin;
      if (origin) {
        if (!origins.has(origin)) throw new HttpError(403, 'origin_not_allowed');
        res.setHeader('Access-Control-Allow-Origin', origin);
        res.setHeader('Vary', 'Origin');
      }
      const ip = req.socket.remoteAddress ?? 'unknown'; // Never trust caller-supplied forwarding headers.
      const now = Date.now();
      if (buckets.size >= maxRateBuckets) for (const [key, value] of buckets) if (value.until <= now) buckets.delete(key);
      const current = buckets.get(ip);
      if (!current && buckets.size >= maxRateBuckets) throw new HttpError(503, 'rate_limit_capacity');
      const bucket = current?.until > now ? current : { count: 0, until: now + windowMs };
      buckets.set(ip, bucket);
      if (++bucket.count > rateLimit) { res.setHeader('Retry-After', String(Math.ceil((bucket.until - now) / 1000))); throw new HttpError(429, 'rate_limit'); }
      if (req.method === 'OPTIONS') {
        res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
        res.setHeader('Access-Control-Allow-Headers', 'Authorization, Content-Type');
        return respond(204);
      }
      // Health liveness deliberately reveals no deployment, RPC or account information.
      if (req.method === 'GET' && req.url === '/healthz') return respond(200, { status: 'ok' });
      if (!tokenMatches(req.headers.authorization, token)) throw new HttpError(401, 'unauthorized');
      const url = new URL(req.url, 'http://fundkit.invalid');
      const path = url.pathname;
      if (req.method === 'GET' && path === '/readyz') {
        await Promise.all([...clients.values()].map(c => c.assertChain()));
        return respond(200, { status: 'ready' });
      }
      if (req.method === 'GET' && path === '/v1/funds') return respond(200, { funds: [...clients.values()].map(c => ({ id: c.fund.id, name: c.fund.name, chainId: c.chainId, manager: c.fund.manager, share: c.fund.share })) });
      const match = path.match(/^\/v1\/funds\/(0x[0-9a-fA-F]{64})(?:\/(.*))?$/);
      if (!match) throw new HttpError(404, 'not_found');
      const client = clients.get(match[1].toLowerCase());
      if (!client) throw new HttpError(404, 'fund_not_found');
      const tail = match[2] ?? '';
      if (req.method === 'GET' && tail === '') return respond(200, await client.snapshot());
      if (req.method === 'GET' && /^investors\/0x[0-9a-fA-F]{40}$/.test(tail)) return respond(200, await client.investor(tail.slice(10)));
      if (req.method === 'GET' && /^requests\/[1-9][0-9]{0,77}\/quote$/.test(tail)) return respond(200, await client.quoteRequest(tail.split('/')[1]));
      if (req.method === 'GET' && /^requests\/[1-9][0-9]{0,77}$/.test(tail)) return respond(200, await client.request(tail.slice(9)));
      if (req.method === 'GET' && tail === 'quote') {
        const keys = [...url.searchParams.keys()];
        if (keys.length !== 2 || !keys.includes('action') || !keys.includes('amount')) throw new HttpError(400, 'quote_requires_action_and_amount');
        return respond(200, await client.quote(url.searchParams.get('action'), url.searchParams.get('amount')));
      }
      if (req.method === 'POST' && ['transactions', 'transactions/estimate'].includes(tail)) {
        const body = await jsonBody(req, maxBodyBytes);
        exactKeys(body, ['action', 'parameters']);
        if (!USER_ACTIONS.has(body.action)) throw new HttpError(400, 'unsupported_user_action');
        await client.assertChain();
        const transaction = client.prepare(body.action, body.parameters);
        if (tail === 'transactions/estimate') {
          const { gas, gasLimit, budget } = await client.simulate(transaction);
          return respond(200, { transaction, gas, gasLimit, budget, requiresWalletSignature: true, simulated: true, guaranteed: false });
        }
        return respond(200, { transaction, requiresWalletSignature: true, simulated: false });
      }
      throw new HttpError(405, 'method_or_route_not_supported');
    };
    if (active >= maxActive) return respond(503, { error: 'busy', requestId });
    active++;
    // Keep the concurrency slot until underlying work actually settles, even after HTTP timeout.
    // RPC transport has its own finite timeout; timed-out bodies are closed after the response flushes.
    const operation = run().finally(() => { active--; });
    try {
      await Promise.race([operation, new Promise((_, reject) => { timeout = setTimeout(() => reject(new HttpError(504, 'request_timeout')), timeoutMs); })]);
    } catch (error) {
      const status = error instanceof HttpError ? error.status : (error instanceof TypeError || error instanceof RangeError ? 400 : 503);
      // Do not expose RPC URLs, provider stack traces, secrets, raw revert payloads or request bodies.
      if (status === 504 && !req.complete) res.once('finish', () => req.destroy());
      respond(status, { error: error instanceof HttpError ? error.message : status === 400 ? 'invalid_parameters' : 'upstream_unavailable', requestId });
    } finally {
      clearTimeout(timeout);
      try { log({ requestId, method: req.method, status: res.statusCode }); } catch { /* Logging cannot break request handling. */ }
    }
  });
  server.requestTimeout = Math.min(timeoutMs, 10000);
  server.headersTimeout = Math.min(timeoutMs, 10000);
  server.keepAliveTimeout = 5000;
  server.maxRequestsPerSocket = 100;
  server.maxHeadersCount = 50;
  server.on('clientError', (_error, socket) => { if (socket.writable) socket.end('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n'); });
  return server;
}

export async function startFromEnvironment(env = process.env) {
  if (!env.FUNDKIT_MANIFEST || !env.FUNDKIT_RPC_URL) throw new Error('FUNDKIT_MANIFEST and FUNDKIT_RPC_URL are required');
  const host = env.FUNDKIT_API_HOST ?? '127.0.0.1';
  const token = env.FUNDKIT_API_TOKEN ?? '';
  if (!['127.0.0.1', '::1', 'localhost'].includes(host) && token.length < 32) throw new Error('Non-loopback binding requires FUNDKIT_API_TOKEN (at least 32 characters)');
  const port = Number(env.FUNDKIT_API_PORT ?? 8787);
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('Invalid API port');
  const manifest = validateDeployment(JSON.parse(await readFile(env.FUNDKIT_MANIFEST, 'utf8')));
  const provider = createProvider(env.FUNDKIT_RPC_URL);
  let server;
  try {
    const clients = new Map(manifest.funds.map(fund => [fund.id, new FundKitClient({ provider, chainId: manifest.chainId, fund, gasPolicy: gasPolicyFromEnvironment(env), blockTag: env.FUNDKIT_READ_BLOCK_TAG ?? 'latest' })]));
    await Promise.all([...clients.values()].map(c => c.assertChain()));
    server = createApiServer({ clients, token, allowedOrigins: (env.FUNDKIT_CORS_ORIGINS ?? '').split(',').filter(Boolean), log: e => process.stdout.write(JSON.stringify(e) + '\n') });
    await new Promise((resolve, reject) => { server.once('error', reject); server.listen(port, host, resolve); });
    console.log(`FundKit API listening on ${host}:${port}`);
    const close = () => { server.close(() => provider.destroy()); server.closeIdleConnections(); };
    process.once('SIGINT', close); process.once('SIGTERM', close);
    return { server, provider };
  } catch (error) {
    server?.close(); provider.destroy();
    throw error;
  }
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  startFromEnvironment().catch(() => { console.error('FundKit API startup failed. Check manifest, chain, RPC and bind configuration.'); process.exitCode = 1; });
}
