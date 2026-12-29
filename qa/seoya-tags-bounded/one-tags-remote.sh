#!/usr/bin/env bash
# Owner approved only: existing engine start, single local metadata GET, stop.
set -euo pipefail
umask 077
exec 3>&1
exec >/dev/null 2>&1
[[ "${BK_SEOYA_TAGS_APPROVED:-}" == YES_BOUNDED_EXISTING_ENGINE_ONE_TAGS ]]
project=bk-ai-workers-local; network=bk-ai-workers-local-inference
pilot="$HOME/bk-ollama-pilot-20261229"
rid=''; started=0; phase=PREFLIGHT; stopped=0; hbefore=0; hafter=0; baseline=0; after=0; minmem=0; mindisk=0; tagsAttempted=0; tagsResult='-'
health(){ curl -fsS --noproxy '*' --proto '=http' --max-time 4 --max-filesize 4096 --write-out '\n%{http_code}\n%{time_total}' http://127.0.0.1:8787/api/health 2>/dev/null | python3 -c 'import sys,json; b,c,t=sys.stdin.buffer.read(4200).rsplit(b"\n",2); assert c==b"200" and json.loads(b).get("ok") is True; print(round(float(t)*1000))'; }
measure(){ mem="$(awk '/^MemAvailable:/{print $2;exit}' /proc/meminfo)";disk="$(df -Pk "$dockerroot"|awk 'NR==2{print $4}')";[[ "$mem" =~ ^[0-9]+$ && "$disk" =~ ^[0-9]+$ ]];(( minmem==0 || mem<minmem ))&&minmem="$mem"||:;(( mindisk==0 || disk<mindisk ))&&mindisk="$disk"||:; }
guard(){ measure;((mem>=786432&&disk>=5242880));local h;h="$(health)";((h<=baseline*3+500)); }
finish(){
 trap - EXIT INT TERM HUP;set +e
 if ((started)) && [[ -n "$rid" ]];then
    timeout 35s docker stop --time 20 "$rid" >/dev/null 2>&1
    if [[ "$(docker inspect --format '{{.State.Running}}' "$rid" 2>/dev/null)" == true ]];then timeout 10s docker kill "$rid" >/dev/null 2>&1;fi
 fi
 local active portstate netstate
 active="$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')"; ar=$?
 portstate="$(ss -H -ltn|awk '$4 ~ /:11434$/{n++} END{print n+0}')";pr=$?
 netstate="$(docker network inspect --format '{{.Internal}} {{len .Containers}}' "$network" 2>/dev/null)";nr=$?
 if [[ $ar -eq 0 && $pr -eq 0 && $nr -eq 0 && -z "$active" && "$portstate" == 0 && "$netstate" == 'true 0' ]] && [[ -z "$rid" || "$(docker inspect --format '{{.State.Running}}' "$rid")" == false ]];then stopped=1;fi
 if after="$(health)";then hafter=1;else after=0;fi
 python3 - "$phase" "$started" "$stopped" "$hbefore" "$hafter" "$baseline" "$after" "$minmem" "$mindisk" "$tagsAttempted" "$tagsResult" <<'PY' >&3
import sys,json,base64
p=sys.argv
d=dict(schema='BK-SEOYA-ONE-TAGS-V1',phase=p[1],started=int(p[2]),stopped=int(p[3]),healthBefore=int(p[4]),healthAfter=int(p[5]),baselineMs=int(p[6]),afterMs=int(p[7]),minMemKiB=int(p[8]),minDiskKiB=int(p[9]),tagsAttempted=int(p[10]),modelGeneration=0,brokerCalls=0,publicGet=0)
if p[11]!='-':d['tags']=json.loads(base64.b64decode(p[11],validate=True))
d['complete']=int(d['phase']=='TAGS_CAPTURED' and d['started']==d['stopped']==d['healthBefore']==d['healthAfter']==1 and d['tagsAttempted']==1 and d['afterMs']<=d['baselineMs']*3+500)
b=json.dumps(d,sort_keys=True,separators=(',',':')).encode();assert len(b)<4096
print('BKSEOTAGS2:'+base64.b64encode(b).decode())
PY
 exit 0
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
# Exact existing container only; do not create/pull/reconfigure.
[[ -d "$pilot" && ! -L "$pilot" && -f "$pilot/docker-compose.ollama.yml" && ! -L "$pilot/docker-compose.ollama.yml" ]]
[[ "$(sha256sum "$pilot/docker-compose.ollama.yml"|cut -d' ' -f1)" == e85c2997159565106f04d490e735d3e6ecb5f9d4da87fc59687754f1b6bfef91 ]]
[[ "$(sha256sum "$pilot/docker-compose.ollama.original.yml"|cut -d' ' -f1)" == f9e6de64eb05b07f939a8ec36b3edcea2c85074397d5bf1bd838e2ab9c8e5667 ]]
[[ -z "$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')" ]]
[[ "$(docker network inspect --format '{{.Internal}} {{len .Containers}}' "$network")" == 'true 0' ]]
[[ "$(ss -H -ltn|awk '$4 ~ /:11434$/{n++} END{print n+0}')" == 0 ]]
rid="$(docker ps -a --filter "label=com.docker.compose.project=$project" --filter 'label=com.docker.compose.service=ollama' --format '{{.ID}}')"
[[ "$rid" =~ ^[a-f0-9]{12,64}$ ]]
[[ "$(docker inspect --format '{{.State.Running}} {{.Config.Image}} {{.HostConfig.Memory}} {{.HostConfig.MemorySwap}} {{.HostConfig.NanoCpus}} {{.HostConfig.PidsLimit}} {{.HostConfig.NetworkMode}} {{.HostConfig.ReadonlyRootfs}}' "$rid")" == 'false ollama/ollama@sha256:668c3d617fb5909328accbb74eb435e2fde5573a6b8227636c6d90fa0abf52b5 1342177280 1342177280 1000000000 128 bk-ai-workers-local-inference true' ]]
[[ -z "$(docker port "$rid")" ]]
docker inspect --format '{{json .Config.Env}}' "$rid"|python3 -c 'import sys,json;e=json.load(sys.stdin);assert "OLLAMA_NO_CLOUD=1" in e and "OLLAMA_CONTEXT_LENGTH=2048" in e and "OLLAMA_MODELS=/root/.ollama/models" in e'
# Prior verified compose pins the exact raw manifest SHA in its engine entrypoint; confirm already existing container does too.
docker inspect --format '{{json .Config.Cmd}}' "$rid"|python3 -c 'import sys,json;x=json.load(sys.stdin);assert isinstance(x,list) and len(x)==1 and "6467b5fd1dd41b31569d53f7286b0db4250515449471171370b38a96ba2216fc" in x[0] and "/root/.ollama/models/manifests/registry.ollama.ai/library/qwen2.5/0.5b" in x[0] and "exec ollama serve" in x[0]'
dockerroot="$(docker info --format '{{.DockerRootDir}}')";[[ -d "$dockerroot" && $(nproc) -ge 2 ]]
baseline="$(health)";hbefore=1
for _ in 1 2 3;do measure;((mem>=2621440&&disk>=5242880));sleep 1;done
phase=START_ENGINE
# Set cleanup flag before start so interrupted startup cannot escape cleanup.
started=1
timeout 15s docker start "$rid"
phase=WAIT_READY
for _ in $(seq 1 12);do guard;s="$(docker inspect --format '{{.State.Health.Status}}' "$rid")";[[ "$s" != unhealthy ]];[[ "$s" != healthy ]]||break;sleep 5;done
[[ "$s" == healthy ]]
[[ "$(docker network inspect --format '{{.Internal}} {{len .Containers}}' "$network")" == 'true 1' ]]
[[ -z "$(docker port "$rid")" && "$(ss -H -ltn|awk '$4 ~ /:11434$/{n++} END{print n+0}')" == 0 ]]
# Host bridge path to exact private container IP, verified subnet, no worker or additional container.
ip="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$rid")"
subnet="$(docker network inspect --format '{{range .IPAM.Config}}{{.Subnet}}{{end}}' "$network")"
python3 - "$ip" "$subnet" <<'PY'
import ipaddress,sys
a=ipaddress.ip_address(sys.argv[1]);n=ipaddress.ip_network(sys.argv[2]);assert a.version==n.version==4 and a in n and a.is_private and not a.is_loopback and a!=n.network_address and a!=n.broadcast_address
PY
guard;phase=ONE_TAGS_GET;tagsAttempted=1
# One direct HTTP GET, no redirect, proxy, fallback or generation. Result contains only pinned model metadata.
tagsResult="$(timeout --signal=TERM --kill-after=2s 9 python3 -I -B - "$ip" <<'PY'
import sys,http.client,json,base64,re
PIN='6467b5fd1dd41b31569d53f7286b0db4250515449471171370b38a96ba2216fc';MODEL='qwen2.5:0.5b'
d=dict(code='TAGS_FAILED',pin=PIN)
c=http.client.HTTPConnection(sys.argv[1],11434,timeout=5)
try:
 c.request('GET','/api/tags',headers={'Accept':'application/json','Accept-Encoding':'identity','Connection':'close'})
 r=c.getresponse();d['httpStatus']=r.status
 if r.status!=200:d['code']='TAGS_HTTP'
 else:
  b=r.read(65537)
  if len(b)>65536:d['code']='TAGS_LIMIT'
  else:
   data=json.loads(b);m=data.get('models')
   if not isinstance(m,list) or not all(isinstance(x,dict) for x in m):d['code']='TAGS_SCHEMA'
   else:
    names=[x for x in m if x.get('name')==MODEL];models=[x for x in m if x.get('model')==MODEL];both=[x for x in names if x.get('model')==MODEL]
    d.update(nameMatches=len(names),modelFieldMatches=len(models),bothMatches=len(both))
    if len(both)!=1:
     d['code']='TAGS_NOT_UNIQUE'
     # Exact-model candidates only; absent name/model field is distinct from an unexpected alias.
     candidates=[x for x in m if x.get('name')==MODEL or x.get('model')==MODEL]
     if len(candidates)==1:
      x=candidates[0];d['nameState']='MATCH' if x.get('name')==MODEL else ('ABSENT' if 'name' not in x else 'OTHER');d['modelState']='MATCH' if x.get('model')==MODEL else ('ABSENT' if 'model' not in x else 'OTHER')
      dg=x.get('digest','')
      if isinstance(dg,str) and re.fullmatch(r'(?:sha256:)?[a-f0-9]{64}',dg):d['actualDigest']=dg.removeprefix('sha256:');d['pinMatches']=int(d['actualDigest']==PIN)
      d['remoteFlag']=int(bool(x.get('remote_host') or x.get('remote_model')))
    else:
     x=both[0];d['name']=d['model']=MODEL;dg=x.get('digest','')
     if not isinstance(dg,str) or not re.fullmatch(r'(?:sha256:)?[a-f0-9]{64}',dg):d['code']='TAGS_DIGEST_FORMAT'
     else:
      d['actualDigest']=dg.removeprefix('sha256:');d['pinMatches']=int(d['actualDigest']==PIN);d['remoteFlag']=int(bool(x.get('remote_host') or x.get('remote_model')))
      d['code']='TAGS_CONFIRMED' if d['pinMatches'] and not d['remoteFlag'] else ('TAGS_DIGEST' if not d['pinMatches'] else 'TAGS_REMOTE')
except TimeoutError:d['code']='TAGS_TIMEOUT'
except OSError:d['code']='TAGS_TRANSPORT'
except Exception:d['code']='TAGS_INVALID'
finally:c.close()
print(base64.b64encode(json.dumps(d,sort_keys=True,separators=(',',':')).encode()).decode())
PY
)"
[[ "$tagsResult" =~ ^[A-Za-z0-9+/=]+$ && ${#tagsResult} -le 4096 ]]
phase=TAGS_CAPTURED
