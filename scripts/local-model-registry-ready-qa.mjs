// Manual owner-authorized local QA: explicit known GGUF -> candidate registry
// -> independent signed runtime ready, zero inference. Not production or verify().
import assert from 'node:assert/strict';
import {createLocalModelArtifactRegistry,reopenLocalModelArtifactRegistry} from '../services/host/local_model_artifact_registry.mjs';
import {openRegisteredLocalWorkbenchCandidateHost} from '../services/host/local_workbench_candidate_host.mjs';
const [flag,filePath,...extra]=process.argv.slice(2);
assert(flag==='--actual-local-only'&&filePath&&!extra.length);
let registry,host;
try{
  registry=await createLocalModelArtifactRegistry();
  const imported=await registry.importSelectedFile({filePath,displayName:'Qwen 0.5B',limits:{contextTokens:1024,maxOutputTokens:128,requestTimeoutMs:120000}});
  assert.equal(imported.artifactStatus,'prepared_candidate');
  const {profileId,descriptorDigest,descriptor}=imported.profile;
  assert.equal(descriptor.artifact.weightSha256,'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32');
  assert.equal(descriptor.artifact.sizeBytes,491400064);
  console.log('ACTUAL_LOCAL_ARTIFACT_PREPARED');
  const pre=await registry.list();assert.equal(pre.length,1);
  const {registryPath,registryId}=registry;await registry.close();registry=await reopenLocalModelArtifactRegistry({registryPath,registryId});
  const after=await registry.list();assert.equal(JSON.stringify(pre),JSON.stringify(after));
  host=await openRegisteredLocalWorkbenchCandidateHost({registry,profileId,descriptorDigest});
  const s=host.snapshotForQa(),w=s.workbench;
  assert.equal(w.localCandidate.state,'ready');assert.equal(w.modelCalls,0);assert.equal(w.messages.length,0);
  console.log('ACTUAL_REGISTERED_MODEL_READY_PASS registry_reopened=true fixed_weight_verified=true model_calls=0');
}catch(e){console.error('REGISTRY_QA_FAILED',e?.name??'Error');process.exitCode=1;}
finally{if(host)await host.close();if(registry)await registry.close();console.log('OWNED_REGISTRY_AND_RUNTIME_CLOSED');}
