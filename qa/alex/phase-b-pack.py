"""Pack only the already-reviewed Git-tracked core source, never runtime data."""
import base64, hashlib, io, json, pathlib, subprocess, sys, tarfile
root=pathlib.Path(sys.argv[1]).resolve()
template=pathlib.Path(sys.argv[2]).read_text()
out=pathlib.Path(sys.argv[3])
assert template.count('__CORE_PAYLOAD__')==1
assert subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD^'],text=True).strip()=='dc6297945dccd9439b57a8a65f08645b8e152c94'
tracked=subprocess.check_output(['git','-C',str(root),'ls-tree','-r','--name-only','-z','HEAD','core']).split(b'\0')
files=[]; mem=io.BytesIO()
with tarfile.open(fileobj=mem,mode='w:gz') as dst:
 for raw in sorted(set(tracked)):
  if not raw:continue
  name=raw.decode('utf-8',errors='strict'); assert name.startswith('core/')
  rel=name[5:]; parts=rel.split('/')
  assert all(x not in ('','.','..') for x in parts)
  if any(x.startswith('.env') or x.endswith(('.pem','.key')) or x in ('runtime-state','secrets','__pycache__') for x in parts):continue
  # Read bytes from exact Git object, not mutable workspace.
  b=subprocess.check_output(['git','-C',str(root),'show','HEAD:'+name]); assert len(b)<=4_000_000
  files.append([rel,hashlib.sha256(b).hexdigest(),len(b)])
  m=tarfile.TarInfo(rel);m.size=len(b);m.mode=0o644;m.mtime=0;dst.addfile(m,io.BytesIO(b))
assert len(files)==615 and sum(x[2] for x in files)==7169708
digest=hashlib.sha256(json.dumps(sorted(files),separators=(',',':'),ensure_ascii=True).encode()).hexdigest()
assert digest=='531231a2c5b3074a5626175e4bdf4698fb28e5f4028094c93a7f3df74ab6f1b6'
payload=mem.getvalue(); assert 0<len(payload)<2_000_000
out.write_text(template.replace('__CORE_PAYLOAD__',base64.encodebytes(payload).decode().strip()))
