#!/usr/bin/env bash
set -euo pipefail
umask 077
exec 3>&1
exec >/dev/null 2>&1
phase=0; success=0; stopped=0; hbefore=0; hafter=0; minmem=0; mindisk=0; enginepeak=0; workerpeak=0; prompt=0; completion=0; calls=0; tools=0; result=0; baseline=0; after=0
rid=''; wid=''; engine_started=0
pilot="$HOME/bk-ollama-pilot-20261229"
qa="$HOME/bk-seoya-public-qa-20261229"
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
  [[ ! -e "$qa/runtime/STOP" ]]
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
 wactive="$(docker ps --filter 'label=bk.qa.seoya=20261229' --format '{{.ID}}')"; wrc=$?
 eactive="$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')"; erc=$?
 pc="$(ss -H -ltn | awk '$4 ~ /:11434$/{n++} END{print n+0}')"; prc=$?
 [[ $wrc -eq 0 && $erc -eq 0 && $prc -eq 0 && -z "$wactive" && -z "$eactive" && "$pc" == 0 ]] && stopped=1
 if after="$(health)"; then hafter=1; else after=0; fi
 if (( !stopped || !hafter || !hbefore || after>baseline*3+500 || phase<7 )); then success=0; fi
 for k in phase success stopped hbefore hafter minmem mindisk enginepeak workerpeak prompt completion calls tools result baseline after; do
    v="${!k}"; if [[ ! "$v" =~ ^[0-9]{1,12}$ ]]; then printf -v "$k" '%s' 0; success=0; fi
 done
 reserved=0
 [[ -f "$qa/runtime/seo-attempt.lock" && ! -L "$qa/runtime/seo-attempt.lock" ]] && reserved=1
 receipt64="-"
 if (( result==1 )); then
   if [[ -f "$qa/runtime/seo-receipt.json" && ! -L "$qa/runtime/seo-receipt.json" ]] && (( $(wc -c < "$qa/runtime/seo-receipt.json") <= 65536 )); then
      receipt64="$(base64 -w0 "$qa/runtime/seo-receipt.json")"
   else success=0; result=0; fi
 fi
 printf 'BKSEO1:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s\n' "$phase" "$success" "$stopped" "$hbefore" "$hafter" "$minmem" "$mindisk" "$enginepeak" "$workerpeak" "$prompt" "$completion" "$calls" "$tools" "$result" "$baseline" "$after" "$reserved" "$receipt64" >&3
 exit 0
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
for cmd in docker python3 curl timeout ss sha256sum awk df nproc grep seq; do command -v "$cmd" >/dev/null; done
[[ "${BK_SEOYA_APPROVED:-}" == "YES_ONE_PUBLIC_GET" ]]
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
[[ ! -e "$qa" && ! -L "$qa" && -z "$(docker ps -aq --filter 'label=bk.qa.seoya=20261229')" ]]
image="$(docker inspect --format '{{.Image}}' bk-ai-workers-app-1)"
[[ "$image" =~ ^sha256:[a-f0-9]{64}$ ]]
[[ "$(docker inspect --format '{{.State.Running}}' bk-ai-workers-app-1)" == true ]]
phase=1
mkdir -m 700 -- "$qa"
mkdir -m 700 "$qa/src" "$qa/runtime"
base64 -d >"$qa/src/seoya_route.py" <<'BK_PAYLOAD'
IyEvdXNyL2Jpbi9lbnYgcHl0aG9uMwoiIiJBY2NlcHQgb25seSBhIHNpbmdsZSBleGFjdCB0b29sIGRlY2lzaW9uIGJlZm9yZSB0aGUgYnJva2VyIGlzIGNhbGxlZC4iIiIKaW1wb3J0IGpzb24sIHN5cywgaGFzaGxpYgpUT09MPSJwdWJsaWNfcGFnZV9tZXRhZGF0YSIKVEFTSz0iU0VPWUEsIGxpcyBsZXMgbcOpdGFkb25uw6llcyBkZSBsYSBwYWdlIHB1YmxpcXVlIGh0dHBzOi8vd3d3LmJrLWVudHJlcHJpc2UuY29tLyBzYW5zIHJpZW4gbW9kaWZpZXIuIgoKZGVmIGNoZWNrX3JvdXRlKHJhdyk6CiAgICBpZiBub3QgaXNpbnN0YW5jZShyYXcsIHN0cikgb3IgbGVuKHJhdykgPiAyNTY6IHJhaXNlIFZhbHVlRXJyb3IoIlJPVVRFIikKICAgIGRlZiB1bmlxdWUocGFpcnMpOgogICAgICAgIG91dD17fQogICAgICAgIGZvciBrLHYgaW4gcGFpcnM6CiAgICAgICAgICAgIGlmIGsgaW4gb3V0OiByYWlzZSBWYWx1ZUVycm9yKCJEVVBMSUNBVEUiKQogICAgICAgICAgICBvdXRba109dgogICAgICAgIHJldHVybiBvdXQKICAgIHZhbHVlPWpzb24ubG9hZHMocmF3LG9iamVjdF9wYWlyc19ob29rPXVuaXF1ZSkKICAgIGlmIHZhbHVlICE9IHsidG9vbCI6VE9PTCwgImFyZ3VtZW50cyI6e319OiByYWlzZSBWYWx1ZUVycm9yKCJST1VURSIpCiAgICByZXR1cm4gaGFzaGxpYi5zaGEyNTYocmF3LmVuY29kZSgpKS5oZXhkaWdlc3QoKQoK
BK_PAYLOAD
[[ "$(sha256sum "$qa/src/seoya_route.py" | cut -d' ' -f1)" == "602450029e8aaebb017cf03031f039cf25ac2ac0a7a7128f08cbad9b2ab16e78" ]]
base64 -d >"$qa/src/seoya_local_decision.py" <<'BK_PAYLOAD'
IyEvdXNyL2Jpbi9lbnYgcHl0aG9uMwoiIiJPbmUgZml4ZWQgbWlzc2lvbiwgb25lIG1vZGVsIHJlcXVlc3QsIG5vIGV4dGVybmFsIGRhdGEgb3IgY3JlZGVudGlhbHMuClJ1biBvbmx5IGluc2lkZSBpc29sYXRlZCB3b3JrZXIgY29ubmVjdGVkIHRvIGV4aXN0aW5nIGludGVybmFsIE9sbGFtYSBuZXR3b3JrLgoiIiIKaW1wb3J0IHVybGxpYi5yZXF1ZXN0LCBqc29uLCBzeXMsIGhhc2hsaWIKZnJvbSBzZW95YV9yb3V0ZSBpbXBvcnQgY2hlY2tfcm91dGUsVEFTSwpVUkw9Imh0dHA6Ly9vbGxhbWE6MTE0MzQvdjEvY2hhdC9jb21wbGV0aW9ucyIKUEFZTE9BRD17Im1vZGVsIjoicXdlbjIuNTowLjViIiwidGVtcGVyYXR1cmUiOjAsIm1heF90b2tlbnMiOjk2LCJzdHJlYW0iOkZhbHNlLAoibWVzc2FnZXMiOlt7InJvbGUiOiJzeXN0ZW0iLCJjb250ZW50IjonQ2hvaXNpcyBsZSBzZXVsIG91dGlsIGFkYXB0ZSBhIGxhIG1pc3Npb24uIFJldG91cm5lIHVuaXF1ZW1lbnQgY2V0IGFwcGVsIEpTT04gc2FucyBtYXJrZG93bjogeyJ0b29sIjoicHVibGljX3BhZ2VfbWV0YWRhdGEiLCJhcmd1bWVudHMiOnt9fS4gQXVjdW4gYXV0cmUgb3V0aWwgb3UgYXJndW1lbnQuIE5lIGxpcyBhdWN1biBjb250ZW51IGRlIGxhIHBhZ2UgZXQgbmUgcHJldGVuZCBwYXMgYXZvaXIgZmFpdCBsYSByZXF1ZXRlLid9LHsicm9sZSI6InVzZXIiLCJjb250ZW50IjpUQVNLfV19CmRlZiB2YWxpZGF0ZV9yZXNwb25zZShyZXNwKToKICAgIGlmIG5vdCBpc2luc3RhbmNlKHJlc3AsZGljdCkgb3IgcmVzcC5nZXQoIm1vZGVsIiwiIikhPSJxd2VuMi41OjAuNWIiOiByYWlzZSBWYWx1ZUVycm9yKCJNT0RFTCIpCiAgICBjaG9pY2VzPXJlc3AuZ2V0KCJjaG9pY2VzIikKICAgIGlmIG5vdCBpc2luc3RhbmNlKGNob2ljZXMsbGlzdCkgb3IgbGVuKGNob2ljZXMpIT0xOiByYWlzZSBWYWx1ZUVycm9yKCJDSE9JQ0VTIikKICAgIG1zZz1jaG9pY2VzWzBdLmdldCgibWVzc2FnZSIse30pCiAgICBpZiBjaG9pY2VzWzBdLmdldCgiZmluaXNoX3JlYXNvbiIpIT0ic3RvcCIgb3IgbXNnLmdldCgidG9vbF9jYWxscyIpIG9yIG1zZy5nZXQoImZ1bmN0aW9uX2NhbGwiKTogcmFpc2UgVmFsdWVFcnJvcigiTU9ERSIpCiAgICByYXc9bXNnLmdldCgiY29udGVudCIpCiAgICBkaWdlc3Q9Y2hlY2tfcm91dGUocmF3KQogICAgdXNhZ2U9cmVzcC5nZXQoInVzYWdlIix7fSkKICAgIHAsYz11c2FnZS5nZXQoInByb21wdF90b2tlbnMiKSx1c2FnZS5nZXQoImNvbXBsZXRpb25fdG9rZW5zIikKICAgIGlmIHR5cGUocCkhPWludCBvciB0eXBlKGMpIT1pbnQgb3Igbm90IDA8cDw9MTAyNCBvciBub3QgMDxjPD05NjogcmFpc2UgVmFsdWVFcnJvcigiVVNBR0UiKQogICAgcmV0dXJuIHsicm91dGVIYXNoIjpkaWdlc3QsIm1vZGVsUmVxdWVzdHMiOjEsInByb21wdFRva2VucyI6cCwiY29tcGxldGlvblRva2VucyI6Y30KY2xhc3MgTm9SZWRpcmVjdCh1cmxsaWIucmVxdWVzdC5IVFRQUmVkaXJlY3RIYW5kbGVyKToKICAgIGRlZiByZWRpcmVjdF9yZXF1ZXN0KHNlbGYsKmFyZ3MsKiprd2FyZ3MpOiByZXR1cm4gTm9uZQpkZWYgbWFpbigpOgogICAgdHJ5OgogICAgICAgIG9wZW5lcj11cmxsaWIucmVxdWVzdC5idWlsZF9vcGVuZXIodXJsbGliLnJlcXVlc3QuUHJveHlIYW5kbGVyKHt9KSxOb1JlZGlyZWN0KCkpCiAgICAgICAgcmVxdWVzdD11cmxsaWIucmVxdWVzdC5SZXF1ZXN0KFVSTCxqc29uLmR1bXBzKFBBWUxPQUQpLmVuY29kZSgpLHsiQ29udGVudC1UeXBlIjoiYXBwbGljYXRpb24vanNvbiJ9LG1ldGhvZD0iUE9TVCIpCiAgICAgICAgd2l0aCBvcGVuZXIub3BlbihyZXF1ZXN0LHRpbWVvdXQ9NDUpIGFzIHJlc3BvbnNlOgogICAgICAgICAgICBpZiByZXNwb25zZS5zdGF0dXMgIT0gMjAwOiByYWlzZSBWYWx1ZUVycm9yKCJIVFRQIikKICAgICAgICAgICAgcmF3PXJlc3BvbnNlLnJlYWQoNjU1MzcpCiAgICAgICAgICAgIGlmIGxlbihyYXcpPjY1NTM2OiByYWlzZSBWYWx1ZUVycm9yKCJMSU1JVCIpCiAgICAgICAgcHJpbnQoanNvbi5kdW1wcyh2YWxpZGF0ZV9yZXNwb25zZShqc29uLmxvYWRzKHJhdykpLHNvcnRfa2V5cz1UcnVlKSkKICAgIGV4Y2VwdCBFeGNlcHRpb246CiAgICAgICAgcHJpbnQoIk1PREVMX1JPVVRFX1JFRlVTRURfT1JfRkFJTEVEIixmaWxlPXN5cy5zdGRlcnIpCiAgICAgICAgcmV0dXJuIDIKICAgIHJldHVybiAwCmlmIF9fbmFtZV9fPT0iX19tYWluX18iOiBzeXMuZXhpdChtYWluKCkpCg==
BK_PAYLOAD
[[ "$(sha256sum "$qa/src/seoya_local_decision.py" | cut -d' ' -f1)" == "03fd45cf76060690d741884f20c5c63bf3a58d22acaee8082de00106d7d2f4a4" ]]
base64 -d >"$qa/src/seoya_broker.py" <<'BK_PAYLOAD'
IiIiU2luZ2xlIHJlYWQgYnJva2VyLCBvbiBob3N0IG9ubHksIHdpdGggZHVyYWJsZSBhdC1tb3N0LW9uZSByZXNlcnZhdGlvbi4iIiIKaW1wb3J0IG9zLCBzeXMsIGpzb24sIGhhc2hsaWIsIHJlLCBzc2wsIHBhdGhsaWIsIHVybGxpYi5yZXF1ZXN0CmZyb20gaHRtbC5wYXJzZXIgaW1wb3J0IEhUTUxQYXJzZXIKZnJvbSBkYXRldGltZSBpbXBvcnQgZGF0ZXRpbWUsIHRpbWV6b25lClVSTD0iaHR0cHM6Ly93d3cuYmstZW50cmVwcmlzZS5jb20vIgpNQVhfQk9EWT0xMDQ4NTc2CmNsYXNzIE5vUmVkaXJlY3QodXJsbGliLnJlcXVlc3QuSFRUUFJlZGlyZWN0SGFuZGxlcik6CiAgICBkZWYgcmVkaXJlY3RfcmVxdWVzdChzZWxmLCphLCoqa3cpOiByZXR1cm4gTm9uZQoKZGVmIHRpZHkocyk6CiAgICByZXR1cm4gJyAnLmpvaW4ocy5zcGxpdCgpKVs6MTAwMF0KY2xhc3MgTWV0YShIVE1MUGFyc2VyKToKICAgIGRlZiBfX2luaXRfXyhzZWxmKToKICAgICAgICBzdXBlcigpLl9faW5pdF9fKGNvbnZlcnRfY2hhcnJlZnM9VHJ1ZSkKICAgICAgICBzZWxmLnRpdGxlcz1bXTsgc2VsZi5oMT1bXTsgc2VsZi5kZXNjPVtdOyBzZWxmLmNhbm9uPVtdCiAgICAgICAgc2VsZi5pbl90YWc9Tm9uZTsgc2VsZi5idWY9W107IHNlbGYuaGlkZGVuPVtdCiAgICBkZWYgaGFuZGxlX3N0YXJ0dGFnKHNlbGYsdGFnLGF0dHJzKToKICAgICAgICBkPWRpY3QoYXR0cnMpCiAgICAgICAgaWYgdGFnIGluICgnc2NyaXB0Jywnc3R5bGUnLCd0ZW1wbGF0ZScsJ25vc2NyaXB0Jyk6IHNlbGYuaGlkZGVuLmFwcGVuZCh0YWcpOyByZXR1cm4KICAgICAgICBpZiBzZWxmLmhpZGRlbjpyZXR1cm4KICAgICAgICBpZiB0YWcgaW4gKCd0aXRsZScsJ2gxJyk6CiAgICAgICAgICAgIHNlbGYuaW5fdGFnPXRhZzsgc2VsZi5idWY9W10KICAgICAgICBpZiB0YWc9PSdtZXRhJyBhbmQgZC5nZXQoJ25hbWUnLCcnKS5sb3dlcigpPT0nZGVzY3JpcHRpb24nOgogICAgICAgICAgICBzZWxmLmRlc2MuYXBwZW5kKHRpZHkoZC5nZXQoJ2NvbnRlbnQnKSBvciAnJykpCiAgICAgICAgaWYgdGFnPT0nbGluaycgYW5kICdjYW5vbmljYWwnIGluIChkLmdldCgncmVsJykgb3IgJycpLmxvd2VyKCkuc3BsaXQoKToKICAgICAgICAgICAgc2VsZi5jYW5vbi5hcHBlbmQodGlkeShkLmdldCgnaHJlZicpIG9yICcnKSkKICAgIGRlZiBoYW5kbGVfZW5kdGFnKHNlbGYsdGFnKToKICAgICAgICBpZiBzZWxmLmhpZGRlbjoKICAgICAgICAgICAgaWYgdGFnPT1zZWxmLmhpZGRlblstMV06c2VsZi5oaWRkZW4ucG9wKCkKICAgICAgICAgICAgcmV0dXJuCiAgICAgICAgaWYgdGFnPT1zZWxmLmluX3RhZzoKICAgICAgICAgICAgcmVzdWx0PXRpZHkoJyAnLmpvaW4oc2VsZi5idWYpKQogICAgICAgICAgICAoc2VsZi50aXRsZXMgaWYgdGFnPT0ndGl0bGUnIGVsc2Ugc2VsZi5oMSkuYXBwZW5kKHJlc3VsdCkKICAgICAgICAgICAgc2VsZi5pbl90YWc9Tm9uZTtzZWxmLmJ1Zj1bXQogICAgZGVmIGhhbmRsZV9kYXRhKHNlbGYsZGF0YSk6CiAgICAgICAgaWYgc2VsZi5pbl90YWcgYW5kIG5vdCBzZWxmLmhpZGRlbjpzZWxmLmJ1Zi5hcHBlbmQoZGF0YSkKICAgIGRlZiByZXN1bHQoc2VsZik6CiAgICAgICAgcmV0dXJuIGRpY3QodGl0bGU9c2VsZi50aXRsZXNbOjIwXSxkZXNjcmlwdGlvbj1zZWxmLmRlc2NbOjIwXSxjYW5vbmljYWw9c2VsZi5jYW5vbls6MjBdLGgxPXNlbGYuaDFbOjIwXSkKZGVmIHBhcnNlX2h0bWwocmF3LGVuY29kaW5nPSd1dGYtOCcpOgogICAgaWYgbGVuKHJhdyk+TUFYX0JPRFk6IHJhaXNlIFZhbHVlRXJyb3IoJ0xJTUlUJykKICAgIGlmIGVuY29kaW5nLmxvd2VyKCkgbm90IGluICgndXRmLTgnLCd1dGY4JywndXMtYXNjaWknLCdhc2NpaScsJ2lzby04ODU5LTEnLCd3aW5kb3dzLTEyNTInKTpyYWlzZSBWYWx1ZUVycm9yKCdDSEFSU0VUJykKICAgIHA9TWV0YSgpO3AuZmVlZChyYXcuZGVjb2RlKGVuY29kaW5nLGVycm9ycz0nc3RyaWN0JykpO3AuY2xvc2UoKTtyZXR1cm4gcC5yZXN1bHQoKQpkZWYgZmV0Y2hfb25jZSgpOgogICAgb3A9dXJsbGliLnJlcXVlc3QuYnVpbGRfb3BlbmVyKHVybGxpYi5yZXF1ZXN0LlByb3h5SGFuZGxlcih7fSksTm9SZWRpcmVjdCgpLHVybGxpYi5yZXF1ZXN0LkhUVFBTSGFuZGxlcihjb250ZXh0PXNzbC5jcmVhdGVfZGVmYXVsdF9jb250ZXh0KCkpKQogICAgcmVxPXVybGxpYi5yZXF1ZXN0LlJlcXVlc3QoVVJMLGhlYWRlcnM9eydVc2VyLUFnZW50JzonQkstU0VPWUEtUmVhZE9ubHktUUEvMScsJ0FjY2VwdCc6J3RleHQvaHRtbCcsJ0FjY2VwdC1FbmNvZGluZyc6J2lkZW50aXR5J30sbWV0aG9kPSdHRVQnKQogICAgd2l0aCBvcC5vcGVuKHJlcSx0aW1lb3V0PTEyKSBhcyByOgogICAgICAgIGlmIHIuc3RhdHVzIT0yMDAgb3Igci5nZXR1cmwoKSE9VVJMIG9yIHIuaGVhZGVycy5nZXRfY29udGVudF90eXBlKCkhPSd0ZXh0L2h0bWwnOnJhaXNlIFZhbHVlRXJyb3IoJ0hUVFAnKQogICAgICAgIGlmIHIuaGVhZGVycy5nZXQoJ0NvbnRlbnQtRW5jb2RpbmcnLCdpZGVudGl0eScpLmxvd2VyKCkhPSdpZGVudGl0eSc6cmFpc2UgVmFsdWVFcnJvcignRU5DT0RJTkcnKQogICAgICAgIG49ci5oZWFkZXJzLmdldCgnQ29udGVudC1MZW5ndGgnKQogICAgICAgIGlmIG4gaXMgbm90IE5vbmUgYW5kIChub3Qgbi5pc2RpZ2l0KCkgb3IgaW50KG4pPk1BWF9CT0RZKTpyYWlzZSBWYWx1ZUVycm9yKCdMSU1JVCcpCiAgICAgICAgcmF3PXIucmVhZChNQVhfQk9EWSsxKQogICAgICAgIGlmIGxlbihyYXcpPk1BWF9CT0RZOnJhaXNlIFZhbHVlRXJyb3IoJ0xJTUlUJykKICAgICAgICByZXR1cm4gcmF3LHIuaGVhZGVycy5nZXRfY29udGVudF9jaGFyc2V0KCkgb3IgJ3V0Zi04JwpkZWYgY2Fub25pY2FsKG9iaik6CiAgICByZXR1cm4ganNvbi5kdW1wcyhvYmosZW5zdXJlX2FzY2lpPVRydWUsc29ydF9rZXlzPVRydWUsc2VwYXJhdG9ycz0oJywnLCc6JykpLmVuY29kZSgpCmRlZiB2YWxpZGF0ZV9yZWNlaXB0KG9iaixyb3V0ZSk6CiAgICBpZiBzZXQob2JqKSE9eydzdGF0dXMnLCdodHRwUmVxdWVzdHMnLCd1cmwnLCdyb3V0ZUhhc2gnLCdib2R5U2hhMjU2JywnYm9keUJ5dGVzJywnY2FwdHVyZWRBdCcsJ21ldGFkYXRhJ30gb3Igb2JqWydzdGF0dXMnXSE9J1NVQ0NFU1MnIG9yIHR5cGUob2JqWydodHRwUmVxdWVzdHMnXSkgaXMgbm90IGludCBvciBvYmpbJ2h0dHBSZXF1ZXN0cyddIT0xIG9yIG9ialsndXJsJ10hPVVSTCBvciBvYmpbJ3JvdXRlSGFzaCddIT1yb3V0ZTpyYWlzZSBWYWx1ZUVycm9yKCdSRUNFSVBUJykKICAgIGlmIG5vdCByZS5mdWxsbWF0Y2goJ1thLWYwLTldezY0fScsb2JqWydib2R5U2hhMjU2J10pIG9yIHR5cGUob2JqWydib2R5Qnl0ZXMnXSkgaXMgbm90IGludCBvciBub3QgMDxvYmpbJ2JvZHlCeXRlcyddPD1NQVhfQk9EWTpyYWlzZSBWYWx1ZUVycm9yKCdSRUNFSVBUJykKICAgIGRhdGV0aW1lLmZyb21pc29mb3JtYXQob2JqWydjYXB0dXJlZEF0J10pCiAgICBtPW9ialsnbWV0YWRhdGEnXQogICAgaWYgdHlwZShtKSE9ZGljdCBvciBzZXQobSkhPXsndGl0bGUnLCdkZXNjcmlwdGlvbicsJ2Nhbm9uaWNhbCcsJ2gxJ30gb3IgYW55KHR5cGUodikhPWxpc3Qgb3IgbGVuKHYpPjIwIG9yIGFueSh0eXBlKHgpIT1zdHIgb3IgbGVuKHgpPjEwMDAgZm9yIHggaW4gdikgZm9yIHYgaW4gbS52YWx1ZXMoKSk6cmFpc2UgVmFsdWVFcnJvcignUkVDRUlQVCcpCiAgICByZXR1cm4gb2JqCmRlZiBzeW5jZGlyKHApOgogICAgZmQ9b3Mub3BlbihwLG9zLk9fUkRPTkxZfG9zLk9fRElSRUNUT1JZKQogICAgdHJ5Om9zLmZzeW5jKGZkKQogICAgZmluYWxseTpvcy5jbG9zZShmZCkKZGVmIHBlcmZvcm0oZGlyZWN0b3J5LHJvdXRlLGZldGNoPWZldGNoX29uY2UpOgogICAgaWYgbm90IHJlLmZ1bGxtYXRjaCgnW2EtZjAtOV17NjR9Jyxyb3V0ZSk6cmFpc2UgVmFsdWVFcnJvcignUk9VVEUnKQogICAgcD1wYXRobGliLlBhdGgoZGlyZWN0b3J5KQogICAgaWYgbm90IHAuaXNfZGlyKCkgb3IgcC5pc19zeW1saW5rKCk6cmFpc2UgVmFsdWVFcnJvcignU1RBVEUnKQogICAgaWYgKHAvJ1NUT1AnKS5leGlzdHMoKTpyYWlzZSBWYWx1ZUVycm9yKCdTVE9QJykKICAgIHJlY2VpcHQ9cC8nc2VvLXJlY2VpcHQuanNvbic7IG1hcmtlcj1wLydzZW8tYXR0ZW1wdC5sb2NrJwogICAgaWYgcmVjZWlwdC5leGlzdHMoKToKICAgICAgICBpZiBub3QgbWFya2VyLmlzX2ZpbGUoKSBvciBtYXJrZXIuaXNfc3ltbGluaygpIG9yIHJlY2VpcHQuaXNfc3ltbGluaygpIG9yIG1hcmtlci5yZWFkX3RleHQoKSE9cm91dGUgb3IgcmVjZWlwdC5zdGF0KCkuc3Rfc2l6ZT42NTUzNjpyYWlzZSBWYWx1ZUVycm9yKCdTVEFURScpCiAgICAgICAgcmV0dXJuIHZhbGlkYXRlX3JlY2VpcHQoanNvbi5sb2FkcyhyZWNlaXB0LnJlYWRfYnl0ZXMoKSkscm91dGUpCiAgICB3aXRoIG1hcmtlci5vcGVuKCd4JyxlbmNvZGluZz0nYXNjaWknKSBhcyBmOgogICAgICAgIGYud3JpdGUocm91dGUpO2YuZmx1c2goKTtvcy5mc3luYyhmLmZpbGVubygpKQogICAgc3luY2RpcihwKQogICAgaWYgKHAvJ1NUT1AnKS5leGlzdHMoKTpyYWlzZSBWYWx1ZUVycm9yKCdTVE9QJykKICAgIHJhdyxlbmNvZGluZz1mZXRjaCgpCiAgICBpZiAocC8nU1RPUCcpLmV4aXN0cygpOnJhaXNlIFZhbHVlRXJyb3IoJ1NUT1AnKQogICAgb2JqPWRpY3Qoc3RhdHVzPSdTVUNDRVNTJyxodHRwUmVxdWVzdHM9MSx1cmw9VVJMLHJvdXRlSGFzaD1yb3V0ZSxib2R5U2hhMjU2PWhhc2hsaWIuc2hhMjU2KHJhdykuaGV4ZGlnZXN0KCksYm9keUJ5dGVzPWxlbihyYXcpLGNhcHR1cmVkQXQ9ZGF0ZXRpbWUubm93KHRpbWV6b25lLnV0YykuaXNvZm9ybWF0KCksbWV0YWRhdGE9cGFyc2VfaHRtbChyYXcsZW5jb2RpbmcpKQogICAgYmxvYj1jYW5vbmljYWwodmFsaWRhdGVfcmVjZWlwdChvYmoscm91dGUpKQogICAgaWYgbGVuKGJsb2IpPjY1NTM2OnJhaXNlIFZhbHVlRXJyb3IoJ1JFQ0VJUFRfTElNSVQnKQogICAgdG1wPXAvJ3Nlby1yZWNlaXB0LnRtcCcKICAgIHdpdGggdG1wLm9wZW4oJ3hiJykgYXMgZjpmLndyaXRlKGJsb2IpO2YuZmx1c2goKTtvcy5mc3luYyhmLmZpbGVubygpKQogICAgb3MucmVwbGFjZSh0bXAscmVjZWlwdCk7c3luY2RpcihwKQogICAgcmV0dXJuIG9iagpkZWYgbWFpbigpOgogICAgdHJ5OgogICAgICAgIGlmIGxlbihzeXMuYXJndikhPTIgb3Igc3lzLnN0ZGluLmlzYXR0eSgpOnJhaXNlIFZhbHVlRXJyb3IoJ0FSR1MnKQogICAgICAgIHJvdXRlPXN5cy5zdGRpbi5yZWFkKDY2KQogICAgICAgIGlmIG5vdCByZS5mdWxsbWF0Y2goJ1thLWYwLTldezY0fVxuJyxyb3V0ZSk6cmFpc2UgVmFsdWVFcnJvcignUk9VVEUnKQogICAgICAgIHJlc3VsdD1wZXJmb3JtKHN5cy5hcmd2WzFdLHJvdXRlLnN0cmlwKCkpCiAgICAgICAgcHJpbnQoY2Fub25pY2FsKHJlc3VsdCkuZGVjb2RlKCkpCiAgICBleGNlcHQgRXhjZXB0aW9uOgogICAgICAgIHByaW50KCdTRU9fUkVBRF9SRUZVU0VEX09SX0ZBSUxFRCcsZmlsZT1zeXMuc3RkZXJyKTtyZXR1cm4gMgogICAgcmV0dXJuIDAKaWYgX19uYW1lX189PSdfX21haW5fXyc6c3lzLmV4aXQobWFpbigpKQo=
BK_PAYLOAD
[[ "$(sha256sum "$qa/src/seoya_broker.py" | cut -d' ' -f1)" == "42bf0884403a8a8cc87cbdd384037ae56d524c4620bc803e01b21a5d52c92a72" ]]
cat > "$qa/runner.sh" <<'WORKER'
#!/bin/sh
set -u
rc=0
PYTHONDONTWRITEBYTECODE=1 python3 /qa/src/seoya_local_decision.py > /qa/runtime/decision.json || rc=$?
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
wid="$(docker create --name bk-seoya-public-qa-20261229 --label bk.qa.seoya=20261229 --pull never --network "$network" --memory 512m --memory-swap 512m --cpus .5 --pids-limit 128 --security-opt no-new-privileges --cap-drop ALL --read-only --tmpfs /tmp:size=64m,mode=1777 --user "$(id -u):$(id -g)" --mount "type=bind,src=$qa/src,dst=/qa/src,readonly" --mount "type=bind,src=$qa/runtime,dst=/qa/runtime" --mount "type=bind,src=$qa/runner.sh,dst=/qa/runner.sh,readonly" --entrypoint /usr/bin/env "$image" -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp TMPDIR=/tmp LANG=C.UTF-8 TZ=UTC BK_ROOT=/qa BK_PORTFOLIO_LOCAL_ONLY=1 /bin/sh /qa/runner.sh)"
[[ "$wid" =~ ^[a-f0-9]{12,64}$ ]]
[[ "$(docker inspect --format '{{.HostConfig.Memory}} {{.HostConfig.MemorySwap}} {{.HostConfig.NanoCpus}} {{.HostConfig.PidsLimit}} {{.HostConfig.NetworkMode}}' "$wid")" == '536870912 536870912 500000000 128 bk-ai-workers-local-inference' ]]
[[ -z "$(docker port "$wid")" ]]
docker inspect --format '{{json .Mounts}}' "$wid" | python3 -c 'import json,sys; q=sys.argv[1]; m=json.load(sys.stdin); assert {(x["Source"],x["Destination"],x["RW"],x["Type"]) for x in m}=={(q+"/src","/qa/src",False,"bind"),(q+"/runtime","/qa/runtime",True,"bind"),(q+"/runner.sh","/qa/runner.sh",False,"bind")}' "$qa"
[[ "$(docker inspect --format '{{.HostConfig.ReadonlyRootfs}}' "$wid")" == true ]]
docker start "$wid"
phase=4
for _ in $(seq 1 30); do
 guard
 [[ "$(docker inspect --format '{{.State.Running}}' "$wid")" == true ]]
 [[ ! -f "$qa/runtime/worker-exit" ]] || break
 sleep 2
done
[[ -f "$qa/runtime/worker-exit" && "$(cat "$qa/runtime/worker-exit")" == 0 ]]
phase=5
enginepeak="$(peak "$rid")"; workerpeak="$(peak "$wid")"
[[ "$enginepeak" =~ ^[0-9]{1,12}$ && "$workerpeak" =~ ^[0-9]{1,12}$ ]]
(( enginepeak>0 && enginepeak<=1342177280 && workerpeak>0 && workerpeak<=536870912 ))
[[ "$(docker inspect --format '{{.State.OOMKilled}}' "$rid")" == false && "$(docker inspect --format '{{.State.OOMKilled}}' "$wid")" == false ]]
read -r route prompt completion calls < <(python3 - "$qa/runtime/decision.json" <<'PYDEC'
import json,sys,re,pathlib
p=pathlib.Path(sys.argv[1]);assert 0<p.stat().st_size<=1024
d=json.loads(p.read_text())
assert set(d)=={'routeHash','promptTokens','completionTokens','modelRequests'}
assert re.fullmatch('[a-f0-9]{64}',d['routeHash'])
assert type(d['promptTokens'])==int and 0<d['promptTokens']<=1024
assert type(d['completionTokens'])==int and 0<d['completionTokens']<=96
assert type(d['modelRequests'])==int and d['modelRequests']==1
print(d['routeHash'],d['promptTokens'],d['completionTokens'],d['modelRequests'])
PYDEC
)
timeout 30s docker stop --time 10 "$wid" >/dev/null
timeout 45s "${compose[@]}" --profile engine stop --timeout 20 ollama >/dev/null
engine_started=0
[[ -z "$(docker ps --filter 'label=bk.qa.seoya=20261229' --format '{{.ID}}')" && -z "$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')" ]]
guard
phase=6
[[ ! -e "$qa/runtime/STOP" ]]
# Host broker is invoked after internal model containers stop; no production container exec, no credentials, no proxy/redirect.
printf '%s\n' "$route" | timeout --signal=TERM --kill-after=3s 20s env -i PATH=/usr/bin:/bin HOME=/nonexistent LANG=C.UTF-8 TZ=UTC PYTHONDONTWRITEBYTECODE=1 python3 "$qa/src/seoya_broker.py" "$qa/runtime" > "$qa/runtime/broker-result.json"
[[ "$(wc -c < "$qa/runtime/broker-result.json")" -le 65537 ]]
PYTHONDONTWRITEBYTECODE=1 python3 - "$qa/src" "$qa/runtime" "$route" <<'PYRESULT'
import json,sys,pathlib,hashlib
sys.path.insert(0,sys.argv[1])
from seoya_broker import validate_receipt,canonical
p=pathlib.Path(sys.argv[2]);route=sys.argv[3]
x=validate_receipt(json.loads((p/'broker-result.json').read_bytes()),route)
assert (p/'seo-receipt.json').read_bytes()==canonical(x)
assert (p/'seo-attempt.lock').read_text()==route
# Exact same receipt on resume: no method to perform another GET after reservation.
assert not (p/'STOP').exists()
PYRESULT
tools=1
guard
result=1; phase=7; success=1
