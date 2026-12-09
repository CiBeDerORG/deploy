import http from 'node:http';
import { isIPv4 } from 'node:net';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';

const AUTH = '/dsh-webui-auth';
const LOGIN = `${AUTH}/login`;
const SETUP = `${AUTH}/setup`;
const STATUS = `${AUTH}/status`;
const HEALTH = '/__easy_dsh_health';
const hops = new Set(['connection','proxy-connection','keep-alive','proxy-authenticate','proxy-authorization','te','trailer','transfer-encoding','upgrade']);

function headersFor(headers, authority, upgrade = false) {
  const blocked = new Set([...hops, ...String(headers.connection || '').toLowerCase().split(',').map(x => x.trim())]);
  const out = {};
  for (const [key, val] of Object.entries(headers)) {
    if (blocked.has(key) || /^(?:x-forwarded-|forwarded$|cf-connecting-ip$|x-real-ip$)/i.test(key)) continue;
    out[key] = val;
  }
  out.host = authority;
  if (upgrade) { out.connection = 'Upgrade'; out.upgrade = 'websocket'; }
  return out;
}
function answer(res, status, message, extra = {}) {
  res.writeHead(status, { 'content-type':'text/plain; charset=utf-8', 'cache-control':'no-store', ...extra });
  res.end(message);
}

export function probeAuth({ targetHost, targetPort, authority, timeout = 3000, cookie }) {
  return new Promise(resolve => {
    const headers = { host: authority, accept: 'application/json' };
    if (cookie) headers.cookie = cookie;
    const request = http.request({hostname:targetHost,port:targetPort,path:STATUS,method:'GET',headers,agent:false}, res => {
      let data = ''; let length = 0;
      res.setEncoding('utf8');
      res.on('data', part => { length += Buffer.byteLength(part); if (length > 16384) { res.destroy(); resolve('unavailable'); } else data += part; });
      res.on('error', () => resolve('unavailable'));
      res.on('end', () => {
        try {
          const body = JSON.parse(data);
          if (res.statusCode === 401 && body.error === 'unauthorized') return resolve('unauthorized');
          if (res.statusCode !== 200 || body.gate?.ok !== true || !['handler','resource'].includes(body.fallback)) return resolve('unavailable');
          if (body.enabled === false && body.carrier === null) return resolve('pending_setup');
          if (body.enabled === true && body.carrier === 'session') return resolve('authenticated');
        } catch { /* 上游响应异常时拒绝访问。 */ }
        resolve('unavailable');
      });
    });
    request.setTimeout(timeout, () => request.destroy());
    request.on('error', () => resolve('unavailable'));
    request.end();
  });
}

// 使用非回环地址连接 DSH，避免触发插件的桌面端回环宿主豁免。
// 网关只校验上游插件会话，不创建任何账号、密码或会话。
export function createGateway({ targetHost, targetPort, authority, trustedAuthorities = [], timeout = 3000 }) {
  if (!isIPv4(targetHost) || targetHost.startsWith('127.') || targetHost === '0.0.0.0') throw new Error('DSH 内部地址必须为非回环 IPv4');
  if (!Number.isInteger(targetPort) || targetPort < 1 || targetPort > 65535 || !authority || /[\s/\\@]/.test(authority)) throw new Error('网关配置错误');
  // 附加 authority 只接受部署脚本枚举的具体 IPv4，并约束访问端口。
  const port = authority.includes(':') ? authority.split(':').at(-1) : '';
  const allowed = new Set([authority]);
  for (const candidate of trustedAuthorities) {
    if (candidate === authority) continue;
    const pieces = candidate.split(':');
    if (!isIPv4(pieces[0]) || pieces[0] === '0.0.0.0' || pieces.length !== (port ? 2 : 1) || (port && pieces[1] !== port)) throw new Error('DSH 受信任地址配置错误');
    allowed.add(candidate);
  }
  const probe = (host, cookie) => probeAuth({targetHost,targetPort,authority:host,timeout,cookie});
  function valid(req) {
    return allowed.has(req.headers.host) &&
      (!req.headers.origin || req.headers.origin === 'http://' + req.headers.host) &&
      typeof req.url === 'string' && /^\/(?!\/)/.test(req.url) && !/[\\\x00-\x20]/.test(req.url);
  }
  function pathOf(req) { return req.url.split('?')[0]; }
  async function decide(req, upgrade = false) {
    if (!valid(req)) return 400;
    const path = pathOf(req);
    // 公共入口仅开放固定的登录页及初始化接口，其他路径均须插件会话。
    const isLogin = path === LOGIN && ['GET','POST'].includes(req.method);
    const isSetup = path === SETUP && req.method === 'POST';
    const isHealth = path === HEALTH && req.method === 'GET';
    if (!upgrade && (isLogin || isSetup || isHealth)) {
      const state = await probe(req.headers.host);
      if (state === 'unavailable' || state === 'authenticated') return 503;
      if (isHealth) return 204;
      if (isSetup && state !== 'pending_setup') return 403;
      if (isLogin && req.method === 'POST' && state === 'pending_setup') return 403;
      return 200;
    }
    const state = await probe(req.headers.host, req.headers.cookie);
    if (state === 'authenticated') return 200;
    if (state === 'unavailable') return 503;
    if (!upgrade && req.method === 'GET' && path === '/') return 302;
    return 401;
  }
  const server = http.createServer(async (req,res) => {
    try {
      const status = await decide(req);
      if (status !== 200) {
        if (status === 302) return answer(res,302,'请先登录',{location:LOGIN});
        return answer(res,status,status===204?'':'DSH 认证未就绪或访问未授权');
      }
      const upstream = http.request({hostname:targetHost,port:targetPort,method:req.method,path:req.url,headers:headersFor(req.headers,req.headers.host),agent:false}, incoming => {
        const responseHeaders = headersFor(incoming.headers,authority);
        delete responseHeaders.host;
        res.writeHead(incoming.statusCode ?? 502,responseHeaders);
        incoming.pipe(res);
      });
      upstream.on('error', () => { if (!res.headersSent) answer(res,502,'DSH 暂不可用'); else res.destroy(); });
      req.on('aborted', () => upstream.destroy());
      res.on('close', () => { if (!res.writableEnded) upstream.destroy(); });
      req.pipe(upstream);
    } catch { if (!res.headersSent) answer(res,503,'DSH 认证未就绪'); else res.destroy(); }
  });
  server.on('upgrade', async (req,socket,head) => {
    const reject = status => socket.end(`HTTP/1.1 ${status} Rejected\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
    socket.on('error', () => socket.destroy());
    socket.pause();
    try {
      if (String(req.headers.upgrade).toLowerCase() !== 'websocket') return reject(400);
      const status = await decide(req,true);
      if (status !== 200) return reject(status);
      if (socket.destroyed) return;
      const upstream = http.request({hostname:targetHost,port:targetPort,method:req.method,path:req.url,headers:headersFor(req.headers,req.headers.host,true),agent:false});
      upstream.setTimeout(timeout, () => upstream.destroy());
      upstream.on('error', () => socket.destroy());
      upstream.on('response', incoming => { incoming.resume(); reject(incoming.statusCode || 502); });
      upstream.on('upgrade', (incoming,peer,peerHead) => {
        upstream.setTimeout(0); peer.setTimeout(0);
        peer.on('error', () => socket.destroy());
        socket.on('close', () => peer.destroy()); peer.on('close', () => socket.destroy());
        let raw = `HTTP/1.1 101 Switching Protocols\r\n`;
        for (let i=0;i<incoming.rawHeaders.length;i+=2) raw += `${incoming.rawHeaders[i]}: ${incoming.rawHeaders[i+1]}\r\n`;
        socket.write(raw+'\r\n');
        if (peerHead.length) socket.write(peerHead);
        if (head.length) peer.write(head);
        socket.pipe(peer); peer.pipe(socket); socket.resume();
      });
      socket.on('close', () => upstream.destroy());
      upstream.end();
    } catch { reject(503); }
  });
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const server = createGateway({targetHost:process.env.DSH_INTERNAL_IP,targetPort:3081,authority:process.env.DSH_PUBLIC_AUTHORITY,trustedAuthorities:(process.env.DSH_TRUSTED_AUTHORITIES || '').split(',').filter(Boolean)});
  server.listen(3080,'0.0.0.0');
}
