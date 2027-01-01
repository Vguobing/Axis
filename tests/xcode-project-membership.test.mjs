// Xcode's OpenStep plist parser silently uses the last duplicate object ID.
// Detect collisions before building: source files must resolve through their
// actual PBXBuildFile -> PBXFileReference IDs in the Runner target.
import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';

const project=new URL('../apps/axis_client/macos/Runner.xcodeproj/project.pbxproj',import.meta.url);
const ID='[A-F0-9]{24}';
const section=(text,name)=>{
  const result=new RegExp(`/\\* Begin ${name} section \\*/([\\s\\S]*?)/\\* End ${name} section \\*/`).exec(text)?.[1];
  assert.ok(result,`${name} section missing`);return result;
};
function uniqueObjectDefinitions(text){
  const IDs=[...text.matchAll(new RegExp(`^\\t\\t(${ID})(?: /\\*[^\\n]*?\\*/)? = \\{`, 'gm'))].map(m=>m[1]);
  assert.ok(IDs.length>30,'project object inventory missing');
  assert.deepEqual(IDs.filter((id,i)=>IDs.indexOf(id)!==i),[],'duplicate PBX object IDs silently override source registrations');
  return IDs;
}
function runnerSources(text){
  const targets=section(text,'PBXNativeTarget');
  const runner=new RegExp(`^\\t\\t${ID} /\\* Runner \\*/ = \\{([\\s\\S]*?)^\\t\\t\\};`,'m').exec(targets)?.[1];
  assert.ok(runner,'Runner native target missing');
  const phase=new RegExp(`^\\t\\t\\t\\t(${ID}) /\\* Sources \\*/,`,'m').exec(runner)?.[1];
  assert.ok(phase,'Runner Sources phase missing');
  const sources=section(text,'PBXSourcesBuildPhase');
  const actual=new RegExp(`^\\t\\t${phase} /\\* Sources \\*/ = \\{([\\s\\S]*?)^\\t\\t\\};`,'m').exec(sources)?.[1];
  assert.ok(actual,'Runner Sources phase not defined');
  const buildIds=[...actual.matchAll(new RegExp(`^\\t\\t\\t\\t(${ID}) /\\*[^\\n]*?\\*/,`,'gm'))].map(m=>m[1]);
  assert.equal(new Set(buildIds).size,buildIds.length,'duplicate member in Runner Sources');
  const buildFiles=section(text,'PBXBuildFile');
  const refs=section(text,'PBXFileReference');
  return buildIds.map(id=>{
    const build=new RegExp(`^\\t\\t${id} /\\*[^\\n]*?\\*/ = \\{[^\\n]*?fileRef = (${ID}) /\\*[^\\n]*?\\*/;`,'m').exec(buildFiles);
    assert.ok(build,`Runner source ${id} has no build-file reference`);
    const ref=new RegExp(`^\\t\\t${build[1]} /\\*[^\\n]*?\\*/ = \\{[^\\n]*?path = (?:"([^"]+)"|([^;]+));`,'m').exec(refs);
    assert.ok(ref,`Runner source ${id} has no file reference path`);
    return {id,ref:build[1],path:ref[1]??ref[2]};
  });
}

test('macOS Xcode project object IDs are unique and Runner registers both native authority features',async()=>{
  const text=await readFile(project,'utf8');uniqueObjectDefinitions(text);
  const sources=runnerSources(text);
  assert.equal(new Set(sources.map(x=>x.ref)).size,sources.length,'multiple Runner build files resolve to the same source file');
  for(const required of ['AxisLocalProjectPreview.swift','AxisNativeModelQALauncher.swift','AxisNativeModelQAChannel.swift','AxisNativeModelQAVerifier.swift']){
    const matches=sources.filter(file=>file.path===required);
    assert.equal(matches.length,1,`${required} must compile exactly once in actual Runner target`);
    await readFile(new URL('../apps/axis_client/macos/Runner/'+required,import.meta.url));
  }
});

test('regression rejects duplicate Xcode object definitions even if comments distinguish files',()=>{
  const duplicate='\t\tA0E960030000000000000001 /* Launcher */ = {isa = PBXBuildFile; };\n\t\tA0E960030000000000000001 /* Preview */ = {isa = PBXBuildFile; };\n';
  // Add valid unique entries so the inventory guard is independently passed.
  const fixtures=Array.from({length:31},(_,i)=>'\t\t'+i.toString(16).toUpperCase().padStart(24,'0')+' = {isa = PBXBuildFile; };\n').join('');
  assert.throws(()=>uniqueObjectDefinitions(duplicate+fixtures),/duplicate PBX object IDs/);
});
