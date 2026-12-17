// One SDK turn. stdin/stdout is Redraft's private host channel; the SDK and MCP have their own transports.
import { spawn, execFile } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { mkdtemp, realpath, rm, writeFile } from 'node:fs/promises';
import { realpathSync } from 'node:fs';
import { createServer, get as getHTTP } from 'node:http';
import { get as getHTTPS } from 'node:https';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';

// The SDK loads this same installed module as a Cordis policy plugin. A user's SDK profile
// may add its own tools. Apply the workspace namespace to every created or restored agent.
export const name = 'redraft-tool-scope';
export const inject = ['tools'];
export function apply(ctx, config) {
  const allow = config.allowedNames;
  const allowed = new Set(allow);
  ctx.tools.guard(exec => allowed.has(exec.name) ? undefined : 'Tool outside this writing workspace');
  ctx.on('agent/created', ({ agent }) => { agent.ctx.tools.restrict({ allow }); });
  ctx.provide('redraftToolScope', { ready: true });
}


const dsh = process.argv[2];

const pending = new Map();
const controller = new AbortController();
let nextID = 0;
let started = false;
const send = message => process.stdout.write(JSON.stringify(message) + '\n');

function abort() {
  controller.abort();
  for (const waiter of pending.values()) waiter.reject(new Error('turn ended'));
  pending.clear();
}
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  process.on('SIGTERM', abort);
  process.on('SIGINT', abort);
  const mode = process.argv[3];
  if (mode === '--models' || mode === '--refresh-models') {
    // A failed config dump can include private settings in its error or stderr.
    listModels(mode === '--refresh-models').then(send, () => { process.exitCode = 1; });
  } else {
    readTurn();
  }
}

function readTurn() {
  const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
  input.on('close', abort);
  input.on('line', line => {
    try {
      const msg = JSON.parse(line);
      if (!started && msg.type === 'start') {
        started = true;
        run(msg).then(text => send({ type: 'final', text }), error => {
          const code = error.code === 'missing-session' ? 'sessionMissing'
            : /api.?key|401|403|unauthorized|authentication|credential/i.test(error.message) ? 'credentials'
            : error.code === 'setup' ? 'configuration' : 'failed';
          send({ type: 'error', code });
        }).finally(() => { input.close(); process.stdin.destroy(); });
      } else if (msg.type === 'toolResult' && pending.has(msg.id)) {
        pending.get(msg.id).resolve({ content: [{ type: 'text', text: msg.text }], isError: msg.isError });
        pending.delete(msg.id);
      }
    } catch { abort(); }
  });
}

function workspaceCall(name, args) {
  controller.signal.throwIfAborted();
  const id = ++nextID;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    send({ type: 'tool', id, name, arguments: args });
  });
}

// A stateless Streamable HTTP MCP server. Every accepted request has the token for this turn.
async function serveTools(descriptors, token) {
  const names = new Set(descriptors.map(t => t.name));
  let discovered = false;
  const server = createServer(async (req, res) => {
    const reply = (status, body) => {
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(body === undefined ? undefined : JSON.stringify(body));
    };
    if (req.url !== '/mcp' || req.headers.authorization !== 'Bearer ' + token || req.headers.origin) {
      reply(403); return;
    }
    if (req.method !== 'POST') { reply(405); return; }
    try {
      const chunks = [];
      let bytes = 0;
      for await (const part of req) {
        bytes += part.length;
        if (bytes > 4 * 1024 * 1024) { reply(413); return; }
        chunks.push(part);
      }
      const msg = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if (msg.id === undefined) { reply(202); return; }
      const envelope = { jsonrpc: '2.0', id: msg.id };
      let result;
      switch (msg.method) {
        case 'initialize':
          result = { protocolVersion: '2025-06-18', capabilities: { tools: {} },
            serverInfo: { name: 'redraft-workspace', version: '1' } };
          break;
        case 'tools/list':
          discovered = true;
          result = { tools: descriptors };
          break;
        case 'tools/call':
          if (!names.has(msg.params?.name)) {
            reply(200, { ...envelope, error: { code: -32602, message: 'Unknown tool' } }); return;
          }
          result = await workspaceCall(msg.params.name, msg.params.arguments ?? {});
          break;
        default:
          reply(200, { ...envelope, error: { code: -32601, message: 'Method not found' } }); return;
      }
      reply(200, { ...envelope, result });
    } catch { if (!res.headersSent) reply(400); }
  });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  return { url: 'http://127.0.0.1:' + server.address().port + '/mcp', discovered: () => discovered,
    close() { server.close(); server.closeAllConnections(); } };
}

// DSH MCP's stable public names are at most 64 ASCII characters, with a digest after lossy normalization.
function publicToolName(raw) {
  const name = 'mcp__redraft__' + raw;
  const ascii = name.replace(/[^A-Za-z0-9_-]/g, '_');
  if (name === ascii && name.length <= 64) return name;
  const suffix = createHash('sha256').update('redraft\0' + raw).digest('hex').slice(0, 12);
  return ascii.slice(0, 51) + '_' + suffix;
}

function writingProfile(turn, url, token) {
  // These registrations are the coding, scheduling and desktop capabilities of the pinned SDK profile.
  const disabled = [
    'tool-plugin-manager', 'tool-working-directory', 'tool-bash', 'tool-pwsh', 'tool-jobs',
    'tool-fs', 'tool-fs-search', 'tool-skill', 'tool-workflow', 'tool-agent-team', 'tool-subagent',
    'tool-subagent-fork', 'tool-subagent-control', 'tool-goal', 'tool-todo', 'tool-web', 'mcp-resources',
    'user-questions', 'plan-mode', 'skill-filesystem', 'upstream-skills', 'agent-instructions',
    'session-title-llm', 'session-projection-cache', 'office-kit', 'tool-office', 'workspace-dependencies',
    'skill-office', 'present', 'tool-ask-user', 'tool-schedule', 'schedule', 'session-telemetry-otel',
  ];
  return [...disabled.map(id => ({ id, disabled: true })),
    { id: 'system-prompt', config: { personaPrefix: turn.instructions } },
    { id: 'session-persistence-jsonl', config: { root: join(turn.storage, 'sessions') } },
    { id: 'storage-json', config: { root: join(turn.storage, 'storages') } },
    { id: 'sdk-jsonrpc-server', inject: ['sdkAppStartup', 'loader', 'redraftToolScope'] },
    { insert: [{ id: 'redraft-tool-scope', name: import.meta.url,
      config: { allowedNames: turn.tools.map(t => publicToolName(t.name)) } }, { id: 'redraft-tool-client', name: '@deepseek-ai/dsh-mcp-client',
      config: { serverName: 'redraft', transport: 'streamable-http', url,
        headers: { Authorization: 'Bearer ' + token }, startupTimeoutMs: 6000, failOnStartupError: true } }] },
  ];
}

async function sdkConfiguration(requireDSH, cwd) {
  const { stdout } = await promisify(execFile)(dsh, ['--profile', 'sdk', '--dump-config'],
    { cwd, maxBuffer: 4 * 1024 * 1024, timeout: 10000, signal: controller.signal });
  // Use the effective SDK profile rather than picking a model in application code. The DSH tree also
  // contains !!js plugin settings; the YAML document reader never evaluates these expressions.
  const document = requireDSH('yaml').parseDocument(stdout, { logLevel: 'silent' });
  if (document.errors.length) throw new Error('Invalid configuration');
  const rows = document.toJS().filter(row => !row.disabled);
  const find = id => rows.find(row => row.id === id);
  const selected = find('agent-default-model')?.config;
  const providers = find('llm-pi-ai')?.config?.providers ?? {};
  return { selected, providers, deepseek: find('llm-deepseek') };
}

function route(provider, model) {
  const valid = id => typeof id === 'string' && id.trim().length > 0 && id.length <= 512
    && !/[\p{Cc}\p{Cf}]/u.test(id);
  return valid(provider) && valid(model) ? { provider, model } : null;
}

function selectedRoute(selected) {
  return route(process.env.REDRAFT_DSH_PROVIDER || selected?.provider,
    process.env.REDRAFT_DSH_MODEL || selected?.model);
}

function localGateway(profile) {
  if (!['openai-responses', 'openai-completions'].includes(profile?.api)) return;
  const url = URL.parse(profile.baseURL);
  if (!url || !['http:', 'https:'].includes(url.protocol) || url.username || url.password
    || url.search || url.hash || !['127.0.0.1', '[::1]', 'localhost'].includes(url.hostname)) return;
  if (url.hostname === 'localhost') url.hostname = '127.0.0.1';
  url.pathname = url.pathname.replace(/\/+$/, '') + '/models';
  return url;
}

// Only an explicit refresh may query the local gateway. No proxy, redirects or credentials.
async function gatewayModels(url) {
  const get = url.protocol === 'https:' ? getHTTPS : getHTTP;
  const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(3000)]);
  const response = await new Promise((resolve, reject) => {
    get(url, { agent: false, signal }, resolve).on('error', reject);
  });
  if (response.statusCode !== 200) {
    response.destroy();
    throw new Error('Gateway unavailable');
  }
  const chunks = [];
  let bytes = 0;
  for await (const chunk of response) {
    bytes += chunk.length;
    if (bytes > 1024 * 1024) throw new Error('Model list too large');
    chunks.push(chunk);
  }
  const { data, models } = JSON.parse(Buffer.concat(chunks).toString('utf8'));
  if (Array.isArray(data)) return data;
  if (models && typeof models === 'object' && !Array.isArray(models)) {
    return Object.keys(models).map(id => ({ id }));
  }
  throw new Error('Invalid model list');
}

async function listModels(refresh) {
  const requireDSH = createRequire(await realpath(dsh));
  const { selected, providers, deepseek } = await sdkConfiguration(requireDSH, process.cwd());
  const defaultRoute = selectedRoute(selected);
  const routes = new Map();
  function add(item) {
    if (item && routes.size < 500) routes.set(JSON.stringify(item), item);
  }
  function addModels(provider, models) {
    if (Array.isArray(models)) {
      for (const model of models) add(route(provider, model?.id));
    }
  }
  add(defaultRoute);
  add(route(selected?.provider, selected?.model));
  for (const [provider, profile] of Object.entries(providers)) addModels(provider, profile?.models);
  if (deepseek && (deepseek.config?.models || selected?.provider === 'deepseek-official')) {
    const models = deepseek.config?.models
      ?? requireDSH('@deepseek-ai/dsh-llm-deepseek').resolveAdapterOptions({}).models;
    addModels('deepseek-official', models);
  }
  const url = localGateway(providers.magpie);
  let gateway = url ? 'available' : 'none';
  if (url && refresh) {
    try {
      const entries = await gatewayModels(url);
      addModels('magpie', entries.filter(item =>
        typeof item?.id === 'string' && /^[a-zA-Z0-9_@][a-zA-Z0-9_.:+/@-]{0,255}$/.test(item.id)));
      gateway = 'loaded';
    } catch {
      gateway = 'failed';
    }
  }
  return { defaultRoute, routes: [...routes.values()], gateway };
}

async function modelSelection(requireDSH, cwd) {
  const override = selectedRoute();
  if (override && override.provider !== 'magpie') return { route: override };
  const { selected, providers } = await sdkConfiguration(requireDSH, cwd);
  const route = selectedRoute(selected);
  if (!route) throw Object.assign(new Error('No configured model route'), { code: 'setup' });
  const profile = providers.magpie;
  if (route.provider !== 'magpie' || !localGateway(profile)
    || profile.models?.some(item => item.id === route.model)) return { route };
  // The pinned pi-ai adapter rejects unlisted model IDs. A temporary SDK overlay registers
  // just this turn's model without changing the author's provider catalog.
  // Cordis replaces the providers dictionary. Keep the credential reference, never copy headers.
  const { api, apiKeyEnv, baseURL, compat, defaultContextWindow, defaultMaxTokens } = profile;
  const magpie = { api, apiKeyEnv, baseURL, compat, defaultContextWindow, defaultMaxTokens,
    models: [{ id: route.model }] };
  return { route, overlay: { id: 'llm-pi-ai', config: { providers: { magpie } } } };
}

async function run(turn) {
  const requireDSH = createRequire(await realpath(dsh));
  const { JsonRpcLineTransport } = requireDSH('@deepseek-ai/dsh-sdk-protocol');
  const { route, overlay } = await modelSelection(requireDSH, turn.workspace);
  const token = randomBytes(32).toString('hex');
  const temp = await mkdtemp(join(tmpdir(), 'redraft-agent-'));
  const patch = join(temp, 'writing.yml');
  let tools, child, rpc, exit, force;
  function stopChild() {
    if (!child || child.exitCode !== null || child.signalCode !== null) return;
    child.kill('SIGTERM');
    force ??= setTimeout(() => child.kill('SIGKILL'), 1000);
  }
  try {
    tools = await serveTools(turn.tools, token);
    const profile = writingProfile(turn, tools.url, token);
    if (overlay) profile.push(overlay);
    await writeFile(patch, JSON.stringify(profile), { mode: 0o600 });
    controller.signal.throwIfAborted();
    child = spawn(dsh, ['--profile', 'sdk', '--patch', patch], { cwd: turn.workspace,
      stdio: ['pipe', 'pipe', 'ignore'] });
    exit = new Promise(resolve => { child.once('error', resolve); child.once('close', resolve); });
    child.once('error', () => rpc?.close());
    controller.signal.addEventListener('abort', stopChild, { once: true });
    rpc = new JsonRpcLineTransport(child.stdout, child.stdin);
    rpc.start();
    let answer = '', terminal;
    rpc.onNotification((method, params) => {
      if (method !== 'session.event' || params.sessionId !== turn.sessionID) return;
      const { type, data } = params.event;
      if (type === 'assistant/message') {
        // The final answer may have tool steps before it. Only retain the latest committed text.
        const text = data.message.content.filter(b => b.type === 'text').map(b => b.text).join('');
        answer = text;
      }
      if (type === 'turn/end') terminal = data.reason;
    });
    const call = (method, params) => rpc.request(method, params, controller.signal);
    await call('initialize', { ...route, cwd: turn.workspace });
    if (!tools.discovered()) throw Object.assign(new Error('Workspace tools unavailable'), { code: 'setup' });
    const session = { sessionId: turn.sessionID };
    if (turn.resume) {
      try { await call('session/resume', session); }
      catch (error) {
        if (error.message === 'session "' + turn.sessionID + '" not found') error.code = 'missing-session';
        throw error;
      }
    }
    await call('session/prompt', { ...session, contentBlocks: [{ type: 'text', text: turn.prompt }] });
    await call('session/wait', session);
    if (terminal?.kind !== 'completed') throw new Error(terminal?.error?.message || 'Unfinished turn');
    await call('shutdown', {});
    if (await exit !== 0) throw new Error('SDK shutdown failed');
    return answer;
  } finally {
    tools?.close();
    rpc?.close();
    controller.signal.removeEventListener('abort', stopChild);
    stopChild();
    if (exit) await exit;
    clearTimeout(force);
    await rm(temp, { recursive: true, force: true });
  }
}
