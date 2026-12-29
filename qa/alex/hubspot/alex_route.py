#!/usr/bin/env python3
"""Accept only a single exact tool decision before the broker is called."""
import json, sys, hashlib
TOOL="hubspot_pipeline_health"
TASK="Alex, compte les pipelines de ventes et leurs étapes dans notre CRM HubSpot sans rien modifier."

def check_route(raw):
    if not isinstance(raw, str) or len(raw) > 256: raise ValueError("ROUTE")
    def unique(pairs):
        out={}
        for k,v in pairs:
            if k in out: raise ValueError("DUPLICATE")
            out[k]=v
        return out
    value=json.loads(raw,object_pairs_hook=unique)
    if value != {"tool":TOOL, "arguments":{}}: raise ValueError("ROUTE")
    return hashlib.sha256(raw.encode()).hexdigest()

def check_summary(obj):
    keys={"status","httpRequests","pipelines","stages"}
    if type(obj)!=dict or set(obj)!=keys or obj["status"]!="SUCCESS" or type(obj["httpRequests"])!=int or obj["httpRequests"]!=1:
        raise ValueError("PROOF")
    if any(type(obj[k])!=int or not 0<=obj[k]<=10000 for k in ("pipelines","stages")): raise ValueError("COUNT")
    if obj["pipelines"]==0 and obj["stages"]!=0: raise ValueError("COUNT")
    return obj
if __name__=="__main__":
    try:
        if sys.argv[1:] == ["route"]: print(check_route(sys.stdin.read(257)))
        elif sys.argv[1:] == ["summary"]: print(json.dumps(check_summary(json.loads(sys.stdin.read(1024))),sort_keys=True))
        else: raise ValueError("MODE")
    except Exception: print("REFUSED",file=sys.stderr); sys.exit(2)
