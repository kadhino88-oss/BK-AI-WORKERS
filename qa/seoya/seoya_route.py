#!/usr/bin/env python3
"""Accept only a single exact tool decision before the broker is called."""
import json, sys, hashlib
TOOL="public_page_metadata"
TASK="SEOYA, lis les métadonnées de la page publique https://www.bk-entreprise.com/ sans rien modifier."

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

