// Fixed synthetic child; never imports or launches Ollama. No model paths supplied.
import http from 'node:http';
import {readdirSync} from 'node:fs';
import {join} from 'node:path';
const expected=['HOME','LANG','OLLAMA_HOST','OLLAMA_MODELS','OLLAMA_NO_CLOUD','PATH','TMPDIR'].sort();
const root=process.cwd();
if(Object.keys(process.env).filter(k=>k!=='__CF_USER_TEXT_ENCODING').sort().join(',')!==expected.join(',')||process.env.HOME!==join(root,'home')||process.env.OLLAMA_MODELS!==join(root,'models')||process.env.TMPDIR!==join(root,'tmp')||process.env.OLLAMA_NO_CLOUD!=='1'||process.env.OLLAMA_HOST!=='127.0.0.1:0'||readdirSync(process.env.HOME).length||readdirSync(process.env.OLLAMA_MODELS).length||!process.send)process.exit(2);
const server=http.createServer((req,res)=>{if(req.method!=='GET'||req.url!=='/api/version'){res.writeHead(404);res.end();return;}res.writeHead(200,{'content-type':'application/json'});res.end(JSON.stringify({version:'synthetic-no-model'}));});
const stop=()=>{server.closeAllConnections();server.close(()=>process.exit(0));};
process.once('SIGTERM',stop);process.once('disconnect',stop);setTimeout(stop,5000).unref();
server.listen(0,'127.0.0.1',()=>process.send({kind:'synthetic_ready',port:server.address().port}));
