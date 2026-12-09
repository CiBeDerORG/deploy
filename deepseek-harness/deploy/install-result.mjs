import { networkInterfaces } from 'node:os';
import { probeAuth } from './auth-gateway.mjs';
import { readSetupToken } from './read-setup-token.mjs';

// 专用受控结果通道：调用者不得将 stdout 写入安装日志。
try {
  const targetHost = Object.values(networkInterfaces()).flat().find(x=>x.family==='IPv4'&&!x.internal)?.address;
  const authority = process.env.DSH_PUBLIC_AUTHORITY;
  const startedAt = Date.parse(process.argv[2] || '');
  if (!targetHost || !authority || !process.env.DSH_HOME || !Number.isFinite(startedAt)) throw Error();
  const status = await probeAuth({targetHost,targetPort:3081,authority});
  if (status === 'unauthorized') {
    console.log(JSON.stringify({auth:{provider:'dsh-webui-auth',state:'initialized'},access_url:`http://${authority}/`}));
  } else if (status === 'pending_setup') {
    const result = await readSetupToken(process.env.DSH_HOME,startedAt);
    if (result.state !== 'pending_setup') throw Error();
    console.log(JSON.stringify({auth:{provider:'dsh-webui-auth',...result},access_url:`http://${authority}/`,setup_url:`http://${authority}/dsh-webui-auth/login`}));
  } else throw Error();
} catch {
  console.error('认证未就绪或初始化凭据不可安全读取');
  process.exitCode = 1;
}
