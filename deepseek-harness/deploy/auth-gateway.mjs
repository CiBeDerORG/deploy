import http from 'node:http';
import { isIPv4 } from 'node:net';
import { pathToFileURL } from 'node:url';
import { resolve } from 'node:path';
import { readFileSync } from 'node:fs';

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

// 0.4.x 起 status 需要认证 Peer；匿名状态须结合导航闸门和登录页确认。
function modernContract() {
  try {
    const version = readFileSync('/opt/dsh/auth-version', 'utf8').trim();
    const [major, minor] = version.split('.').map(Number);
    return major > 0 || (major === 0 && minor >= 4);
  } catch { return false; }
}

function publicProbe({ targetHost, targetPort, authority, timeout }, path) {
  return new Promise(resolve => {
    const r = http.get({hostname:targetHost,port:targetPort,path,headers:{host:authority,accept:'text/html','sec-fetch-dest':'document'},agent:false}, res => {
      let body = '', length = 0;
      res.setEncoding('utf8');
      res.on('data', part => {
        length += Buffer.byteLength(part);
        if (length > 131072) { res.destroy(); resolve(null); } else body += part;
      });
      res.on('error', () => resolve(null));
      res.on('end', () => resolve({status:res.statusCode,location:res.headers.location,body}));
    });
    r.setTimeout(timeout, () => r.destroy());
    r.on('error', () => resolve(null));
  });
}

async function probeModernAnonymous(options) {
  const navigation = await publicProbe(options, '/');
  if (!navigation || navigation.status !== 302 || navigation.location !== LOGIN) return 'unavailable';
  const login = await publicProbe(options, LOGIN);
  if (!login || login.status !== 200) return 'unavailable';
  const modes = [...login.body.matchAll(/var MODE = "(setup|login)";/g)];
  if (modes.length !== 1) return 'unavailable';
  return modes[0][1] === 'setup' ? 'pending_setup' : 'unauthorized';
}

export function probeAuth({ targetHost, targetPort, authority, timeout = 3000, cookie, modern = modernContract() }) {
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
          if (modern && res.statusCode === 401) {
            return resolve(probeModernAnonymous({targetHost,targetPort,authority,timeout}));
          }
          const body = JSON.parse(data);
          if (modern) {
            if (res.statusCode === 200 && body.supported === true && body.enabled === true && body.disabled === false && body.carrier === 'session') return resolve('authenticated');
            return resolve('unavailable');
          }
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
export function createGateway({ targetHost, targetPort, authority, trustedAuthorities = [], wildcardIPv4 = false, timeout = 3000, modern = modernContract() }) {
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
  function ipv4Authority(value) {
    if (typeof value !== 'string') return false;
    const parts = value.split(':');
    return isIPv4(parts[0]) && parts[0] !== '0.0.0.0' &&
      (port ? parts.length === 2 && parts[1] === port : parts.length === 1);
  }
  // NAT 公网 IPv4 不一定存在于宿主网卡。仅在显式全网卡绑定时接纳
  // 同端口数字 IPv4，拒绝任意 DNS Host；外侧同源验证后才转换为核心已信任地址。
  function upstreamAuthority(req) {
    return allowed.has(req.headers.host) ? req.headers.host : authority;
  }
  function requestHeaders(req, upgrade = false) {
    const target = upstreamAuthority(req);
    const headers = headersFor(req.headers,target,upgrade);
    if (target !== req.headers.host) {
      if (headers.origin) headers.origin = 'http://' + target;
      if (headers.referer) {
        try {
          const referer = new URL(headers.referer);
          if (referer.origin === 'http://' + req.headers.host) {
            headers.referer = 'http://' + target + referer.pathname + referer.search + referer.hash;
          } else delete headers.referer;
        } catch { delete headers.referer; }
      }
      if (!upgrade && req.method === 'POST' && [LOGIN,SETUP].includes(pathOf(req))) delete headers['accept-encoding'];
    }
    return headers;
  }
  function publicRedirect(value, req) {
    if (typeof value !== 'string') return value;
    const target = upstreamAuthority(req);
    if (target === req.headers.host) return value;
    const url = new URL(value, 'http://' + target);
    if (url.origin !== 'http://' + target || url.username || url.password) throw Error('unsafe redirect');
    return 'http://' + req.headers.host + url.pathname + url.search + url.hash;
  }
  const probe = (req, cookie) => probeAuth({targetHost,targetPort,authority:upstreamAuthority(req),timeout,cookie,modern});
  function valid(req) {
    return (allowed.has(req.headers.host) || (wildcardIPv4 && ipv4Authority(req.headers.host))) &&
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
      const state = await probe(req);
      if (state === 'unavailable' || state === 'authenticated') return 503;
      if (isHealth) return 204;
      if (isSetup && state !== 'pending_setup') return 403;
      if (isLogin && req.method === 'POST' && state === 'pending_setup') return 403;
      return 200;
    }
    const state = await probe(req, req.headers.cookie);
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
      const upstream = http.request({hostname:targetHost,port:targetPort,method:req.method,path:req.url,headers:requestHeaders(req),agent:false}, incoming => {
        const responseHeaders = headersFor(incoming.headers,authority);
        delete responseHeaders.host;
        const translated = upstreamAuthority(req) !== req.headers.host;
        try {
          if (translated && responseHeaders.location) responseHeaders.location = publicRedirect(responseHeaders.location,req);
        } catch { incoming.resume(); return answer(res,502,'DSH 返回的跳转地址无效'); }
        if (translated && req.method === 'POST' && [LOGIN,SETUP].includes(pathOf(req))) {
          // 插件的 JSON redirect 携带核心启动凭据，仅将同源跳转转换回浏览器地址。
          // 不记录响应，不处理其他 API 内容，不把凭据发送至第三方 origin。
          const chunks = []; let size = 0;
          incoming.on('error', () => { if (!res.headersSent) answer(res,502,'DSH 认证响应读取失败'); else res.destroy(); });
          incoming.on('data', chunk => {
            size += chunk.length;
            if (size > 65536) { incoming.destroy(); if (!res.headersSent) answer(res,502,'DSH 认证响应超限'); }
            else chunks.push(chunk);
          });
          incoming.on('end', () => {
            if (res.headersSent || res.destroyed) return;
            try {
              if (responseHeaders['content-encoding'] && responseHeaders['content-encoding'] !== 'identity') throw Error('encoded auth response');
              const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
              if (body.redirect !== undefined) body.redirect = publicRedirect(body.redirect,req);
              const data = Buffer.from(JSON.stringify(body));
              delete responseHeaders['content-encoding'];
              delete responseHeaders.etag;
              responseHeaders['content-length'] = data.length;
              responseHeaders['cache-control'] = 'no-store';
              res.writeHead(incoming.statusCode ?? 502,responseHeaders);
              res.end(data);
            } catch { answer(res,502,'DSH 认证响应无效'); }
          });
          return;
        }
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
      const upstream = http.request({hostname:targetHost,port:targetPort,method:req.method,path:req.url,headers:requestHeaders(req,true),agent:false});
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
  const server = createGateway({targetHost:process.env.DSH_INTERNAL_IP,targetPort:3081,authority:process.env.DSH_PUBLIC_AUTHORITY,trustedAuthorities:(process.env.DSH_TRUSTED_AUTHORITIES || '').split(',').filter(Boolean),wildcardIPv4:process.env.DSH_BIND_IP === '0.0.0.0'});
  server.listen(3080,'0.0.0.0');
}
