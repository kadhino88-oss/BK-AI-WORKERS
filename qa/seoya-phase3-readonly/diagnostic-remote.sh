#!/usr/bin/env bash
# One bounded read only. No Docker write, GET, model or state change.
set -euo pipefail
umask 077
exec 3>&1;exec >/dev/null 2>&1
[[ "${BK_SEOYA_DIAGNOSTIC_APPROVED:-}" == YES_READ_STOPPED_PROJECT_ONLY ]]
pid=PRJ-6917A19C37DA03A3BA419A297B28EB8D
qa="$HOME/bk-seoya-supervised-qa-$pid"
project=bk-ai-workers-local
label="bk.qa.seoya.supervised=$pid"
# Only known previously stopped QA project and its NEW container. No logs from Docker.
[[ -d "$qa" && ! -L "$qa" && "$(realpath "$qa")" == "$qa" ]]
[[ -z "$(docker ps --filter "label=$label" --format '{{.ID}}')" ]]
[[ -z "$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')" ]]
wid="bk-seoya-supervised-new-$pid"
[[ "$(docker inspect --format '{{index .Config.Labels "bk.qa.seoya.supervised"}}' "$wid")" == "$pid" ]]
status="$(docker inspect --format '{{.State.Running}} {{.State.ExitCode}} {{.State.OOMKilled}}' "$wid")"
[[ "$status" =~ ^false\ [0-9]{1,3}\ (true|false)$ ]]
python3 -I -B - "$qa" "$pid" "$status" <<'PY' >&3
import os,sys,stat,pathlib,json,hashlib,re,base64
q=pathlib.Path(sys.argv[1]);pid=sys.argv[2];_,rc,oom=sys.argv[3].split()
assert q.name=='bk-seoya-supervised-qa-'+pid and pid=='PRJ-6917A19C37DA03A3BA419A297B28EB8D' and q.resolve()==q
def checkdir(path):
    s=path.lstat()
    assert stat.S_ISDIR(s.st_mode) and not path.is_symlink() and s.st_uid==os.getuid()
def read(path,limit):
    # ancestors checked precisely, no symlink, regular file, same uid, bounded.
    for a in reversed(path.parents):
        if a==q or q in a.parents:checkdir(a)
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
    with os.fdopen(fd,'rb') as f:
        s=os.fstat(f.fileno());assert stat.S_ISREG(s.st_mode) and s.st_uid==os.getuid() and s.st_nlink==1 and s.st_size<=limit
        b=f.read(limit+1);assert len(b)<=limit
        return b
def present(path):
    if not os.path.lexists(path):return 0
    st=path.lstat();assert stat.S_ISREG(st.st_mode) and not path.is_symlink() and st.st_uid==os.getuid()
    return 1
checkdir(q);assert stat.S_IMODE(q.stat().st_mode)==0o700
p=q/'runtime/projects/CLI-DASHBOARD'/pid
checkdir(p);assert stat.S_IMODE(p.stat().st_mode)==0o700
sraw=read(p/'state.json',1048576);sh=hashlib.sha256(sraw).hexdigest()
assert sh=='280a1ab13d5c3dc12277e48947ea134c75b1186dd67f4ca105e7dbb7adea63bd'
s=json.loads(sraw);step=s['steps']['S1']
assert s['projectId']==pid and s['clientId']=='CLI-DASHBOARD' and s['projectEngine']=='local-seoya-qualification' and step['attempts']==1 and step['worker']=='seoya' and step['kind']=='execute'
assert s['status']=='RUNNING' and step['status']=='RUNNING' and s['budget']['creditsCharged']==0 and s['budget']['chfSpent']==0
a=p/'seo-qualification';stepdir=p/'steps/S1/1';h=q/'host-result'
for d in (stepdir,h):checkdir(d)
if a.exists():checkdir(a)
d=dict(schema='BK-SEOYA-PHASE3-DIAGNOSTIC-V1',projectId=pid,sourceRun=52541196441,sourcePhase=3,stateSha256=sh,workerExitCode=int(rc),workerOOM=int(oom=='true'),stopped=1,claim=present(a/'mission.claim'),decision=present(a/'model-decision.json'),request=present(a/'host-request.json'),result=present(stepdir/'result.json'),hostClaim=present(h/'host-claim'),getReservation=present(h/'seo-attempt.lock'),hostResponse=present(h/'response.json'),ledger=present(p/'cost-ledger.jsonl'))
assert not any(d[k] for k in ('hostClaim','getReservation','hostResponse','ledger'))
allowed={'LOCAL_SEOYA_REFUSED','STOP_OR_TIMEOUT','REVOKED','UNCERTAIN_EFFECT','MODEL','REPORT_COLLISION'}
if d['result']:
    b=read(stepdir/'result.json',65536);r=json.loads(b)
    assert r.get('schema')=='BK-STEP-RESULT-V1'
    d['resultStatus']=r.get('status') if r.get('status') in ('DONE','FAILED') else 'OTHER'
    d['resultError']=r.get('error') if r.get('error') in allowed else 'OTHER'
    d['resultExit']=r.get('exitReason') if r.get('exitReason') in ('refusal','step_complete') else 'OTHER'
    d['resultSha256']=hashlib.sha256(b).hexdigest()
    d['apiCalls']=r.get('usage',{}).get('api_calls') if type(r.get('usage',{}).get('api_calls')) is int and 0<=r.get('usage',{}).get('api_calls')<=1 else -1
# Only classify exact known error classes from a small existing runner log. Never return any free-text content.
log=stepdir/'runner.out';d['logPresent']=present(log);d['logClass']='ABSENT'
if d['logPresent']:
    sz=log.stat().st_size
    d['logBytes']=sz if sz<=65536 else -1
    if sz==0:d['logClass']='EMPTY'
    elif sz>4096:d['logClass']='OVER_LIMIT_NOT_READ'
    else:
        b=read(log,4096)
        classes=[(b'ModuleNotFoundError:', 'MODULE_NOT_FOUND'),(b'ImportError:', 'IMPORT_ERROR'),(b'PermissionError:', 'PERMISSION_ERROR'),(b'FileNotFoundError:', 'FILE_NOT_FOUND'),(b'TimeoutError:', 'TIMEOUT_ERROR'),(b'OSError:', 'OS_ERROR'),(b'ValueError:', 'VALUE_ERROR'),(b'Killed', 'KILLED')]
        found=[v for x,v in classes if x in b]
        d['logClass']=found[0] if len(found)==1 else ('MULTIPLE_KNOWN_CLASSES' if found else 'UNCLASSIFIED')
out=json.dumps(d,sort_keys=True,separators=(',',':')).encode();assert len(out)<4096
print('BKSEODIAG1:'+base64.b64encode(out).decode())
PY
