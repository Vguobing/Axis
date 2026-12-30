// Source regression: old Dart TLS has known real FD cancellation failures;
// never wire it (directly, re-exported, conditional import or part) into app.
// No process, network, app or phone is started by these tests.
import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync,readdirSync} from 'node:fs';
import {join,relative,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
const repo=join(dirname(fileURLToPath(import.meta.url)),'..'),lib=join(repo,'apps/axis_client/lib');
const oldNames=new Set(['remote_transport.dart','remote_der.dart']);
function dartFiles(dir){return readdirSync(dir,{withFileTypes:true}).flatMap(e=>e.isDirectory()?dartFiles(join(dir,e.name)):e.isFile()&&e.name.endsWith('.dart')?[join(dir,e.name)]:[]);}
// Conservative scan of directive source. All SDK-supported directive URI
// spellings (relative, package, conditional and escaped) must be inspected.
// Reject escaped spellings rather than trying to implement Dart interpolation.
function violations(text){
  const hits=[];
  for(const directive of text.matchAll(/\b(?:import|export|part)\s*(?:\/\*[\s\S]*?\*\/\s*|\/\/[^\n]*\n\s*)*(?:r?[\"'])[\s\S]*?;/gm)){
    for(const raw of directive[0].matchAll(/(['"])([^'"\r\n]*)\1/g)){
      const uri=raw[2];if(uri.includes('\\')||uri.includes('%')||oldNames.has(uri.split('/').at(-1)))hits.push(uri);
    }
  }
  return hits;
}
test('guard rejects direct, package, re-export, relative, conditional and escaped legacy TLS dependency',()=>{
  for(const sample of ["import 'remote_transport.dart';", "export 'package:axis_client/remote_transport.dart';", "import '../remote_der.dart' as x;", "import 'safe.dart'\n if (dart.library.io) 'remote_transport.dart';", "part 'remote_der.dart';", "import 'remote\\u005ftransport.dart';", "import '%72emote_transport.dart';", "import/* comment */'remote_transport.dart';", "/* before */ import r'remote_der.dart';"]){assert.equal(violations(sample).length,1);}
  assert.deepEqual(violations("import 'native_remote_wire.dart';\nexport 'remote_contract.dart';"),[]);
});
test('all shipped app library sources exclude legacy Dart TLS dependency and direct RemoteTransport.open',()=>{
  for(const path of dartFiles(lib)){
    const rel=relative(lib,path);if(oldNames.has(rel))continue; // legacy experiment files only
    const code=readFileSync(path,'utf8');assert.deepEqual(violations(code),[],rel);
    assert.doesNotMatch(code,/\bRemoteTransport\s*\.\s*open\s*\(/,rel);
  }
});
test('actual Flutter remote entrypoint defaults to native wire and pinned Swift channel, not alternate TLS fallback',()=>{
  const main=readFileSync(join(lib,'main.dart'),'utf8'),home=readFileSync(join(lib,'remote_axis_home.dart'),'utf8'),session=readFileSync(join(lib,'remote_session.dart'),'utf8'),wire=readFileSync(join(lib,'native_remote_wire.dart'),'utf8');
  const native=readFileSync(join(repo,'apps/axis_client/ios/Runner/AxisRemoteTransportChannel.swift'),'utf8');
  assert.match(main,/import ['"]remote_axis_home\.dart['"]/);assert.match(main,/\bRemoteAxisHome\s*\(/);
  assert.match(home,/this\.sessionFactory\s*=\s*_nativeSession/);assert.match(home,/RemoteSession\s*\(\s*scope:\s*scope,\s*wire:\s*const NativeRemoteWire\(\)\s*,?\s*\)/);
  assert.match(session,/import ['"]native_remote_wire\.dart['"]/);assert.match(session,/final RemoteWire wire;/);assert.match(session,/await wire\.close\(handle\)/);
  assert.match(wire,/MethodChannel\(['"]axis\/remote-transport['"]\)/);assert.match(native,/AxisPinnedRemoteTransport\(scope:\s*\$0\)/);
  assert.match(native,/current\.transport\.close\(\)/);
});
