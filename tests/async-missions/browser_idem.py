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
 A='CLI-CUST-DEADBEEF';B='CLI-CUST-CAFEBABE';active=[A];calls=[]
 def fake(objective,**kw):
  calls.append(dict(objective=objective,worker=kw.get('worker_id'),client=kw.get('client_id')))
  time.sleep(1.2)
  return {'Status':'EXECUTED','Authorized':True,'Credits':1,'Result':{'Answer':'FAKE résultat unique'}}
 s.submit_task=fake;s.attach_pending_action=lambda r:r
 s.subscription_blocks_mission=lambda *a,**kw:None;s.worker_block=lambda *a,**kw:None;s.account_email_verified=lambda *a:True
 class Handler(s.Handler):
  def _account_session(self):return {'email':'recette@example.invalid','clientId':active[0]}
  def _gate_authenticated(self):return False
  def log_message(self,*a):pass
 httpd=s.ThreadingHTTPServer(('127.0.0.1',0),Handler);th=threading.Thread(target=httpd.serve_forever,daemon=True);th.start()
 origin='http://127.0.0.1:'+str(httpd.server_port)
 browser=pw.chromium.launch(executable_path=os.environ['BK_TEST_CHROME'],args=['--no-sandbox','--disable-background-networking'])
 page=browser.new_context(viewport={'width':1280,'height':900},service_workers='block',locale='fr-FR').new_page()
 errors=[];blocked=[];payloads=[];lose=[True];drop=[False];poll_fail=[0];switch=[False]
 page.on('pageerror',lambda e:errors.append(str(e)))
 def route(req):
  url=req.request.url
  if not url.startswith(origin+'/'):blocked.append(url.split('/')[2] if '://' in url else 'other');req.abort();return
  if req.request.method=='GET' and '/api/missions/async/' in url and poll_fail[0]>0:
   poll_fail[0]-=1;req.abort();return
  if req.request.method=='POST' and url.endswith('/api/workers/alex/task/async'):
   p=req.request.post_data_json;payloads.append(p)
   if switch[0]: switch[0]=False;active[0]=B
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
  # Complete in another tab before clicking the stale recovery button.
  second=page.context.new_page();second.route('**/*',route);second.goto(origin+'/')
  second.wait_for_function("typeof submitMissionAndWait === 'function'")
  extra={k:v for k,v in payloads[0].items() if k not in ('requestId','objective','expectedClientId')}
  subject=payloads[0]['objective']
  other=second.evaluate("([subject,extra]) => submitMissionAndWait('alex',subject,null,extra)",[subject,extra])
  assert other.get('result') and other.get('terminalReceipt')
  assert len(calls)==1 and len(payloads)==2
  page.get_by_role('button',name='Retrouver la mission').click()
  page.get_by_text('FAKE résultat unique',exact=False).wait_for(timeout=15000)
  assert len(calls)==1 and len(payloads)==3 and len({p['requestId'] for p in payloads})==1
  print('Deux onglets: l’ancien bouton retrouve le reçu terminal; aucune nouvelle mission.',flush=True)
  # Explicit new mission, not an automatic retry. Old terminal receipt remains addressable by its captured identity.
  page.get_by_role('button',name='Lancer une nouvelle mission identique (nouveau débit possible)').click()
  page.locator('#task-result .chat-turn').last.get_by_text('FAKE résultat unique',exact=False).wait_for(timeout=15000)
  assert len(calls)==2 and payloads[-1]['requestId']!=payloads[0]['requestId']
  recovered=second.evaluate("([subject,extra,intent]) => submitMissionAndWait('alex',subject,null,extra,intent)",[subject,extra,other['terminalReceipt']])
  assert recovered.get('result') and len(calls)==2
  print('Nouveau lancement explicite: exactement un nouveau débit fictif; ancien reçu toujours récupérable même après remplacement.',flush=True)
  # Same scenario after page reload: durable active receipt.
  lose[0]=True;drop[0]=False;old_count=len(calls);old_posts=len(payloads)
  page.locator('#task-input').fill('Autre mission fictive après coupure')
  page.locator('#task-form button').click()
  page.get_by_role('button',name='Retrouver la mission').wait_for(timeout=15000)
  assert len(calls)==old_count+1
  page.reload()
  page.locator('#prompt-agent-select option[value=alex]').wait_for(state='attached',timeout=15000)
  page.locator('#nav-catalog').click()
  page.locator('#catalog-grid .worker-card').filter(has_text='Alex').first.locator('.btn-recruit').click()
  page.locator('#task-input').wait_for(state='visible')
  page.locator('.conversation-list-row.active').wait_for(state='visible',timeout=10000)
  page.wait_for_timeout(350)
  page.locator('#task-input').fill('Autre mission fictive après coupure')
  page.locator('#task-form button').click()
  page.get_by_text('FAKE résultat unique',exact=False).wait_for(timeout=15000)
  assert len(calls)==old_count+1 and payloads[old_posts]['requestId']==payloads[old_posts+1]['requestId']
  print('Rechargement: demande active retrouvée et aucun débit supplémentaire.',flush=True)
  # Known receipt, then eight lost polling requests: resume only GET.
  poll_fail[0]=8;old_count=len(calls);old_posts=len(payloads)
  page.locator('#task-input').fill('Troisième mission fictive, interrogation interrompue')
  page.locator('#task-form button').click()
  page.get_by_role('button',name='Retrouver la mission').wait_for(timeout=30000)
  assert len(calls)==old_count+1 and len(payloads)==old_posts+1
  page.get_by_role('button',name='Retrouver la mission').click()
  page.locator('#task-result .chat-turn').last.get_by_text('FAKE résultat unique',exact=False).wait_for(timeout=15000)
  assert len(calls)==old_count+1 and len(payloads)==old_posts+1
  print('JobId connu + 8 polls perdus: reprise GET sans autre POST.',flush=True)
  # LocalStorage terminal write failure must not discard result or replace key.
  old_count=len(calls);old_posts=len(payloads)
  second.evaluate("""() => {const original=Storage.prototype.setItem;window.restoreStorage=()=>Storage.prototype.setItem=original;Storage.prototype.setItem=function(k,v){if(k.startsWith('bk-mission-receipt-v1:') && JSON.parse(v).terminal)throw Error('synthetic storage failure');return original.call(this,k,v);};}""")
  done=second.evaluate("() => submitMissionAndWait('alex','Stockage terminal fictif',null,{level:'STANDARD'})")
  assert done.get('result') and not done.get('terminalReceipt') and len(calls)==old_count+1
  second.evaluate("() => {restoreStorage();}")
  retry=second.evaluate("() => submitMissionAndWait('alex','Stockage terminal fictif',null,{level:'STANDARD'})")
  assert retry.get('terminalReceipt') and len(calls)==old_count+1 and len(payloads)==old_posts+1
  print('Écriture localStorage terminal refusée: résultat visible, ancien reçu valide, aucun débit supplémentaire.',flush=True)
  # Cookie changes between account/me and POST: no mission in the new identity.
  old_count=len(calls);switch[0]=True
  rejected=second.evaluate("() => submitMissionAndWait('alex','Changement de compte fictif',null,{level:'STANDARD'})")
  assert rejected['result']['error']=='MISSION_ACCOUNT_CHANGED' and len(calls)==old_count
  active[0]=A
  print('Changement de compte entre me et POST: 409, zéro appel pipeline.',flush=True)
  # Terminal expiry never submits an old key automatically, but can offer a separate explicit new attempt.
  old_count=len(calls);old_posts=len(payloads)
  scope=retry['terminalReceipt']['scope']
  second.evaluate("""scope => {const r=JSON.parse(localStorage.getItem(scope));r.createdAt=Date.now()-6*86400000;localStorage.setItem(scope,JSON.stringify(r));}""",scope)
  expired=second.evaluate("() => submitMissionAndWait('alex','Stockage terminal fictif',null,{level:'STANDARD'})")
  assert expired['result']['error']=='EXPIRED_MISSION_RECEIPT' and expired.get('terminalReceipt')
  assert len(calls)==old_count and len(payloads)==old_posts
  intentional=dict(expired['terminalReceipt'],newMission=True)
  fresh=second.evaluate("intent => submitMissionAndWait('alex','Stockage terminal fictif',null,{level:'STANDARD'},intent)",intentional)
  assert fresh.get('result') and len(calls)==old_count+1 and len(payloads)==old_posts+1
  print('Reçu terminé expiré: aucune reprise POST; nouveau lancement possible seulement explicitement.',flush=True)
  old_count=len(calls);old_posts=len(payloads)
  second.evaluate("() => {Object.defineProperty(navigator,'locks',{value:undefined,configurable:true});}")
  locked=second.evaluate("() => submitMissionAndWait('alex','Verrou absent fictif',null,{level:'STANDARD'}).catch(e=>({error:e.message}))")
  assert "Verrou de reçu indisponible" in locked['error']
  assert len(calls)==old_count and len(payloads)==old_posts
  second.evaluate("() => {delete navigator.locks;}")
  print('Navigateur sans verrou inter-onglets: refus sûr avant POST.',flush=True)
  assert page.evaluate("Object.keys(localStorage).filter(k=>k.startsWith('bk-mission-receipt-v1:')).length")>=4
  assert not errors,errors
  print('Zéro erreur JavaScript; appels externes bloqués:',blocked,flush=True)
 finally:
  browser.close();httpd.shutdown();httpd.server_close();th.join()
