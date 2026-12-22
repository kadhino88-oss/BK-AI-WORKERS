"""Actual production dashboard UI served from isolated copy; fake mission execution only."""
import os,sys,tempfile,shutil,pathlib,importlib.util,threading,time,json
from playwright.sync_api import sync_playwright
assert [x.split(':')[0].strip() for x in pathlib.Path('/proc/net/dev').read_text().splitlines()[2:]]==['lo']
repo=pathlib.Path(sys.argv[1]).resolve() if len(sys.argv)>1 else pathlib.Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory() as temp,sync_playwright() as pw:
 root=pathlib.Path(temp)/'repo';root.mkdir()
 def ignore(d,names):return {x for x in names if x in ('__pycache__','.gate','.secrets','client-credentials','data','runs','credentials') or x.endswith('.pyc')}
 for name in ('dashboard','core','workers','chloe','orchestrator'):
  shutil.copytree(repo/name,root/name,ignore=ignore)
 os.environ['BK_ROOT']=str(root);os.environ['BK_PROJECTS']='0';os.environ['BK_STATUS_DISABLE']='1'
 sys.path.insert(0,str(root/'dashboard'))
 spec=importlib.util.spec_from_file_location('bk_browser',root/'dashboard/server.py');s=importlib.util.module_from_spec(spec);spec.loader.exec_module(s)
 A='CLI-CUST-DEADBEEF';calls=[]
 def fake(objective,**kw):
  calls.append(dict(objective=objective,worker=kw.get('worker_id'),client=kw.get('client_id')))
  time.sleep(1.2)
  return {'Status':'EXECUTED','Authorized':True,'Credits':1,'Result':{'Answer':'FAKE résultat unique'}}
 s.submit_task=fake;s.attach_pending_action=lambda r:r
 s.subscription_blocks_mission=lambda *a,**kw:None;s.worker_block=lambda *a,**kw:None;s.account_email_verified=lambda *a:True
 class Handler(s.Handler):
  def _account_session(self):return {'email':'recette@example.invalid','clientId':A}
  def _gate_authenticated(self):return False
  def log_message(self,*a):pass
 httpd=s.ThreadingHTTPServer(('127.0.0.1',0),Handler);th=threading.Thread(target=httpd.serve_forever,daemon=True);th.start()
 origin='http://127.0.0.1:'+str(httpd.server_port)
 browser=pw.chromium.launch(executable_path=os.environ['BK_TEST_CHROME'],args=['--no-sandbox','--disable-background-networking'])
 page=browser.new_page(viewport={'width':1280,'height':900},service_workers='block',locale='fr-FR')
 errors=[];blocked=[];payloads=[];lose=[True];drop=[False];poll_fail=[0]
 page.on('pageerror',lambda e:errors.append(str(e)))
 def route(req):
  url=req.request.url
  if not url.startswith(origin+'/'):blocked.append(url.split('/')[2] if '://' in url else 'other');req.abort();return
  if req.request.method=='GET' and '/api/missions/async/' in url and poll_fail[0]>0:
   poll_fail[0]-=1;req.abort();return
  if req.request.method=='POST' and url.endswith('/api/workers/alex/task/async'):
   p=req.request.post_data_json;payloads.append(p)
   if lose[0]:
    lose[0]=False
    response=req.fetch()
    assert response.status==202
    drop[0]=True;req.abort();return
  req.continue_()
 page.route('**/*',route)
 try:
  page.goto(origin+'/')
  try:page.locator('#prompt-agent-select option[value=alex]').wait_for(state='attached',timeout=15000)
  except Exception:
   print('Worker ids',s.get_worker_ids(),'JS errors',errors,flush=True);raise
  page.locator('#nav-catalog').click()
  page.locator('#catalog-grid .worker-card').filter(has_text='Alex').first.locator('.btn-recruit').click()
  page.locator('#task-input').wait_for(state='visible')
  page.locator('.conversation-list-row.active').wait_for(state='visible',timeout=10000)
  page.wait_for_timeout(350)
  page.locator('#task-input').fill('Mission fictive de recette réseau')
  page.locator('#task-form button').click()
  try:page.get_by_role('button',name='Retrouver la mission').wait_for(timeout=15000)
  except Exception:
   print('DIAG',len(payloads),len(calls),drop[0],errors,page.locator('#task-error').inner_text(),page.locator('#task-result').inner_text()[:500],flush=True);raise
  assert drop[0] and len(calls)==1,payloads
  assert 'requestId' in payloads[0]
  page.get_by_role('button',name='Retrouver la mission').click()
  page.get_by_text('FAKE résultat unique',exact=False).wait_for(timeout=15000)
  assert len(payloads)==2 and payloads[0]['requestId']==payloads[1]['requestId']
  assert len(calls)==1
  print('Vrai catalogue Workers → fiche Alex : réponse POST perdue après acceptation, bouton Retrouver, même requestId, un appel pipeline fake, réponse unique.',flush=True)
  # Same scenario after page reload, which also verifies durable browser storage.
  lose[0]=True;drop[0]=False
  page.locator('#task-input').fill('Autre mission fictive après coupure')
  page.locator('#task-form button').click()
  page.get_by_role('button',name='Retrouver la mission').wait_for(timeout=15000)
  assert len(calls)==2
  page.reload()
  try:page.locator('#prompt-agent-select option[value=alex]').wait_for(state='attached',timeout=15000)
  except Exception:
   print('Worker ids',s.get_worker_ids(),'JS errors',errors,flush=True);raise
  page.locator('#nav-catalog').click()
  page.locator('#catalog-grid .worker-card').filter(has_text='Alex').first.locator('.btn-recruit').click()
  page.locator('#task-input').wait_for(state='visible')
  page.locator('.conversation-list-row.active').wait_for(state='visible',timeout=10000)
  page.wait_for_timeout(350)
  page.locator('#task-input').fill('Autre mission fictive après coupure')
  page.locator('#task-form button').click()
  page.get_by_text('FAKE résultat unique',exact=False).wait_for(timeout=15000)
  assert len(calls)==2
  assert payloads[2]['requestId']==payloads[3]['requestId']
  print('Fermeture logique/rechargement : même demande et conversation récupèrent même reçu, aucun second appel fake.',flush=True)
  # Known receipt, then eight lost polling requests: recovery must use GET not another POST.
  poll_fail[0]=8
  page.locator('#task-input').fill('Troisième mission fictive, interrogation interrompue')
  page.locator('#task-form button').click()
  page.get_by_role('button',name='Retrouver la mission').wait_for(timeout=30000)
  assert len(calls)==3 and len(payloads)==5
  page.get_by_role('button',name='Retrouver la mission').click()
  page.locator('#task-result .chat-turn').last.get_by_text('FAKE résultat unique',exact=False).wait_for(timeout=15000)
  assert len(calls)==3 and len(payloads)==5
  print('Reçu jobId connu + 8 polls perdus : bouton Retrouver reprend GET, aucun POST supplémentaire ni débit fake.',flush=True)
  # Assert the terminal success removes its receipt so a new intentional repeat remains possible.
  assert page.evaluate("Object.keys(localStorage).filter(k=>k.startsWith('bk-mission-receipt-v1:')).length")==0
  assert not errors,errors
  print('Zéro erreur JavaScript; appels externes bloqués:',blocked,flush=True)
 finally:
  browser.close();httpd.shutdown();httpd.server_close();th.join()
