import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import { networkInterfaces } from 'node:os';
import { once } from 'node:events';
import { createGateway } from '../../deepseek-harness/deploy/auth-gateway.mjs';
const ip = Object.values(networkInterfaces()).flat().find(x=>x.family==='IPv4'&&!x.internal)?.address;
const host = 'dsh.example:3080';
const login = '/dsh-webui-auth/login', setup = '/dsh-webui-auth/setup';
async function fixture(t, trustedAuthorities = [], modern = false) {
  const f = {state:'pending', calls:[]};
  const upstream = http.createServer((req,res)=>{
    f.calls.push({url:req.url,headers:req.headers});
    if (req.url === '/dsh-webui-auth/status') {
      const cookie = req.headers.cookie;
      const session = cookie === 'valid=yes';
      if(modern) {
        if(f.state==='missing'){res.writeHead(404);return res.end('missing');}
        if(!session){res.writeHead(401);return res.end('unauthorized');}
        return res.end(JSON.stringify({enabled:true,disabled:false,supported:f.state!=='broken',carrier:f.state==='host'?'token':'session'}));
      }
      if(f.state==='missing'){res.writeHead(404);return res.end('missing');}
      if(f.state==='configured'&&!session){res.writeHead(401);return res.end(JSON.stringify({error:'unauthorized'}));}
      res.end(JSON.stringify({enabled:f.state!=='pending',carrier:f.state==='host'?'host':session?'session':null,gate:{ok:f.state!=='broken'},fallback:'resource'}));
    } else if (modern && req.url === '/' && !req.headers.cookie) {
      res.writeHead(f.state==='broken'?200:302,{location:login});res.end();
    } else if (modern && req.url === login && req.method === 'GET') {
      res.writeHead(200);res.end('var MODE = "'+(f.state==='pending'?'setup':'login')+'";');
    } else {res.writeHead(200,{'set-cookie':['test=one','test2=two']});res.end('upstream');}
  });
  upstream.on('upgrade',(req,socket)=>{f.calls.push({url:req.url,headers:req.headers});socket.end('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n');});
  upstream.listen(0,ip);await once(upstream,'listening');
  const gateway = createGateway({targetHost:ip,targetPort:upstream.address().port,authority:host,trustedAuthorities,modern});
  gateway.listen(0,'127.0.0.1');await once(gateway,'listening');
  t.after(()=>{gateway.closeAllConnections();upstream.closeAllConnections();gateway.close();upstream.close();});
  const port=gateway.address().port;
  f.request=(path,method='GET',headers={})=>new Promise((resolve,reject)=>{
    const r=http.request({hostname:'127.0.0.1',port,path,method,headers:{host,...headers},agent:false},res=>{res.resume();res.on('end',()=>resolve({status:res.statusCode,headers:res.headers}));});r.on('error',reject);r.end();
  });
  f.ws=(headers={}, requestHost=host)=>new Promise((resolve,reject)=>{
    const s=net.connect(port,'127.0.0.1',()=>{s.write(`GET /api/remote.mux HTTP/1.1\r\nHost: ${requestHost}\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n${Object.entries(headers).map(([k,v])=>`${k}: ${v}\r\n`).join('')}\r\n`);});
    s.setTimeout(5000,()=>{s.destroy();reject(Error('timeout'));});s.on('error',reject);s.once('data',d=>{s.destroy();resolve(Number(d.toString().split(' ')[1]));});
  });return f;
}
const opts={skip:!ip};
test('初始化前仅开放登录、setup，拒绝 API、资源、WS',opts,async t=>{const f=await fixture(t);assert.equal((await f.request('/')).status,302);assert.equal((await f.request(login)).status,200);assert.equal((await f.request(setup,'POST')).status,200);assert.equal((await f.request('/api/rpc','POST')).status,401);assert.equal((await f.request('/plugins/events')).status,401);assert.equal((await f.request('/assets/app.js')).status,401);assert.equal(await f.ws(),401);});
test('插件未加载或路由保护异常时拒绝访问',opts,async t=>{const f=await fixture(t);for(const state of ['missing','broken']){f.state=state;assert.equal((await f.request(login)).status,503);assert.equal((await f.request('/api/rpc')).status,503);assert.equal((await f.request('/__easy_dsh_health')).status,503);}});
test('已初始化后匿名无法访问，登录可用，重复初始化被拒绝',opts,async t=>{const f=await fixture(t);f.state='configured';assert.equal((await f.request('/')).headers.location,login);assert.equal((await f.request(login,'POST')).status,200);assert.equal((await f.request(setup,'POST')).status,403);assert.equal((await f.request('/api/rpc')).status,401);assert.equal(await f.ws(),401);});
test('有效插件会话转发 HTTP、Cookie 和 WebSocket',opts,async t=>{const f=await fixture(t);f.state='configured';const res=await f.request('/api/rpc','POST',{cookie:'valid=yes','x-forwarded-for':'bad','forwarded':'bad'});assert.equal(res.status,200);assert.deepEqual(res.headers['set-cookie'],['test=one','test2=two']);const call=f.calls.find(x=>x.url==='/api/rpc');assert.equal(call.headers['x-forwarded-for'],undefined);assert.equal(call.headers.forwarded,undefined);assert.equal(await f.ws({Cookie:'valid=yes'}),101);});
test('拒绝宿主直连身份、错误 Host 和编码路径绕过',opts,async t=>{const f=await fixture(t);f.state='host';assert.equal((await f.request('/api/rpc')).status,503);f.state='pending';assert.equal((await f.request(login,'GET',{host:'wrong'})).status,400);assert.equal((await f.request('/dsh-webui-auth/%6cogin')).status,401);assert.equal((await f.request('//dsh-webui-auth/login')).status,400);assert.equal((await f.request('/dsh-webui-auth/login/../api')).status,401);});
test('拒绝回环地址作为后端',()=>assert.throws(()=>createGateway({targetHost:'127.0.0.1',targetPort:3081,authority:host})));

test('新版认证契约：初始化、会话、拒绝核心 Token 和未启用闸门',opts,async t=>{
  const f=await fixture(t,[],true);
  assert.equal((await f.request('/__easy_dsh_health')).status,204);
  assert.equal((await f.request(setup,'POST')).status,200);
  assert.equal((await f.request('/api/rpc')).status,401);
  f.state='configured';
  assert.equal((await f.request(setup,'POST')).status,403);
  assert.equal((await f.request('/api/rpc','GET',{cookie:'valid=yes'})).status,200);
  assert.equal(await f.ws({Cookie:'valid=yes'}),101);
  f.state='host';
  assert.equal((await f.request('/api/rpc','GET',{cookie:'valid=yes'})).status,503);
  f.state='broken';
  assert.equal((await f.request('/__easy_dsh_health')).status,503);
  assert.equal((await f.request('/api/rpc','GET',{cookie:'valid=yes'})).status,503);
});
