import { constants } from 'node:fs';
import { lstat, open } from 'node:fs/promises';
import { resolve, join, isAbsolute } from 'node:path';
import { pathToFileURL } from 'node:url';

// 只读取上游生成的初始化令牌，不生成、修改或持久化令牌。
// 仅供已经鉴权的专用结果通道调用，禁止接入普通安装 stdout/stderr 日志。
async function readCandidate(root, segments, startedAt) {
  let path = root;
  try {
    for (const part of segments.slice(0, -1)) {
      path = join(path, part);
      const info = await lstat(path);
      if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('unsafe');
    }
    path = join(path, segments.at(-1));
    // 非阻塞打开，避免异常 FIFO 阻塞；拒绝最终路径符号链接。
    const fd = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      const info = await fd.stat();
      if (!info.isFile() || (info.mode & 0o777) !== 0o600 || info.size > 4096) throw new Error('unsafe');
      if (info.mtimeMs < startedAt) return null;
      const buf = Buffer.alloc(4097);
      const { bytesRead } = await fd.read(buf, 0, buf.length, 0);
      const after = await fd.stat();
      if (bytesRead !== info.size || after.size !== info.size || after.mtimeMs !== info.mtimeMs) throw new Error('changed');
      // 仅去除文件的行结束符；不自行限制上游令牌字符集或长度。
      const token = buf.subarray(0, bytesRead).toString('utf8').replace(/\r?\n$/, '');
      if (!token || /[\x00\r\n]/.test(token)) throw new Error('invalid');
      return token;
    } finally { await fd.close(); }
  } catch (e) {
    if (e.code === 'ENOENT') return null;
    throw new Error('初始化令牌文件不安全或读取失败');
  }
}

export async function readSetupToken(home, startedAt) {
  if (!isAbsolute(home) || !Number.isFinite(startedAt) || startedAt <= 0) throw new Error('无效的初始化读取参数');
  const root = resolve(home);
  const info = await lstat(root);
  if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('DSH 数据目录不安全');
  const tokens = await Promise.all([
    readCandidate(root, ['profiles', 'web', '.dsh-webui-auth', 'setup-token'], startedAt),
    readCandidate(root, ['dsh-webui-auth', 'setup-token'], startedAt),
  ]);
  const found = tokens.filter(t => t !== null);
  if (found.length > 1) throw new Error('发现多个初始化令牌，无法确认活动插件目录');
  if (found.length === 0) return { state: 'unavailable' };
  return { state: 'pending_setup', setup_token: found[0] };
}

// 只有显式调用才返回凭据；调用端必须私密捕获输出且禁止记录日志。
if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    const home = process.env.DSH_HOME;
    const startedAt = Date.parse(process.argv[2] ?? '');
    if (!home) throw new Error('缺少 DSH_HOME');
    const result = await readSetupToken(home, startedAt);
    process.stdout.write(JSON.stringify(result) + '\n');
  } catch {
    // 不输出路径、令牌或底层错误对象。
    process.stderr.write('无法安全获取 DSH 初始化令牌\n');
    process.exitCode = 1;
  }
}
