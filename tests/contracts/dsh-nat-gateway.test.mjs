import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import { networkInterfaces } from 'node:os';
import { once } from 'node:events';
import { createGateway } from '../../deepseek-harness/deploy/auth-gateway.mjs';

const ip = Object.values(networkInterfaces()).flat().find(x=>x.family==='IPv4'&&!x.internal)?.address;
const authority = '10.0.0.5:7024', external = '203.0.113.42:7024';
const login = '/dsh-webui-auth/login';
test('NAT IPv4 经同源检查、核心 Host 转换与插件会话认证', {skip:!ip}, async t=>{
  let last;
  const upstream=http.createServer((req,res)=>{
    last=req.headers;
    if(req.headers.host!==authority){res.writeHead(403);return res.end();}
    if(req.url==='/dsh-webui-auth/status'){
      if(req.headers.cookie!=='valid=yes'){res.writeHead(401);return res.end(JSON.stringify({error:'unauthorized'}));}
      return res.end(JSON.stringify({enabled:true,carrier:'session',gate:{ok:true},fallback:'resource'}));
    }
    if(req.url===login && req.method==='POST'){
      res.writeHead(200,{'content-type':'application/json','set-cookie':'valid=yes; Path=/; HttpOnly'});
      return res.end(JSON.stringify({ok:true,redirect:'http://'+authority+'/?token=synthetic'}));
    }
    res.end('ok');
  });
  upstream.on('upgrade',(req,socket)=>{
    last=req.headers;
    socket.end('HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n');
  });
  upstream.listen(0,ip);await once(upstream,'listening');
  const gateway=createGateway({targetHost:ip,targetPort:upstream.address().port,authority,wildcardIPv4:true});
  gateway.listen(0,'127.0.0.1');await once(gateway,'listening');
  t.after(()=>{gateway.closeAllConnections();upstream.closeAllConnections();gateway.close();upstream.close();});
  const port=gateway.address().port;
  const request=(path,method='GET',headers={})=>new Promise((resolve,reject)=>{
    const r=http.request({hostname:'127.0.0.1',port,path,method,headers:{host:external,...headers},agent:false},res=>{
      let data='';res.setEncoding('utf8');res.on('data',s=>data+=s);res.on('end',()=>resolve({status:res.statusCode,headers:res.headers,data}));
    });r.on('error',reject);r.end();
  });
  const ws=(cookie,origin)=>new Promise((resolve,reject)=>{
    const s=net.connect(port,'127.0.0.1',()=>s.write('GET /api/remote.mux HTTP/1.1\r\nHost: '+external+'\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nOrigin: '+origin+'\r\n'+(cookie?'Cookie: '+cookie+'\r\n':'')+'\r\n'));
    s.setTimeout(5000,()=>{s.destroy();reject(Error('timeout'));});s.on('error',reject);s.once('data',d=>{s.destroy();resolve(Number(d.toString().split(' ')[1]));});
  });
  assert.equal((await request(login)).status,200);
  assert.equal((await request('/api/protected')).status,401);
  assert.equal((await request(login,'POST',{origin:'http://evil.example'})).status,400);
  for(const host of ['evil.example:7024','203.0.113.42:9999','0.0.0.0:7024','127.1:7024']){
    assert.equal((await request(login,'GET',{host})).status,400);
  }
  const result=await request(login,'POST',{origin:'http://'+external,'accept-encoding':'gzip'});
  assert.equal(result.status,200);
  assert.equal(JSON.parse(result.data).redirect,'http://'+external+'/?token=synthetic');
  assert.equal(last.host,authority);
  assert.equal(last.origin,'http://'+authority);
  assert.equal(last['accept-encoding'],undefined);
  assert.equal((await request('/api/protected','GET',{cookie:'valid=yes'})).status,200);
  assert.equal(await ws(null,'http://'+external),401);
  assert.equal(await ws('valid=yes','http://evil.example'),400);
  assert.equal(await ws('valid=yes','http://'+external),101);
  assert.equal(last.host,authority);
  assert.equal(last.origin,'http://'+authority);
  const fixed=createGateway({targetHost:ip,targetPort:upstream.address().port,authority});
  fixed.listen(0,'127.0.0.1');await once(fixed,'listening');
  t.after(()=>{fixed.closeAllConnections();fixed.close();});
  const status=await new Promise((resolve,reject)=>http.get({hostname:'127.0.0.1',port:fixed.address().port,path:login,headers:{host:external}},r=>{r.resume();resolve(r.statusCode);}).on('error',reject));
  assert.equal(status,400);
});
