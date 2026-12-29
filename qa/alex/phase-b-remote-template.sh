#!/usr/bin/env bash
set -euo pipefail
umask 077
exec 3>&1
exec >/dev/null 2>&1
phase=0; success=0; stopped=0; hbefore=0; hafter=0; minmem=0; mindisk=0; enginepeak=0; workerpeak=0; prompt=0; completion=0; calls=0; tools=0; result=0; baseline=0; after=0
rid=''; wid=''; engine_started=0
pilot="$HOME/bk-ollama-pilot-20261229"
qa="$HOME/bk-alex-deterministic-qa-20261229"
project='bk-ai-workers-local'
network='bk-ai-workers-local-inference'
compose=(docker compose -p "$project" -f "$pilot/docker-compose.ollama.yml")
health() {
  curl -fsS --noproxy '*' --proto '=http' --max-time 4 --max-filesize 4096 --write-out '\n%{http_code}\n%{time_total}' http://127.0.0.1:8787/api/health 2>/dev/null |
    python3 -c 'import sys,json; body,code,t=sys.stdin.buffer.read(4200).rsplit(b"\n",2); assert code==b"200" and json.loads(body).get("ok") is True; print(round(float(t)*1000))'
}
measure() {
  mem="$(awk '/^MemAvailable:/{print $2; exit}' /proc/meminfo)"
  disk="$(df -Pk "$dockerroot" | awk 'NR==2{print $4}')"
  [[ "$mem" =~ ^[0-9]{1,12}$ && "$disk" =~ ^[0-9]{1,12}$ ]] || return 1
  if (( minmem==0 || mem<minmem )); then minmem="$mem"; fi
  if (( mindisk==0 || disk<mindisk )); then mindisk="$disk"; fi
}
guard() {
  measure
  (( mem>=786432 && disk>=5242880 ))
  local h; h="$(health)"
  (( h<=baseline*3+500 ))
}
peak() {
 docker exec "$1" sh -c 'if test -r /sys/fs/cgroup/memory.peak; then cat /sys/fs/cgroup/memory.peak; elif test -r /sys/fs/cgroup/memory/memory.max_usage_in_bytes; then cat /sys/fs/cgroup/memory/memory.max_usage_in_bytes; else exit 1; fi'
}
finish() {
 trap - EXIT INT TERM HUP
 set +e
 [[ -z "$wid" ]] || timeout 30s docker stop --time 10 "$wid" >/dev/null 2>&1
 if (( engine_started )); then timeout 45s "${compose[@]}" --profile engine stop --timeout 20 ollama >/dev/null 2>&1; fi
 wactive="$(docker ps --filter 'label=bk.qa.alex=20261229' --format '{{.ID}}')"; wrc=$?
 eactive="$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')"; erc=$?
 pc="$(ss -H -ltn | awk '$4 ~ /:11434$/{n++} END{print n+0}')"; prc=$?
 [[ $wrc -eq 0 && $erc -eq 0 && $prc -eq 0 && -z "$wactive" && -z "$eactive" && "$pc" == 0 ]] && stopped=1
 if after="$(health)"; then hafter=1; else after=0; fi
 if (( !stopped || !hafter || !hbefore || after>baseline*3+500 || phase<7 )); then success=0; fi
 for k in phase success stopped hbefore hafter minmem mindisk enginepeak workerpeak prompt completion calls tools result baseline after; do
    v="${!k}"; if [[ ! "$v" =~ ^[0-9]{1,12}$ ]]; then printf -v "$k" '%s' 0; success=0; fi
 done
 printf 'BKAX1:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s\n' "$phase" "$success" "$stopped" "$hbefore" "$hafter" "$minmem" "$mindisk" "$enginepeak" "$workerpeak" "$prompt" "$completion" "$calls" "$tools" "$result" "$baseline" "$after" >&3
 exit 0
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
for cmd in docker python3 curl timeout ss sha256sum awk df nproc grep seq; do command -v "$cmd" >/dev/null; done
docker compose version
dockerroot="$(docker info --format '{{.DockerRootDir}}')"
[[ -n "$dockerroot" && -d "$dockerroot" && $(nproc) -ge 2 ]]
baseline="$(health)"; [[ "$baseline" =~ ^[0-9]{1,8}$ ]]; hbefore=1
for _ in 1 2 3; do measure; (( mem>=2621440 && disk>=5242880 )); sleep 2; done
[[ -d "$pilot" && ! -L "$pilot" && -f "$pilot/docker-compose.ollama.yml" && ! -L "$pilot/docker-compose.ollama.yml" ]]
[[ "$(sha256sum "$pilot/docker-compose.ollama.yml" | cut -d' ' -f1)" == 'e85c2997159565106f04d490e735d3e6ecb5f9d4da87fc59687754f1b6bfef91' ]]
[[ "$(sha256sum "$pilot/docker-compose.ollama.original.yml" | cut -d' ' -f1)" == 'f9e6de64eb05b07f939a8ec36b3edcea2c85074397d5bf1bd838e2ab9c8e5667' ]]
[[ -z "$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')" ]]
[[ "$(docker network inspect --format '{{.Internal}} {{len .Containers}}' "$network")" == 'true 0' ]]
[[ "$(ss -H -ltn | awk '$4 ~ /:11434$/{n++} END{print n+0}')" == 0 ]]
[[ ! -e "$qa" && ! -L "$qa" && -z "$(docker ps -aq --filter 'label=bk.qa.alex=20261229')" ]]
image="$(docker inspect --format '{{.Image}}' bk-ai-workers-app-1)"
[[ "$image" =~ ^sha256:[a-f0-9]{64}$ ]]
[[ "$(docker inspect --format '{{.State.Running}}' bk-ai-workers-app-1)" == true ]]
phase=1
# The wrapper generator embeds only the checked public candidate core archive.
mkdir -m 700 -- "$qa"
base64 -d >"$qa/core.tgz" <<'BKCOREPAYLOAD'
__CORE_PAYLOAD__
BKCOREPAYLOAD
python3 - "$qa" <<'PY'
import tarfile,hashlib,json,pathlib,sys
q=pathlib.Path(sys.argv[1]); arr=[]
with tarfile.open(q/'core.tgz','r:gz') as t:
 members=t.getmembers()
 assert 0<len(members)<=650
 seen=set()
 for m in members:
  assert m.isfile() and m.size<=4_000_000
  rel=m.name
  assert '/' in rel and not rel.startswith('/') and all(x not in ('','.','..') for x in rel.split('/')) and rel not in seen
  assert not any(x.startswith('.env') or x.endswith(('.pem','.key')) or x in ('runtime-state','secrets','__pycache__') for x in rel.split('/'))
  b=t.extractfile(m).read(); assert len(b)==m.size
  arr.append([rel,hashlib.sha256(b).hexdigest(),len(b)]);seen.add(rel)
 assert len(arr)==615 and sum(x[2] for x in arr)==7169708
 digest=hashlib.sha256(json.dumps(sorted(arr),separators=(',',':'),ensure_ascii=True).encode()).hexdigest()
 assert digest=='531231a2c5b3074a5626175e4bdf4698fb28e5f4028094c93a7f3df74ab6f1b6'
 for m in members:
  dest=q/'core'/m.name;dest.parent.mkdir(parents=True,exist_ok=True)
  with dest.open('xb') as f:f.write(t.extractfile(m).read())
PY
[[ "$(sha256sum "$qa/core/ai/adapters/OPENAI-COMPAT-ADAPTER.ps1" | cut -d' ' -f1)" == '0eab4db7994c470b58aced89eb779510e180366c18a2d4d99a2823840564da1b' ]]
mkdir -m 700 "$qa/runtime"
task="TASK-$(python3 -c 'import uuid;print(uuid.uuid4().hex.upper())')"
[[ "$task" =~ ^TASK-[A-F0-9]{32}$ ]]
printf '%s' "$task" > "$qa/task-id"
cat > "$qa/runner.sh" <<'WORKER'
#!/bin/sh
set -u
task="$1"
rc=0
pwsh -NoProfile -File /qa/core/ai/adapters/OPENAI-COMPAT-ADAPTER.ps1 -ClientId CLI-QA-FICTIVE -ProjectId QA -WorkerId alex -TaskId "$task" -Objective 'Additionne 17 et 25 et enregistre le resultat.' -EngineId ollama -Model qwen2.5:0.5b -EndpointUrl http://ollama:11434 -PilotDeterministic >/qa/runtime/result.jsonl 2>/qa/runtime/stderr.txt || rc=$?
printf '%s' "$rc" >/qa/runtime/worker-exit
sleep 60
WORKER
phase=2
guard
engine_started=1
timeout 60s "${compose[@]}" --profile engine up -d --no-deps --no-build --pull never ollama
rid="$("${compose[@]}" --profile engine ps -q ollama)"
[[ "$rid" =~ ^[a-f0-9]{12,64}$ ]]
[[ "$(docker inspect --format '{{.Config.Image}}' "$rid")" == 'ollama/ollama@sha256:668c3d617fb5909328accbb74eb435e2fde5573a6b8227636c6d90fa0abf52b5' ]]
[[ "$(docker inspect --format '{{.HostConfig.Memory}} {{.HostConfig.MemorySwap}} {{.HostConfig.NanoCpus}} {{.HostConfig.PidsLimit}} {{.HostConfig.NetworkMode}}' "$rid")" == '1342177280 1342177280 1000000000 128 bk-ai-workers-local-inference' ]]
[[ -z "$(docker port "$rid")" ]]
[[ "$(docker network inspect --format '{{.Internal}} {{len .Containers}}' "$network")" == 'true 1' ]]
docker inspect --format '{{json .Config.Env}}' "$rid" | python3 -c 'import sys,json; e=json.load(sys.stdin); assert "OLLAMA_NO_CLOUD=1" in e and "OLLAMA_CONTEXT_LENGTH=2048" in e'
for _ in $(seq 1 15); do guard; s="$(docker inspect --format '{{.State.Health.Status}}' "$rid")"; [[ "$s" != unhealthy ]]; [[ "$s" != healthy ]] || break; sleep 5; done
[[ "$s" == healthy ]]
phase=3
wid="$(docker create --name bk-alex-deterministic-qa-20261229 --label bk.qa.alex=20261229 --pull never --network "$network" --memory 512m --memory-swap 512m --cpus .5 --pids-limit 128 --security-opt no-new-privileges --cap-drop ALL --read-only --tmpfs /tmp:size=64m,mode=1777 --user "$(id -u):$(id -g)" --mount "type=bind,src=$qa/core,dst=/qa/core,readonly" --mount "type=bind,src=$qa/runtime,dst=/qa/runtime" --mount "type=bind,src=$qa/runner.sh,dst=/qa/runner.sh,readonly" --entrypoint /usr/bin/env "$image" -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/microsoft/powershell/7 HOME=/tmp TMPDIR=/tmp LANG=C.UTF-8 TZ=UTC BK_ROOT=/qa BK_PORTFOLIO_LOCAL_ONLY=1 /bin/sh /qa/runner.sh "$task")"
[[ "$wid" =~ ^[a-f0-9]{12,64}$ ]]
[[ "$(docker inspect --format '{{.HostConfig.Memory}} {{.HostConfig.MemorySwap}} {{.HostConfig.NanoCpus}} {{.HostConfig.PidsLimit}} {{.HostConfig.NetworkMode}}' "$wid")" == '536870912 536870912 500000000 128 bk-ai-workers-local-inference' ]]
[[ -z "$(docker port "$wid")" ]]
docker inspect --format '{{json .Mounts}}' "$wid" | python3 -c 'import json,sys; q=sys.argv[1]; m=json.load(sys.stdin); got={(x["Source"],x["Destination"],x["RW"],x["Type"]) for x in m}; expected={(q+"/core","/qa/core",False,"bind"),(q+"/runtime","/qa/runtime",True,"bind"),(q+"/runner.sh","/qa/runner.sh",False,"bind")}; assert got==expected or got==expected|{("","/tmp",True,"tmpfs")}' "$qa"
[[ "$(docker inspect --format '{{.HostConfig.ReadonlyRootfs}}' "$wid")" == true ]]
docker start "$wid"
phase=4
for _ in $(seq 1 100); do
 guard
 [[ "$(docker inspect --format '{{.State.Running}}' "$wid")" == true ]]
 if [[ -f "$qa/runtime/worker-exit" ]]; then break; fi
 sleep 2
done
[[ -f "$qa/runtime/worker-exit" ]]
phase=5
enginepeak="$(peak "$rid")"; workerpeak="$(peak "$wid")"
[[ "$enginepeak" =~ ^[0-9]{1,12}$ && "$workerpeak" =~ ^[0-9]{1,12}$ ]]
(( enginepeak>0 && enginepeak<=1342177280 && workerpeak>0 && workerpeak<=536870912 ))
[[ "$(docker inspect --format '{{.State.OOMKilled}}' "$rid")" == false && "$(docker inspect --format '{{.State.OOMKilled}}' "$wid")" == false ]]
phase=6
[[ "$(cat "$qa/runtime/worker-exit")" == 0 ]]
read -r prompt completion calls tools result < <(python3 - "$qa" "$task" <<'PY'
import sys,pathlib,json,hashlib
q=pathlib.Path(sys.argv[1]);task=sys.argv[2];p=q/'runtime/result.jsonl'
assert 0<p.stat().st_size<=131072
lines=p.read_text(encoding='utf-8').splitlines()
r=json.loads(lines[-1])
assert r['status']=='SUCCESS' and r['provider']=='ollama' and r['worker']=='ALEX' and r['api_call'] is True and r['task_id']==task
assert r['external_actions'] is False and r['financial_actions'] is False and r['security_status']=='VALID'
u=r['usage']; assert u['estimated_cost_chf']==0 and u['api_calls']==1 and u['web_search_requests']==0 and u['input_tokens']>0 and u['output_tokens']>0
assert r['engine']['toolCalls']==1 and r['engine']['iterations']==1 and len(r['files'])==1
f=r['files'][0]; assert f['filename']=='proof.txt' and f['path']==task+'/proof.txt'
b=(q/'runtime/task-files'/task/'proof.txt').read_bytes()
assert b==('TOTAL=42\nREF='+task).encode() and f['sha256']==hashlib.sha256(b).hexdigest()
print(u['input_tokens'],u['output_tokens'],u['api_calls'],r['engine']['toolCalls'],1)
PY
)
[[ "$result" == 1 && "$prompt" =~ ^[0-9]{1,6}$ && "$completion" =~ ^[0-9]{1,6}$ ]]
guard
phase=7; success=1
