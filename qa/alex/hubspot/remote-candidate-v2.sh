#!/usr/bin/env bash
set -euo pipefail
umask 077
exec 3>&1
exec >/dev/null 2>&1
phase=0; success=0; stopped=0; hbefore=0; hafter=0; minmem=0; mindisk=0; enginepeak=0; workerpeak=0; prompt=0; completion=0; calls=0; tools=0; result=0; pipelines=0; stages=0; attempted=0; brokerphase=0; brokercode=99; httpbucket=0; brokerrc=0; baseline=0; after=0
rid=''; wid=''; engine_started=0
pilot="$HOME/bk-ollama-pilot-20261229"
qa="$HOME/bk-alex-business-v2-qa-20261229"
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
 wactive="$(docker ps --filter 'label=bk.qa.alex.business.v2=20261229' --format '{{.ID}}')"; wrc=$?
 eactive="$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')"; erc=$?
 pc="$(ss -H -ltn | awk '$4 ~ /:11434$/{n++} END{print n+0}')"; prc=$?
 [[ $wrc -eq 0 && $erc -eq 0 && $prc -eq 0 && -z "$wactive" && -z "$eactive" && "$pc" == 0 ]] && stopped=1
 if after="$(health)"; then hafter=1; else after=0; fi
 if (( !stopped || !hafter || !hbefore || after>baseline*3+500 || phase<7 )); then success=0; fi
 for k in phase success stopped hbefore hafter minmem mindisk enginepeak workerpeak prompt completion calls tools result pipelines stages attempted brokerphase brokercode httpbucket brokerrc baseline after; do
    v="${!k}"; if [[ ! "$v" =~ ^[0-9]{1,12}$ ]]; then printf -v "$k" '%s' 0; success=0; fi
 done
 printf 'BKAX3:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s:%s\n' "$phase" "$success" "$stopped" "$hbefore" "$hafter" "$minmem" "$mindisk" "$enginepeak" "$workerpeak" "$prompt" "$completion" "$calls" "$tools" "$result" "$pipelines" "$stages" "$attempted" "$brokerphase" "$brokercode" "$httpbucket" "$brokerrc" "$baseline" "$after" >&3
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
[[ ! -e "$qa" && ! -L "$qa" && -z "$(docker ps -aq --filter 'label=bk.qa.alex.business.v2=20261229')" ]]
image="$(docker inspect --format '{{.Image}}' bk-ai-workers-app-1)"
[[ "$image" =~ ^sha256:[a-f0-9]{64}$ ]]
[[ "$(docker inspect --format '{{.State.Running}}' bk-ai-workers-app-1)" == true ]]
phase=1
# Metadata-only preflight: no credential contents.
docker exec bk-ai-workers-app-1 sh -c 'test "$BK_ROOT" = /data/app && test -f /data/app/core/connectors/data/CLI-DASHBOARD.json && test -f /data/app/core/connectors/client-credentials/data/CLI-DASHBOARD/hubspot.json && test -n "$BK_SECRET_CRED_ENCRYPTION_KEY"'
mkdir -m 700 -- "$qa"
mkdir -m 700 "$qa/src" "$qa/runtime"
base64 -d >"$qa/src/alex_route.py" <<'BK_PAYLOAD'
IyEvdXNyL2Jpbi9lbnYgcHl0aG9uMwoiIiJBY2NlcHQgb25seSBhIHNpbmdsZSBleGFjdCB0b29sIGRlY2lzaW9uIGJlZm9yZSB0aGUgYnJva2VyIGlzIGNhbGxlZC4iIiIKaW1wb3J0IGpzb24sIHN5cywgaGFzaGxpYgpUT09MPSJodWJzcG90X3BpcGVsaW5lX2hlYWx0aCIKVEFTSz0iQWxleCwgY29tcHRlIGxlcyBwaXBlbGluZXMgZGUgdmVudGVzIGV0IGxldXJzIMOpdGFwZXMgZGFucyBub3RyZSBDUk0gSHViU3BvdCBzYW5zIHJpZW4gbW9kaWZpZXIuIgoKZGVmIGNoZWNrX3JvdXRlKHJhdyk6CiAgICBpZiBub3QgaXNpbnN0YW5jZShyYXcsIHN0cikgb3IgbGVuKHJhdykgPiAyNTY6IHJhaXNlIFZhbHVlRXJyb3IoIlJPVVRFIikKICAgIGRlZiB1bmlxdWUocGFpcnMpOgogICAgICAgIG91dD17fQogICAgICAgIGZvciBrLHYgaW4gcGFpcnM6CiAgICAgICAgICAgIGlmIGsgaW4gb3V0OiByYWlzZSBWYWx1ZUVycm9yKCJEVVBMSUNBVEUiKQogICAgICAgICAgICBvdXRba109dgogICAgICAgIHJldHVybiBvdXQKICAgIHZhbHVlPWpzb24ubG9hZHMocmF3LG9iamVjdF9wYWlyc19ob29rPXVuaXF1ZSkKICAgIGlmIHZhbHVlICE9IHsidG9vbCI6VE9PTCwgImFyZ3VtZW50cyI6e319OiByYWlzZSBWYWx1ZUVycm9yKCJST1VURSIpCiAgICByZXR1cm4gaGFzaGxpYi5zaGEyNTYocmF3LmVuY29kZSgpKS5oZXhkaWdlc3QoKQoKZGVmIGNoZWNrX3N1bW1hcnkob2JqKToKICAgIGtleXM9eyJzdGF0dXMiLCJodHRwUmVxdWVzdHMiLCJwaXBlbGluZXMiLCJzdGFnZXMifQogICAgaWYgdHlwZShvYmopIT1kaWN0IG9yIHNldChvYmopIT1rZXlzIG9yIG9ialsic3RhdHVzIl0hPSJTVUNDRVNTIiBvciB0eXBlKG9ialsiaHR0cFJlcXVlc3RzIl0pIT1pbnQgb3Igb2JqWyJodHRwUmVxdWVzdHMiXSE9MToKICAgICAgICByYWlzZSBWYWx1ZUVycm9yKCJQUk9PRiIpCiAgICBpZiBhbnkodHlwZShvYmpba10pIT1pbnQgb3Igbm90IDA8PW9ialtrXTw9MTAwMDAgZm9yIGsgaW4gKCJwaXBlbGluZXMiLCJzdGFnZXMiKSk6IHJhaXNlIFZhbHVlRXJyb3IoIkNPVU5UIikKICAgIGlmIG9ialsicGlwZWxpbmVzIl09PTAgYW5kIG9ialsic3RhZ2VzIl0hPTA6IHJhaXNlIFZhbHVlRXJyb3IoIkNPVU5UIikKICAgIHJldHVybiBvYmoKaWYgX19uYW1lX189PSJfX21haW5fXyI6CiAgICB0cnk6CiAgICAgICAgaWYgc3lzLmFyZ3ZbMTpdID09IFsicm91dGUiXTogcHJpbnQoY2hlY2tfcm91dGUoc3lzLnN0ZGluLnJlYWQoMjU3KSkpCiAgICAgICAgZWxpZiBzeXMuYXJndlsxOl0gPT0gWyJzdW1tYXJ5Il06IHByaW50KGpzb24uZHVtcHMoY2hlY2tfc3VtbWFyeShqc29uLmxvYWRzKHN5cy5zdGRpbi5yZWFkKDEwMjQpKSksc29ydF9rZXlzPVRydWUpKQogICAgICAgIGVsc2U6IHJhaXNlIFZhbHVlRXJyb3IoIk1PREUiKQogICAgZXhjZXB0IEV4Y2VwdGlvbjogcHJpbnQoIlJFRlVTRUQiLGZpbGU9c3lzLnN0ZGVycik7IHN5cy5leGl0KDIpCg==
BK_PAYLOAD
[[ "$(sha256sum "$qa/src/alex_route.py" | cut -d' ' -f1)" == "88bfe11e7bdb495114b3e65f4837768577dcd284a37df2a1e5d3faf387b91b62" ]]
base64 -d >"$qa/src/alex_local_decision.py" <<'BK_PAYLOAD'
IyEvdXNyL2Jpbi9lbnYgcHl0aG9uMwoiIiJPbmUgZml4ZWQgbWlzc2lvbiwgb25lIG1vZGVsIHJlcXVlc3QsIG5vIGFjY2VzcyB0byByZWFsIENSTSBvciBjcmVkZW50aWFscy4KUnVuIG9ubHkgaW5zaWRlIGlzb2xhdGVkIHdvcmtlciBjb25uZWN0ZWQgdG8gZXhpc3RpbmcgaW50ZXJuYWwgT2xsYW1hIG5ldHdvcmsuCiIiIgppbXBvcnQgdXJsbGliLnJlcXVlc3QsIGpzb24sIHN5cywgaGFzaGxpYgpmcm9tIGFsZXhfcm91dGUgaW1wb3J0IGNoZWNrX3JvdXRlLFRBU0sKVVJMPSJodHRwOi8vb2xsYW1hOjExNDM0L3YxL2NoYXQvY29tcGxldGlvbnMiClBBWUxPQUQ9eyJtb2RlbCI6InF3ZW4yLjU6MC41YiIsInRlbXBlcmF0dXJlIjowLCJtYXhfdG9rZW5zIjo5Niwic3RyZWFtIjpGYWxzZSwKIm1lc3NhZ2VzIjpbeyJyb2xlIjoic3lzdGVtIiwiY29udGVudCI6J0Nob2lzaXMgbGUgc2V1bCBvdXRpbCBhZGFwdGUgYSBsYSBtaXNzaW9uLiBSZXRvdXJuZSB1bmlxdWVtZW50IGNldCBhcHBlbCBKU09OIHNhbnMgbWFya2Rvd246IHsidG9vbCI6Imh1YnNwb3RfcGlwZWxpbmVfaGVhbHRoIiwiYXJndW1lbnRzIjp7fX0uIEF1Y3VuIGF1dHJlIG91dGlsIG91IGFyZ3VtZW50LiBOZSBwcmV0ZW5kIHBhcyBhdm9pciBsdSBsZSBDUk0uJ30seyJyb2xlIjoidXNlciIsImNvbnRlbnQiOlRBU0t9XX0KZGVmIHZhbGlkYXRlX3Jlc3BvbnNlKHJlc3ApOgogICAgaWYgbm90IGlzaW5zdGFuY2UocmVzcCxkaWN0KSBvciByZXNwLmdldCgibW9kZWwiLCIiKSE9InF3ZW4yLjU6MC41YiI6IHJhaXNlIFZhbHVlRXJyb3IoIk1PREVMIikKICAgIGNob2ljZXM9cmVzcC5nZXQoImNob2ljZXMiKQogICAgaWYgbm90IGlzaW5zdGFuY2UoY2hvaWNlcyxsaXN0KSBvciBsZW4oY2hvaWNlcykhPTE6IHJhaXNlIFZhbHVlRXJyb3IoIkNIT0lDRVMiKQogICAgbXNnPWNob2ljZXNbMF0uZ2V0KCJtZXNzYWdlIix7fSkKICAgIGlmIGNob2ljZXNbMF0uZ2V0KCJmaW5pc2hfcmVhc29uIikhPSJzdG9wIiBvciBtc2cuZ2V0KCJ0b29sX2NhbGxzIikgb3IgbXNnLmdldCgiZnVuY3Rpb25fY2FsbCIpOiByYWlzZSBWYWx1ZUVycm9yKCJNT0RFIikKICAgIHJhdz1tc2cuZ2V0KCJjb250ZW50IikKICAgIGRpZ2VzdD1jaGVja19yb3V0ZShyYXcpCiAgICB1c2FnZT1yZXNwLmdldCgidXNhZ2UiLHt9KQogICAgcCxjPXVzYWdlLmdldCgicHJvbXB0X3Rva2VucyIpLHVzYWdlLmdldCgiY29tcGxldGlvbl90b2tlbnMiKQogICAgaWYgdHlwZShwKSE9aW50IG9yIHR5cGUoYykhPWludCBvciBub3QgMDxwPD0xMDI0IG9yIG5vdCAwPGM8PTk2OiByYWlzZSBWYWx1ZUVycm9yKCJVU0FHRSIpCiAgICByZXR1cm4geyJyb3V0ZUhhc2giOmRpZ2VzdCwibW9kZWxSZXF1ZXN0cyI6MSwicHJvbXB0VG9rZW5zIjpwLCJjb21wbGV0aW9uVG9rZW5zIjpjfQpjbGFzcyBOb1JlZGlyZWN0KHVybGxpYi5yZXF1ZXN0LkhUVFBSZWRpcmVjdEhhbmRsZXIpOgogICAgZGVmIHJlZGlyZWN0X3JlcXVlc3Qoc2VsZiwqYXJncywqKmt3YXJncyk6IHJldHVybiBOb25lCmRlZiBtYWluKCk6CiAgICB0cnk6CiAgICAgICAgb3BlbmVyPXVybGxpYi5yZXF1ZXN0LmJ1aWxkX29wZW5lcih1cmxsaWIucmVxdWVzdC5Qcm94eUhhbmRsZXIoe30pLE5vUmVkaXJlY3QoKSkKICAgICAgICByZXF1ZXN0PXVybGxpYi5yZXF1ZXN0LlJlcXVlc3QoVVJMLGpzb24uZHVtcHMoUEFZTE9BRCkuZW5jb2RlKCkseyJDb250ZW50LVR5cGUiOiJhcHBsaWNhdGlvbi9qc29uIn0sbWV0aG9kPSJQT1NUIikKICAgICAgICB3aXRoIG9wZW5lci5vcGVuKHJlcXVlc3QsdGltZW91dD00NSkgYXMgcmVzcG9uc2U6CiAgICAgICAgICAgIGlmIHJlc3BvbnNlLnN0YXR1cyAhPSAyMDA6IHJhaXNlIFZhbHVlRXJyb3IoIkhUVFAiKQogICAgICAgICAgICByYXc9cmVzcG9uc2UucmVhZCg2NTUzNykKICAgICAgICAgICAgaWYgbGVuKHJhdyk+NjU1MzY6IHJhaXNlIFZhbHVlRXJyb3IoIkxJTUlUIikKICAgICAgICBwcmludChqc29uLmR1bXBzKHZhbGlkYXRlX3Jlc3BvbnNlKGpzb24ubG9hZHMocmF3KSksc29ydF9rZXlzPVRydWUpKQogICAgZXhjZXB0IEV4Y2VwdGlvbjoKICAgICAgICBwcmludCgiTU9ERUxfUk9VVEVfUkVGVVNFRF9PUl9GQUlMRUQiLGZpbGU9c3lzLnN0ZGVycikKICAgICAgICByZXR1cm4gMgogICAgcmV0dXJuIDAKaWYgX19uYW1lX189PSJfX21haW5fXyI6IHN5cy5leGl0KG1haW4oKSkK
BK_PAYLOAD
[[ "$(sha256sum "$qa/src/alex_local_decision.py" | cut -d' ' -f1)" == "9561cde4895f3788bf3256c3e5e339985a07a6c99e47e14b9abb60e838f5d2e1" ]]
base64 -d >"$qa/hubspot-pipeline-broker-diagnostic-candidate.ps1" <<'BK_PAYLOAD'
IyBGaXhlZCBvbmUtY2FsbCwgcmVhZC1vbmx5IGJyb2tlciB1c2luZyBleGlzdGluZyBDTEktREFTSEJPQVJEIGNyZWRlbnRpYWwuCiMgTm8gcmVmcmVzaCwgbm8gcmF3IGN1c3RvbWVyIGRhdGEvbW9kZWwgY29udGV4dCwgbm8gdG9rZW4gYXJndW1lbnQvb3V0cHV0LgpbQ21kbGV0QmluZGluZygpXQpwYXJhbShbc3dpdGNoXSRNZXRhZGF0YU9ubHkpCiRFcnJvckFjdGlvblByZWZlcmVuY2UgPSAnU3RvcCcKJFByb2dyZXNzUHJlZmVyZW5jZSA9ICdTaWxlbnRseUNvbnRpbnVlJwokVmVyYm9zZVByZWZlcmVuY2UgPSAnU2lsZW50bHlDb250aW51ZScKJERlYnVnUHJlZmVyZW5jZSA9ICdTaWxlbnRseUNvbnRpbnVlJwokV2FybmluZ1ByZWZlcmVuY2UgPSAnU2lsZW50bHlDb250aW51ZScKJHBoYXNlPTA7ICRhdHRlbXB0ZWQ9MDsgJGNvZGU9MTsgJHN0YXR1c0J1Y2tldD0wCnRyeSB7CiAgaWYgKCRlbnY6QktfUk9PVCAtY25lICcvZGF0YS9hcHAnKSB7IHRocm93ICdST09UJyB9CiAgJHBoYXNlPTE7ICRjb2RlPTIKICBpZiAoLW5vdCAkTWV0YWRhdGFPbmx5KSB7CiAgICAkYXBwcm92ZWQgPSBbQ29uc29sZV06OkluLlJlYWRMaW5lKCkKICBpZiAoJGFwcHJvdmVkIC1jbm90bWF0Y2ggJ1xBW2EtZjAtOV17NjR9XHonKSB7IHRocm93ICdST1VURScgfQogIGlmICgkbnVsbCAtbmUgW0NvbnNvbGVdOjpJbi5SZWFkTGluZSgpKSB7IHRocm93ICdST1VURV9UUkFJTElORycgfQogIH0KICAkcGhhc2U9MjsgJGNvZGU9MwogICRjbGllbnQgPSAnQ0xJLURBU0hCT0FSRCcKICAkYWN0aXZlUGF0aCA9ICcvZGF0YS9hcHAvY29yZS9jb25uZWN0b3JzL2RhdGEvQ0xJLURBU0hCT0FSRC5qc29uJwogIGlmICgtbm90IChUZXN0LVBhdGggLUxpdGVyYWxQYXRoICRhY3RpdmVQYXRoIC1QYXRoVHlwZSBMZWFmKSkgeyB0aHJvdyAnSU5BQ1RJVkUnIH0KICAkYWN0aXZlID0gQChHZXQtQ29udGVudCAtTGl0ZXJhbFBhdGggJGFjdGl2ZVBhdGggLVJhdyB8IENvbnZlcnRGcm9tLUpzb24pCiAgaWYgKCRhY3RpdmUgLWNub3Rjb250YWlucyAnaHVic3BvdC5jb250cm9sbGVkJyAtYW5kICRhY3RpdmUgLWNub3Rjb250YWlucyAnaHVic3BvdCcpIHsgdGhyb3cgJ0lOQUNUSVZFJyB9CiAgJHBoYXNlPTM7ICRjb2RlPTQKICBpZiAoJE1ldGFkYXRhT25seSkgewogICAgaWYgKC1ub3QgKFRlc3QtUGF0aCAtTGl0ZXJhbFBhdGggJy9kYXRhL2FwcC9jb3JlL2Nvbm5lY3RvcnMvQ2xpZW50LUNyZWRlbnRpYWwtU3RvcmUucHMxJyAtUGF0aFR5cGUgTGVhZikgLW9yCiAgICAgICAgLW5vdCAoVGVzdC1QYXRoIC1MaXRlcmFsUGF0aCAnL2RhdGEvYXBwL2NvcmUvY29ubmVjdG9ycy9jbGllbnQtY3JlZGVudGlhbHMvZGF0YS9DTEktREFTSEJPQVJEL2h1YnNwb3QuanNvbicgLVBhdGhUeXBlIExlYWYpIC1vcgogICAgICAgIFtzdHJpbmddOjpJc051bGxPcldoaXRlU3BhY2UoJGVudjpCS19TRUNSRVRfQ1JFRF9FTkNSWVBUSU9OX0tFWSkpIHsgdGhyb3cgJ01FVEFEQVRBX01JU1NJTkcnIH0KICAgIFtDb25zb2xlXTo6V3JpdGVMaW5lKCd7InN0YXR1cyI6Ik1FVEFEQVRBX0NPTkZJUk1FRCIsInBoYXNlIjozLCJhdHRlbXB0ZWQiOjAsImNvZGUiOjAsImh0dHBCdWNrZXQiOjB9JykKICAgIGV4aXQgMAogIH0KICAuICcvZGF0YS9hcHAvY29yZS9jb25uZWN0b3JzL0NsaWVudC1DcmVkZW50aWFsLVN0b3JlLnBzMScKICBpZiAoLW5vdCAoVGVzdC1CS0NsaWVudENyZWRlbnRpYWwgLUNsaWVudElkICRjbGllbnQgLVByb3ZpZGVyICdodWJzcG90JykpIHsgdGhyb3cgJ05PX0NSRURFTlRJQUwnIH0KICAkcGhhc2U9NDsgJGNvZGU9NQogICRzZWNyZXQgPSBHZXQtQktDbGllbnRDcmVkZW50aWFsVmFsdWUgLUNsaWVudElkICRjbGllbnQgLVByb3ZpZGVyICdodWJzcG90JwogIGlmICgtbm90ICRzZWNyZXQpIHsgdGhyb3cgJ05PX0NSRURFTlRJQUxfVkFMVUUnIH0KICAkcGhhc2U9NTsgJGNvZGU9NgogIGlmICgkc2VjcmV0LlRyaW1TdGFydCgpLlN0YXJ0c1dpdGgoJ3snKSkgewogICAgJHJlY29yZCA9ICRzZWNyZXQgfCBDb252ZXJ0RnJvbS1Kc29uCiAgICBpZiAoLW5vdCAkcmVjb3JkLmFjY2Vzc190b2tlbiAtb3IgKCRyZWNvcmQudmVuZG9yIC1hbmQgJHJlY29yZC52ZW5kb3IgLWNuZSAnaHVic3BvdCcpKSB7IHRocm93ICdCQURfVE9LRU4nIH0KICAgICRjb2RlPTcKICAgIGlmICgkcmVjb3JkLmV4cGlyZXNfYXQgLWFuZCBbaW50NjRdJHJlY29yZC5leHBpcmVzX2F0IC1sZSAoW0RhdGVUaW1lT2Zmc2V0XTo6VXRjTm93LlRvVW5peFRpbWVTZWNvbmRzKCkrNjApKSB7IHRocm93ICdFWFBJUkVEX05PX1JFRlJFU0gnIH0KICAgICRzZWNyZXQgPSBbc3RyaW5nXSRyZWNvcmQuYWNjZXNzX3Rva2VuCiAgfQogICRjb2RlPTgKICBpZiAoJHNlY3JldC5MZW5ndGggLWd0IDQwOTYgLW9yICRzZWNyZXQgLW5vdG1hdGNoICdcQVtBLVphLXowLTkuX34rLy1dKz17MCwzMn1ceicpIHsgdGhyb3cgJ0JBRF9UT0tFTl9GT1JNQVQnIH0KICAkcGhhc2U9NjsgJGNvZGU9OQogICRoYW5kbGVyID0gW1N5c3RlbS5OZXQuSHR0cC5IdHRwQ2xpZW50SGFuZGxlcl06Om5ldygpCiAgJGhhbmRsZXIuQWxsb3dBdXRvUmVkaXJlY3QgPSAkZmFsc2UKICAkaGFuZGxlci5Vc2VQcm94eSA9ICRmYWxzZQogICRodHRwID0gW1N5c3RlbS5OZXQuSHR0cC5IdHRwQ2xpZW50XTo6bmV3KCRoYW5kbGVyKQogICRodHRwLlRpbWVvdXQgPSBbVGltZVNwYW5dOjpGcm9tU2Vjb25kcygxNSkKICAkcmVxID0gW1N5c3RlbS5OZXQuSHR0cC5IdHRwUmVxdWVzdE1lc3NhZ2VdOjpuZXcoW1N5c3RlbS5OZXQuSHR0cC5IdHRwTWV0aG9kXTo6R2V0LCdodHRwczovL2FwaS5odWJhcGkuY29tL2NybS92My9waXBlbGluZXMvZGVhbHMnKQogICRyZXEuSGVhZGVycy5BdXRob3JpemF0aW9uID0gW1N5c3RlbS5OZXQuSHR0cC5IZWFkZXJzLkF1dGhlbnRpY2F0aW9uSGVhZGVyVmFsdWVdOjpuZXcoJ0JlYXJlcicsJHNlY3JldCkKICAkcmVxLkhlYWRlcnMuQWNjZXB0LkFkZChbU3lzdGVtLk5ldC5IdHRwLkhlYWRlcnMuTWVkaWFUeXBlV2l0aFF1YWxpdHlIZWFkZXJWYWx1ZV06Om5ldygnYXBwbGljYXRpb24vanNvbicpKQogICRwaGFzZT03OyAkY29kZT0xMDsgJGF0dGVtcHRlZD0xCiAgJHJlcyA9ICRodHRwLlNlbmRBc3luYygkcmVxLFtTeXN0ZW0uTmV0Lkh0dHAuSHR0cENvbXBsZXRpb25PcHRpb25dOjpSZXNwb25zZUhlYWRlcnNSZWFkKS5HZXRBd2FpdGVyKCkuR2V0UmVzdWx0KCkKICAkcGhhc2U9ODsgJGNvZGU9MTEKICAkc3RhdHVzQnVja2V0PXN3aXRjaCAoW2ludF0kcmVzLlN0YXR1c0NvZGUpIHsgMjAwIHsyMDB9OyA0MDEgezQwMX07IDQwMyB7NDAzfTsgNDI5IHs0Mjl9OyBkZWZhdWx0IHs5OTl9IH0KICBpZiAoW2ludF0kcmVzLlN0YXR1c0NvZGUgLW5lIDIwMCkgeyB0aHJvdyAnSFRUUF9OT1RfMjAwJyB9CiAgJHBoYXNlPTk7ICRjb2RlPTEyCiAgJHN0cmVhbT0kcmVzLkNvbnRlbnQuUmVhZEFzU3RyZWFtQXN5bmMoKS5HZXRBd2FpdGVyKCkuR2V0UmVzdWx0KCkKICAkYnVmZmVyPU5ldy1PYmplY3QgYnl0ZVtdIDY1NTM2CiAgJG1lbT1bU3lzdGVtLklPLk1lbW9yeVN0cmVhbV06Om5ldygpCiAgJGN0cz1bU3lzdGVtLlRocmVhZGluZy5DYW5jZWxsYXRpb25Ub2tlblNvdXJjZV06Om5ldyhbVGltZVNwYW5dOjpGcm9tU2Vjb25kcygxMikpCiAgd2hpbGUgKCgkbj0kc3RyZWFtLlJlYWRBc3luYygkYnVmZmVyLDAsJGJ1ZmZlci5MZW5ndGgsJGN0cy5Ub2tlbikuR2V0QXdhaXRlcigpLkdldFJlc3VsdCgpKSAtZ3QgMCkgewogICAgaWYgKCRtZW0uTGVuZ3RoKyRuIC1ndCAxMDQ4NTc2KSB7IHRocm93ICdCT0RZX0xJTUlUJyB9CiAgICAkbWVtLldyaXRlKCRidWZmZXIsMCwkbikKICB9CiAgJHBoYXNlPTEwOyAkY29kZT0xMwogICRvYmogPSBbVGV4dC5FbmNvZGluZ106OlVURjguR2V0U3RyaW5nKCRtZW0uVG9BcnJheSgpKSB8IENvbnZlcnRGcm9tLUpzb24KICBpZiAoJG51bGwgLWVxICRvYmoucmVzdWx0cyAtb3IgJG51bGwgLW5lICRvYmoucGFnaW5nKSB7IHRocm93ICdCQURfUkVTUE9OU0UnIH0KICAkcD0wOyAkcz0wCiAgZm9yZWFjaCAoJHBpcGVsaW5lIGluIEAoJG9iai5yZXN1bHRzKSkgewogICAgaWYgKCRudWxsIC1lcSAkcGlwZWxpbmUuc3RhZ2VzKSB7IHRocm93ICdCQURfUkVTUE9OU0UnIH0KICAgICRwKys7ICRzICs9IEAoJHBpcGVsaW5lLnN0YWdlcykuQ291bnQKICB9CiAgaWYgKCRwIC1ndCAxMDAwMCAtb3IgJHMgLWd0IDEwMDAwKSB7IHRocm93ICdDT1VOVCcgfQogIFtDb25zb2xlXTo6V3JpdGVMaW5lKChAe3N0YXR1cz0nU1VDQ0VTUyc7aHR0cFJlcXVlc3RzPTE7cGlwZWxpbmVzPSRwO3N0YWdlcz0kcztwaGFzZT0xMDthdHRlbXB0ZWQ9MTtjb2RlPTA7aHR0cEJ1Y2tldD0yMDB9IHwgQ29udmVydFRvLUpzb24gLUNvbXByZXNzKSkKICBleGl0IDAKfSBjYXRjaCB7CiAgIyBObyBleGNlcHRpb24gdGV4dCwgaGVhZGVycywgdG9rZW4sIFBJSSBvciBIVFRQIHJlc3BvbnNlIGJvZHkgcmVhY2hlcyBzdGRvdXQuCiAgW0NvbnNvbGVdOjpXcml0ZUxpbmUoKEB7c3RhdHVzPSdSRUZVU0VEJztwaGFzZT0kcGhhc2U7YXR0ZW1wdGVkPSRhdHRlbXB0ZWQ7Y29kZT0kY29kZTtodHRwQnVja2V0PSRzdGF0dXNCdWNrZXR9IHwgQ29udmVydFRvLUpzb24gLUNvbXByZXNzKSkKICBleGl0IDIKfSBmaW5hbGx5IHsKICBmb3JlYWNoICgkdmFyIGluIEAoJ3N0cmVhbScsJ21lbScsJ2N0cycsJ3JlcScsJ3JlcycsJ2h0dHAnLCdoYW5kbGVyJykpIHsKICAgICR2PUdldC1WYXJpYWJsZSAtTmFtZSAkdmFyIC1WYWx1ZU9ubHkgLUVycm9yQWN0aW9uIFNpbGVudGx5Q29udGludWUKICAgIGlmICgkbnVsbCAtbmUgJHYpIHsgdHJ5IHsgJHYuRGlzcG9zZSgpIH0gY2F0Y2gge30gfQogIH0KfQo=
BK_PAYLOAD
[[ "$(sha256sum "$qa/hubspot-pipeline-broker-diagnostic-candidate.ps1" | cut -d' ' -f1)" == "3a949b4e92a153c83e6c741da3e4056efdcbf9eb9c650d4871b81b5c530a104d" ]]
cat > "$qa/runner.sh" <<'WORKER'
#!/bin/sh
set -u
rc=0
PYTHONDONTWRITEBYTECODE=1 python3 /qa/src/alex_local_decision.py > /qa/runtime/decision.json || rc=$?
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
wid="$(docker create --name bk-alex-business-v2-qa-20261229 --label bk.qa.alex.business.v2=20261229 --pull never --network "$network" --memory 512m --memory-swap 512m --cpus .5 --pids-limit 128 --security-opt no-new-privileges --cap-drop ALL --read-only --tmpfs /tmp:size=64m,mode=1777 --user "$(id -u):$(id -g)" --mount "type=bind,src=$qa/src,dst=/qa/src,readonly" --mount "type=bind,src=$qa/runtime,dst=/qa/runtime" --mount "type=bind,src=$qa/runner.sh,dst=/qa/runner.sh,readonly" --entrypoint /usr/bin/env "$image" -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp TMPDIR=/tmp LANG=C.UTF-8 TZ=UTC BK_ROOT=/qa BK_PORTFOLIO_LOCAL_ONLY=1 /bin/sh /qa/runner.sh)"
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
[[ -z "$(docker ps --filter 'label=bk.qa.alex.business.v2=20261229' --format '{{.ID}}')" && -z "$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.ID}}')" ]]
guard
phase=6
encoded="$(python3 -c 'import base64,pathlib,sys; print(base64.b64encode(pathlib.Path(sys.argv[1]).read_text().encode("utf-16le")).decode())' "$qa/hubspot-pipeline-broker-diagnostic-candidate.ps1")"
attempted=2 # unknown unless broker returns validated receipt
set +e
printf '%s\n' "$route" | timeout 35s docker exec -i bk-ai-workers-app-1 pwsh -NoLogo -NoProfile -NonInteractive -EncodedCommand "$encoded" > "$qa/runtime/broker-result.json"
brokerrc=$?
set -e
[[ "$(wc -c < "$qa/runtime/broker-result.json")" -le 1024 ]]
receipt="$(PYTHONDONTWRITEBYTECODE=1 python3 - "$qa/src" "$qa/runtime/broker-result.json" "$brokerrc" <<'PYRESULT'
import json,sys,pathlib
sys.path.insert(0,sys.argv[1])
from alex_route import check_summary
x=json.loads(pathlib.Path(sys.argv[2]).read_text())
rc=int(sys.argv[3])
if x.get('status')=='SUCCESS':
 assert set(x)=={'status','httpRequests','pipelines','stages','phase','attempted','code','httpBucket'}
 assert rc==0 and all(type(x[k])==int for k in ('phase','attempted','code','httpBucket'))
 assert (x['phase'],x['attempted'],x['code'],x['httpBucket'])==(10,1,0,200)
 a=check_summary({k:x[k] for k in ('status','httpRequests','pipelines','stages')})
 print(a['httpRequests'],a['pipelines'],a['stages'],1,10,0,200)
else:
 assert set(x)=={'status','phase','attempted','code','httpBucket'} and rc==2 and x['status']=='REFUSED'
 assert all(type(x[k])==int for k in ('phase','attempted','code','httpBucket'))
 assert 0<=x['phase']<=10 and x['attempted'] in (0,1) and 1<=x['code']<=13 and x['httpBucket'] in (0,200,401,403,429,999)
 assert x['attempted']==int(x['phase']>=7) and (x['phase']>=8)==(x['httpBucket']!=0)
 print(0,0,0,x['attempted'],x['phase'],x['code'],x['httpBucket'])
PYRESULT
)"
read -r tools pipelines stages attempted brokerphase brokercode httpbucket <<< "$receipt"
guard
if [[ "$tools" == 1 && "$brokerrc" == 0 ]]; then
  result=1; phase=7; success=1
else
  result=0; success=0
fi
