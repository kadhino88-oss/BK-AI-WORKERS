"""Single read broker, on host only, with durable at-most-one reservation."""
import os, sys, json, hashlib, re, ssl, pathlib, urllib.request
from html.parser import HTMLParser
from datetime import datetime, timezone
URL="https://www.bk-entreprise.com/"
MAX_BODY=1048576
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**kw): return None

def tidy(s):
    return ' '.join(s.split())[:1000]
class Meta(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.titles=[]; self.h1=[]; self.desc=[]; self.canon=[]
        self.in_tag=None; self.buf=[]; self.hidden=[]
    def handle_starttag(self,tag,attrs):
        d=dict(attrs)
        if tag in ('script','style','template','noscript'): self.hidden.append(tag); return
        if self.hidden:return
        if tag in ('title','h1'):
            self.in_tag=tag; self.buf=[]
        if tag=='meta' and d.get('name','').lower()=='description':
            self.desc.append(tidy(d.get('content') or ''))
        if tag=='link' and 'canonical' in (d.get('rel') or '').lower().split():
            self.canon.append(tidy(d.get('href') or ''))
    def handle_endtag(self,tag):
        if self.hidden:
            if tag==self.hidden[-1]:self.hidden.pop()
            return
        if tag==self.in_tag:
            result=tidy(' '.join(self.buf))
            (self.titles if tag=='title' else self.h1).append(result)
            self.in_tag=None;self.buf=[]
    def handle_data(self,data):
        if self.in_tag and not self.hidden:self.buf.append(data)
    def result(self):
        return dict(title=self.titles[:20],description=self.desc[:20],canonical=self.canon[:20],h1=self.h1[:20])
def parse_html(raw,encoding='utf-8'):
    if len(raw)>MAX_BODY: raise ValueError('LIMIT')
    if encoding.lower() not in ('utf-8','utf8','us-ascii','ascii','iso-8859-1','windows-1252'):raise ValueError('CHARSET')
    p=Meta();p.feed(raw.decode(encoding,errors='strict'));p.close();return p.result()
def fetch_once():
    op=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect(),urllib.request.HTTPSHandler(context=ssl.create_default_context()))
    req=urllib.request.Request(URL,headers={'User-Agent':'BK-SEOYA-ReadOnly-QA/1','Accept':'text/html','Accept-Encoding':'identity'},method='GET')
    with op.open(req,timeout=12) as r:
        if r.status!=200 or r.geturl()!=URL or r.headers.get_content_type()!='text/html':raise ValueError('HTTP')
        if r.headers.get('Content-Encoding','identity').lower()!='identity':raise ValueError('ENCODING')
        n=r.headers.get('Content-Length')
        if n is not None and (not n.isdigit() or int(n)>MAX_BODY):raise ValueError('LIMIT')
        raw=r.read(MAX_BODY+1)
        if len(raw)>MAX_BODY:raise ValueError('LIMIT')
        return raw,r.headers.get_content_charset() or 'utf-8'
def canonical(obj):
    return json.dumps(obj,ensure_ascii=True,sort_keys=True,separators=(',',':')).encode()
def validate_receipt(obj,route):
    if set(obj)!={'status','httpRequests','url','routeHash','bodySha256','bodyBytes','capturedAt','metadata'} or obj['status']!='SUCCESS' or type(obj['httpRequests']) is not int or obj['httpRequests']!=1 or obj['url']!=URL or obj['routeHash']!=route:raise ValueError('RECEIPT')
    if not re.fullmatch('[a-f0-9]{64}',obj['bodySha256']) or type(obj['bodyBytes']) is not int or not 0<obj['bodyBytes']<=MAX_BODY:raise ValueError('RECEIPT')
    datetime.fromisoformat(obj['capturedAt'])
    m=obj['metadata']
    if type(m)!=dict or set(m)!={'title','description','canonical','h1'} or any(type(v)!=list or len(v)>20 or any(type(x)!=str or len(x)>1000 for x in v) for v in m.values()):raise ValueError('RECEIPT')
    return obj
def syncdir(p):
    fd=os.open(p,os.O_RDONLY|os.O_DIRECTORY)
    try:os.fsync(fd)
    finally:os.close(fd)
def perform(directory,route,fetch=fetch_once):
    if not re.fullmatch('[a-f0-9]{64}',route):raise ValueError('ROUTE')
    p=pathlib.Path(directory)
    if not p.is_dir() or p.is_symlink():raise ValueError('STATE')
    if (p/'STOP').exists():raise ValueError('STOP')
    receipt=p/'seo-receipt.json'; marker=p/'seo-attempt.lock'
    if receipt.exists():
        if not marker.is_file() or marker.is_symlink() or receipt.is_symlink() or marker.read_text()!=route or receipt.stat().st_size>65536:raise ValueError('STATE')
        return validate_receipt(json.loads(receipt.read_bytes()),route)
    with marker.open('x',encoding='ascii') as f:
        f.write(route);f.flush();os.fsync(f.fileno())
    syncdir(p)
    if (p/'STOP').exists():raise ValueError('STOP')
    raw,encoding=fetch()
    if (p/'STOP').exists():raise ValueError('STOP')
    obj=dict(status='SUCCESS',httpRequests=1,url=URL,routeHash=route,bodySha256=hashlib.sha256(raw).hexdigest(),bodyBytes=len(raw),capturedAt=datetime.now(timezone.utc).isoformat(),metadata=parse_html(raw,encoding))
    blob=canonical(validate_receipt(obj,route))
    if len(blob)>65536:raise ValueError('RECEIPT_LIMIT')
    tmp=p/'seo-receipt.tmp'
    with tmp.open('xb') as f:f.write(blob);f.flush();os.fsync(f.fileno())
    os.replace(tmp,receipt);syncdir(p)
    return obj
def main():
    try:
        if len(sys.argv)!=2 or sys.stdin.isatty():raise ValueError('ARGS')
        route=sys.stdin.read(66)
        if not re.fullmatch('[a-f0-9]{64}\n',route):raise ValueError('ROUTE')
        result=perform(sys.argv[1],route.strip())
        print(canonical(result).decode())
    except Exception:
        print('SEO_READ_REFUSED_OR_FAILED',file=sys.stderr);return 2
    return 0
if __name__=='__main__':sys.exit(main())
