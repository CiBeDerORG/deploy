import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, rm, symlink, chmod, utimes } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { readSetupToken } from '../../deepseek-harness/deploy/read-setup-token.mjs';

async function fixture(t) {
  const home = await mkdtemp(join(tmpdir(), 'dsh-token-test-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  const primary = join(home, 'profiles/web/.dsh-webui-auth');
  const fallback = join(home, 'dsh-webui-auth');
  await mkdir(primary, { recursive: true });
  await mkdir(fallback, { recursive: true });
  return { home, primary: join(primary, 'setup-token'), fallback: join(fallback, 'setup-token'), start: Date.now() - 1000 };
}
const put = (p, token = 'test-fixture-only') => writeFile(p, token, { mode: 0o600 });
test('读取主目录令牌，保持原值', async t => {
  const f = await fixture(t); await put(f.primary, 'fixture-ABC_123\n');
  assert.deepEqual(await readSetupToken(f.home, f.start), {state:'pending_setup',setup_token:'fixture-ABC_123'});
});
test('兼容备用目录', async t => {
  const f = await fixture(t); await put(f.fallback);
  assert.equal((await readSetupToken(f.home, f.start)).setup_token, 'test-fixture-only');
});
test('文件缺失不误判为已初始化', async t => {
  const f = await fixture(t); assert.deepEqual(await readSetupToken(f.home, f.start), {state:'unavailable'});
});
test('删除后不返回旧值，重新生成后读取新值', async t => {
  const f = await fixture(t); await put(f.primary, 'fixture-old');
  await rm(f.primary); assert.deepEqual(await readSetupToken(f.home, f.start), {state:'unavailable'});
  await put(f.primary,'fixture-new'); assert.equal((await readSetupToken(f.home, f.start)).setup_token,'fixture-new');
});
test('拒绝旧启动周期遗留令牌', async t => {
  const f = await fixture(t); await put(f.primary); await utimes(f.primary, 100, 100);
  assert.deepEqual(await readSetupToken(f.home, f.start), {state:'unavailable'});
});
test('拒绝宽松权限', async t => {
  const f = await fixture(t); await put(f.primary); await chmod(f.primary, 0o644);
  await assert.rejects(readSetupToken(f.home, f.start), /不安全/);
});
test('拒绝符号链接', async t => {
  const f = await fixture(t); await put(f.fallback); await symlink(f.fallback, f.primary);
  await assert.rejects(readSetupToken(f.home, f.start), /不安全/);
});
test('拒绝同时存在的两个活动令牌', async t => {
  const f = await fixture(t); await put(f.primary); await put(f.fallback);
  await assert.rejects(readSetupToken(f.home, f.start), /多个/);
});
test('拒绝非法文件内容', async t => {
  const f = await fixture(t); await put(f.primary,'');
  await assert.rejects(readSetupToken(f.home, f.start), /不安全/);
});
