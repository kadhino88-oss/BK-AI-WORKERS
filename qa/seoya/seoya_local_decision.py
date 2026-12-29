#!/usr/bin/env python3
"""One fixed mission, one model request, no external data or credentials.
Run only inside isolated worker connected to existing internal Ollama network.
"""
import urllib.request, json, sys, hashlib
from seoya_route import check_route,TASK
URL="http://ollama:11434/v1/chat/completions"
PAYLOAD={"model":"qwen2.5:0.5b","temperature":0,"max_tokens":96,"stream":False,
"messages":[{"role":"system","content":'Choisis le seul outil adapte a la mission. Retourne uniquement cet appel JSON sans markdown: {"tool":"public_page_metadata","arguments":{}}. Aucun autre outil ou argument. Ne lis aucun contenu de la page et ne pretend pas avoir fait la requete.'},{"role":"user","content":TASK}]}
def validate_response(resp):
    if not isinstance(resp,dict) or resp.get("model","")!="qwen2.5:0.5b": raise ValueError("MODEL")
    choices=resp.get("choices")
    if not isinstance(choices,list) or len(choices)!=1: raise ValueError("CHOICES")
    msg=choices[0].get("message",{})
    if choices[0].get("finish_reason")!="stop" or msg.get("tool_calls") or msg.get("function_call"): raise ValueError("MODE")
    raw=msg.get("content")
    digest=check_route(raw)
    usage=resp.get("usage",{})
    p,c=usage.get("prompt_tokens"),usage.get("completion_tokens")
    if type(p)!=int or type(c)!=int or not 0<p<=1024 or not 0<c<=96: raise ValueError("USAGE")
    return {"routeHash":digest,"modelRequests":1,"promptTokens":p,"completionTokens":c}
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs): return None
def main():
    try:
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
        request=urllib.request.Request(URL,json.dumps(PAYLOAD).encode(),{"Content-Type":"application/json"},method="POST")
        with opener.open(request,timeout=45) as response:
            if response.status != 200: raise ValueError("HTTP")
            raw=response.read(65537)
            if len(raw)>65536: raise ValueError("LIMIT")
        print(json.dumps(validate_response(json.loads(raw)),sort_keys=True))
    except Exception:
        print("MODEL_ROUTE_REFUSED_OR_FAILED",file=sys.stderr)
        return 2
    return 0
if __name__=="__main__": sys.exit(main())
