import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { once } from 'node:events';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const bridge = fileURLToPath(new URL('../App/Agent/DSHBridge.mjs', import.meta.url));
const dsh = process.env.REDRAFT_DSH_PATH ??
  [join(homedir(), 'Library/Application Support/Redraft/DSH/node_modules/.bin/dsh'),
    ...process.env.PATH.split(':').map(dir => join(dir, 'dsh'))].find(path => existsSync(path));

// The Responses fixture echoes the model that the installed SDK actually requested.
async function respond(req, res) {
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  const { model } = JSON.parse(Buffer.concat(chunks).toString());
  const item = { type: 'message', role: 'assistant', id: 'msg_fixture',
    content: [{ type: 'output_text', text: model, annotations: [] }] };
  const events = [
    { type: 'response.created', response: { id: 'resp_fixture' } },
    { type: 'response.output_item.added', output_index: 0, item: { ...item, content: [] } },
    { type: 'response.output_text.delta', output_index: 0, delta: model },
    { type: 'response.output_item.done', output_index: 0, item },
    { type: 'response.completed', response: { status: 'completed', model, output: [item],
      usage: { input_tokens: 40, output_tokens: 1, total_tokens: 41 } } },
  ];
  res.writeHead(200, { 'content-type': 'text/event-stream' });
  for (const event of events) res.write('event: ' + event.type + '\ndata: ' + JSON.stringify(event) + '\n\n');
  res.end();
}

test('DSH model choices and temporary Magpie registration', async t => {
  assert.ok(dsh, 'Install the DSH test runtime first');
  const directory = await mkdtemp(join(tmpdir(), 'redraft-models-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const patch = join(directory, 'cordis.patch.yml');
  const env = { PATH: process.env.PATH, HOME: directory, DSH_HOME: directory,
    DSH_TELEMETRY_DISABLED: '1', DSH_PRIMARY_RUNTIME: '', TEST_KEY: 'fixture-only' };
  const command = (mode, args) => promisify(execFile)(process.execPath, [bridge, dsh, mode],
    { env: { ...env, ...args }, cwd: directory, timeout: 15000 });
  async function catalog(mode, args) {
    const { stdout, stderr } = await command(mode, args);
    assert.equal(stderr, '');
    assert.ok(!/fixture-only|TEST_KEY|http:|private-field/.test(stdout));
    return JSON.parse(stdout);
  }
  const initial = await catalog('--models');
  assert.equal(initial.defaultRoute.provider, 'deepseek-official');
  assert.ok(initial.routes.some(item => item.model === initial.defaultRoute.model));

  const first = { provider: 'magpie', model: 'codex/default' };
  const second = { provider: 'magpie', model: 'codex/next-1.2' };
  const requests = [];
  let redirect = false;
  const gateway = createServer(async (req, res) => {
    requests.push(req.url);
    if (req.url === '/v1/responses') return respond(req, res);
    if (req.url !== '/v1/models' || req.headers.authorization) return res.writeHead(400).end();
    if (redirect) return res.writeHead(302, { location: '/unexpected' }).end();
    res.end(JSON.stringify({ data: [{ id: first.model }, { id: second.model, metadata: 'private-field' },
      { id: second.model }, {}, { id: 'bad\nmodel' }] }));
  });
  gateway.listen(0, '127.0.0.1');
  await once(gateway, 'listening');
  t.after(() => gateway.close());
  const baseURL = 'http://127.0.0.1:' + gateway.address().port + '/v1/';
  const profile = JSON.stringify([
    { id: 'llm-pi-ai', config: { providers: { magpie: {
      api: 'openai-responses', baseURL, apiKeyEnv: 'TEST_KEY', models: [{ id: first.model }],
    } } } },
    { id: 'agent-default-model', config: first },
  ]);
  await writeFile(patch, profile);
  const staticList = await catalog('--models');
  assert.deepEqual(staticList, { defaultRoute: first, routes: [first], gateway: 'available' });
  const override = { REDRAFT_DSH_PROVIDER: second.provider, REDRAFT_DSH_MODEL: second.model };
  assert.deepEqual((await catalog('--models', override)).defaultRoute, second);
  const alias = '@cf/我的模型';
  assert.equal((await catalog('--models', { REDRAFT_DSH_MODEL: alias })).defaultRoute.model, alias);
  assert.deepEqual(requests, []);
  const loaded = await catalog('--refresh-models');
  assert.deepEqual(loaded, { defaultRoute: first, routes: [first, second], gateway: 'loaded' });
  redirect = true;
  assert.deepEqual(await catalog('--refresh-models'), { ...staticList, gateway: 'failed' });
  assert.deepEqual(requests, ['/v1/models', '/v1/models']);

  const workspace = join(directory, 'work');
  const storage = join(directory, 'storage');
  for (const dir of [workspace, storage]) await mkdir(dir);
  const child = execFile(process.execPath, [bridge, dsh],
    { cwd: workspace, env: { ...env, ...override }, timeout: 20000 });
  child.stdin.write(JSON.stringify({ type: 'start', sessionID: 'model-test', resume: false, tools: [],
    instructions: 'Reply in one line.', prompt: 'Model probe', workspace, storage }) + '\n');
  let answer = '';
  child.stdout.on('data', data => { answer += data; });
  const [exitCode] = await once(child, 'close');
  assert.equal(exitCode, 0);
  assert.deepEqual(JSON.parse(answer), { type: 'final', text: second.model });
  assert.equal(await readFile(patch, 'utf8'), profile);
  assert.deepEqual((await catalog('--models')).routes, [first]);
  await writeFile(patch, profile.replace(baseURL, 'https://example.invalid/v1'));
  assert.equal((await catalog('--refresh-models')).gateway, 'none');
  await writeFile(patch, 'broken: [private-field');
  await assert.rejects(command('--models'), error => error.stdout === '' && error.stderr === '');
});
