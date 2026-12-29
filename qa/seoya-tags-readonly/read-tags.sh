#!/usr/bin/env bash
# One conditional read. No container start/restart, worker, model generation, broker or public GET.
set -euo pipefail
umask 077
exec 3>&1;exec >/dev/null 2>&1
[[ "${BK_SEOYA_TAGS_APPROVED:-}" == YES_ACTIVE_EXISTING_ENGINE_METADATA_ONLY ]]
python3 -I -B - <<'PY' >&3
import subprocess,json,base64,re
PIN='6467b5fd1dd41b31569d53f7286b0db4250515449471171370b38a96ba2216fc'
MODEL='qwen2.5:0.5b'
d=dict(schema='BK-SEOYA-TAGS-READONLY-V1',code='CHECK_NOT_COMPLETED',engineActive=0,internalNetwork=0,tagsAttempted=0,tagsSucceeded=0,modelGeneration=0,brokerCalls=0,publicGet=0,restart=0,pin=PIN)
def cmd(args,timeout=4):
    return subprocess.run(args,capture_output=True,timeout=timeout,check=True).stdout.decode().strip()
def run():
    ids=cmd(['docker','ps','--filter','label=com.docker.compose.project=bk-ai-workers-local','--filter','label=com.docker.compose.service=ollama','--format','{{.ID}}']).splitlines()
    if not ids:d['code']='ENGINE_STOPPED';return
    if len(ids)!=1 or not re.fullmatch('[a-f0-9]{12,64}',ids[0]):d['code']='ENGINE_ID_AMBIGUOUS';return
    rid=ids[0];d['engineActive']=1
    if cmd(['docker','inspect','--format','{{.State.Running}} {{.Config.Image}} {{.HostConfig.NetworkMode}}',rid])!='true ollama/ollama@sha256:668c3d617fb5909328accbb74eb435e2fde5573a6b8227636c6d90fa0abf52b5 bk-ai-workers-local-inference':
        d['code']='ENGINE_IDENTITY_NOT_MATCHED';return
    if cmd(['docker','network','inspect','--format','{{.Internal}}','bk-ai-workers-local-inference'])!='true' or cmd(['docker','port',rid]):
        d['code']='NETWORK_NOT_MATCHED';return
    d['internalNetwork']=1
    tools=cmd(['docker','exec',rid,'/bin/sh','-c','command -v curl || true'])
    if tools not in ('/usr/bin/curl','/bin/curl','/usr/local/bin/curl'):d['code']='NO_EXISTING_HTTP_CLIENT';return
    d['tagsAttempted']=1
    b=cmd(['docker','exec',rid,tools,'-fsS','--noproxy','*','--proto','=http','--max-time','5','--max-filesize','65536','http://127.0.0.1:11434/api/tags'],timeout=7)
    if len(b.encode())>65536:d['code']='TAGS_TOO_LARGE';return
    data=json.loads(b);models=data.get('models')
    if not isinstance(models,list) or not all(isinstance(x,dict) for x in models):d['code']='TAGS_SCHEMA';return
    d['tagsSucceeded']=1
    # Only count exact expected model records, do not output other model metadata.
    byname=[x for x in models if x.get('name')==MODEL]
    bymodel=[x for x in models if x.get('model')==MODEL]
    both=[x for x in byname if x.get('model')==MODEL]
    d.update(nameMatches=len(byname),modelFieldMatches=len(bymodel),bothMatches=len(both))
    if len(both)!=1:d['code']='TAGS_NOT_UNIQUE';return
    x=both[0];digest=x.get('digest','')
    if not isinstance(digest,str) or not re.fullmatch(r'(?:sha256:)?[a-f0-9]{64}',digest):d['code']='TAGS_DIGEST_FORMAT';return
    d['actualDigest']=digest.removeprefix('sha256:');d['pinMatches']=int(d['actualDigest']==PIN)
    d['remoteFlag']=int(bool(x.get('remote_host') or x.get('remote_model')))
    d['code']='TAGS_CONFIRMED' if d['pinMatches'] and not d['remoteFlag'] else ('TAGS_DIGEST' if not d['pinMatches'] else 'TAGS_REMOTE')
try:run()
except subprocess.TimeoutExpired:d['code']='READ_TIMEOUT'
except subprocess.CalledProcessError:d['code']='READ_REFUSED'
except Exception:d['code']='READ_INVALID'
print('BKSEOTAGS1:'+base64.b64encode(json.dumps(d,sort_keys=True,separators=(',',':')).encode()).decode())
PY
