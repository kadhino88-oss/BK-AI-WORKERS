"""Actual HTTP entry point, synthetic authenticated identities and fake billable pipeline.
No account records, providers, external network or actual debit."""
import importlib.util,json,os,sys,tempfile,threading,time,unittest,uuid,http.client,socket
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

REPO=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(REPO/'dashboard'))
ROOT=tempfile.TemporaryDirectory(prefix='bk-idem-')
os.environ['BK_ROOT']=ROOT.name
os.environ['BK_ASYNC_MAX_PER_CLIENT']='2';os.environ['BK_ASYNC_MAX_GLOBAL']='6'
spec=importlib.util.spec_from_file_location('bk_server_idem',REPO/'dashboard/server.py')
server=importlib.util.module_from_spec(spec);spec.loader.exec_module(server)
A='CLI-CUST-DEADBEEF';B='CLI-CUST-CAFEBABE'
PATH='/api/workers/alex/task/async'
class Tests(unittest.TestCase):
 def setUp(self):
  self.gate=threading.Event();self.calls=[];self.fake_debits=0;self.lock=threading.Lock();self.quota=False;self.worker_blocked=False
  self.orig=(server.submit_task,server.attach_pending_action,server.subscription_blocks_mission,server.subscription_required_payload,server.get_worker_ids,server.conversation_store.conversation_exists)
  def fake(objective,**kw):
   with self.lock:self.calls.append((objective,kw));self.fake_debits+=1
   self.gate.wait(5);return {'Status':'SUCCESS','Authorized':True,'Result':{'Answer':'FAKE'},'Credits':1}
  server.submit_task=fake;server.attach_pending_action=lambda r:r
  server.subscription_blocks_mission=lambda *a,**k:'FAKE_QUOTA' if self.quota else None
  server.subscription_required_payload=lambda *a,**k:{'error':'SUBSCRIPTION_REQUIRED'}
  server.get_worker_ids=lambda:['alex','chloe']
  server.conversation_store.conversation_exists=lambda *a,**k:True
  owner=self
  class Handler(server.Handler):
   def _resolve_client_id(self):
    v=self.headers.get('X-Test-Client');return v if v in (A,B) else None
   def _worker_not_included(self,c,w):
    if owner.worker_blocked:self._send_json({'error':'WORKER_NOT_INCLUDED'},403);return True
    return False
   def log_message(self,*args):pass
  self.httpd=server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
  self.port=self.httpd.server_port
  self.th=threading.Thread(target=self.httpd.serve_forever,daemon=True);self.th.start()
 def tearDown(self):
  self.gate.set();self.httpd.shutdown();self.httpd.server_close();self.th.join()
  end=time.time()+5
  while time.time()<end and (server._ASYNC_ACTIVE or server._ASYNC_QUEUE):time.sleep(.02)
  (server.submit_task,server.attach_pending_action,server.subscription_blocks_mission,server.subscription_required_payload,server.get_worker_ids,server.conversation_store.conversation_exists)=self.orig
 def req(self,path=PATH,body=None,client=A):
  c=http.client.HTTPConnection('127.0.0.1',self.port,timeout=5)
  try:
   headers={'Content-Type':'application/json'}
   if client:headers['X-Test-Client']=client
   c.request('GET' if body is None else 'POST',path,body=json.dumps(body) if body is not None else None,headers=headers)
   r=c.getresponse();return r.status,json.loads(r.read())
  finally:c.close()
 def data(self,**kw):return dict(objective='Mission fictive identique',requestId=uuid.uuid4().hex,level='STANDARD')|kw
 def wait_calls(self,n):
  end=time.time()+3
  while time.time()<end and len(self.calls)<n:time.sleep(.01)
  self.assertEqual(len(self.calls),n)
 def done(self,job):
  self.gate.set();end=time.time()+5
  while time.time()<end:
   code,s=self.req('/api/missions/async/'+job)
   if s.get('status')=='DONE':return s
   time.sleep(.02)
  self.fail('job not done')
 def test_lost_response_concurrent_retries_single_debit(self):
  p=self.data();raw=json.dumps(p).encode()
  # Send a valid request, drop TCP connection before reading the receipt.
  sock=socket.create_connection(('127.0.0.1',self.port),timeout=2)
  sock.sendall((f'POST {PATH} HTTP/1.1\r\nHost: 127.0.0.1:{self.port}\r\nX-Test-Client: {A}\r\nContent-Type: application/json\r\nContent-Length: {len(raw)}\r\nConnection: close\r\n\r\n').encode()+raw)
  sock.close();self.wait_calls(1)
  # Same key concurrently, including after quota/entitlement have changed.
  self.quota=True;self.worker_blocked=True
  with ThreadPoolExecutor(max_workers=8) as pool:r=list(pool.map(lambda _:self.req(body=p),range(8)))
  self.assertTrue(all(code==202 and j['replayed'] for code,j in r),r)
  ids={j['jobId'] for code,j in r};self.assertEqual(len(ids),1);self.assertEqual(self.fake_debits,1)
  job=ids.pop();s=self.done(job);self.assertEqual(s['Credits'] if 'Credits' in s else s['result']['Credits'],1)
  self.assertEqual(self.req(body=p)[1]['status'],'DONE');self.assertEqual(self.fake_debits,1)
 def test_scope_conflict_isolation_and_legacy(self):
  p=self.data();code,a=self.req(body=p);self.assertEqual(code,202)
  self.assertEqual(self.req(body=p|{'objective':'Autre objectif'})[0],409)
  self.assertEqual(self.req(body=p|{'level':'EXPERT'})[0],409)
  self.assertEqual(self.req(body=p|{'conversationId':'OTHER'})[0],409)
  self.assertEqual(self.req('/api/chloe/task/async',p)[0],409)
  self.assertEqual(self.req('/api/missions/async/'+a['jobId'],client=B)[0],403)
  code,b=self.req(body=p,client=B);self.assertEqual(code,202);self.assertNotEqual(a['jobId'],b['jobId'])
  self.assertEqual(self.req(body=p,client=None)[0],401)
  self.wait_calls(2);self.gate.set()
  self.done(a['jobId'])
  code,c=self.req(body={'objective':'Ancien client sans clé'});self.assertEqual(code,202)
  self.assertNotEqual(c['jobId'],a['jobId'])
 def test_restart_receipt_persists(self):
  p=self.data();code,a=self.req(body=p);self.assertEqual(code,202);self.wait_calls(1);self.done(a['jobId'])
  # Re-import exact server from same local persisted job directory (new process state).
  spec2=importlib.util.spec_from_file_location('bk_server_restart',REPO/'dashboard/server.py');new=importlib.util.module_from_spec(spec2);spec2.loader.exec_module(new)
  got=new.submit_task_async(p['objective'],'alex',A,level=p['level'],request_id=p['requestId'])
  self.assertEqual(got['jobId'],a['jobId']);self.assertTrue(got['replayed']);self.assertEqual(got['status'],'DONE')
 def test_invalid_key_no_debit(self):
  for key in ('../../etc/passwd',{'x':1},'A'*32,23):
   self.assertEqual(self.req(body=self.data(requestId=key))[0],400)
  self.assertEqual(len(self.calls),0)
 def test_corrupt_record_fails_closed(self):
  p=self.data()
  jid,_=server._async_request_identity(p['requestId'],p['objective'],'alex',A,False,p['level'],None,'')
  path=Path(server._async_job_path(jid));path.parent.mkdir(parents=True,exist_ok=True);path.write_text('{')
  self.assertEqual(self.req(body=p)[0],503);self.assertEqual(self.fake_debits,0)
 def test_quota_refusal_before_admission_then_retry(self):
  p=self.data();self.quota=True;self.assertEqual(self.req(body=p)[0],402)
  self.assertEqual(self.fake_debits,0)
  self.quota=False;code,a=self.req(body=p);self.assertEqual(code,202);self.wait_calls(1)
  self.assertEqual(self.req(body=p)[1]['jobId'],a['jobId'])
  self.assertEqual(self.fake_debits,1)
 def test_claim_fail_closed(self):
  p=self.data()
  jid,_=server._async_request_identity(p['requestId'],p['objective'],'alex',A,False,p['level'],None,'')
  path=Path(server._async_job_path(jid)+'.claim');path.parent.mkdir(parents=True,exist_ok=True);path.touch()
  self.assertEqual(self.req(body=p)[0],503);self.assertEqual(self.fake_debits,0)
  path.unlink()
  code,r=self.req(body=p);self.assertEqual(code,202);self.wait_calls(1);self.assertFalse(path.exists())
 def test_account_changed_after_browser_identity_lookup_is_rejected(self):
  for path in (PATH,'/api/chloe/task/async'):
   p=self.data(expectedClientId=A)
   self.assertEqual(self.req(path,p,client=B)[0],409)
   self.assertEqual(self.req(path,p|{'expectedClientId':None},client=A)[0],409)
   self.assertEqual(self.fake_debits,0)
  p=self.data(expectedClientId=A)
  code,r=self.req(PATH,p,client=A);self.assertEqual(code,202);self.wait_calls(1)
  self.assertEqual(self.req(PATH,p,client=B)[0],409)
  self.assertEqual(self.req(PATH,p,client=A)[1]['jobId'],r['jobId'])
  self.assertEqual(self.fake_debits,1)
 def test_chloe_mode_fingerprint(self):
  p=self.data(mode='mission');code,a=self.req('/api/chloe/task/async',p);self.assertEqual(code,202)
  self.assertEqual(self.req('/api/chloe/task/async',p|{'mode':'other'})[0],409)
  self.assertEqual(self.req('/api/chloe/task/async',p)[1]['jobId'],a['jobId']);self.wait_calls(1)
 def test_failed_launch_is_error_and_replay_is_not_new_mission(self):
  for result,expected in (({'error':'SUBMIT_FAILED','detail':'FAKE_DIAGNOSTIC_INTERNAL'},'SUBMIT_FAILED'),({'error':'SUBMIT_EXCEPTION'},'SUBMIT_EXCEPTION'),({'error':'SUBMIT_TIMEOUT'},'SUBMIT_TIMEOUT'),({'error':'UNKNOWN_LAUNCH_ERROR'},'SUBMIT_INVALID_RESULT'),({},'SUBMIT_INVALID_RESULT'),(None,'SUBMIT_INVALID_RESULT')):
   with self.subTest(expected=expected,result=result):
    calls=[]; attached=[]
    def failed(*args,**kwargs):
     calls.append(1);return result
    server.submit_task=failed
    server.attach_pending_action=lambda r:(attached.append(1),r)[1]
    p=self.data();code,a=self.req(body=p);self.assertEqual(code,202)
    job=a['jobId'];end=time.monotonic()+5;b={}
    while time.monotonic()<end:
     code,b=self.req('/api/missions/async/'+job)
     if b.get('status') in ('ERROR','DONE'):break
     time.sleep(.02)
    self.assertEqual(code,200);self.assertEqual(b.get('status'),'ERROR',b)
    self.assertEqual(b.get('errorCode'),expected);self.assertNotIn('result',b)
    self.assertNotIn('FAKE_DIAGNOSTIC_INTERNAL',json.dumps(b))
    code,replayed=self.req(body=p);self.assertEqual(code,202)
    self.assertTrue(replayed.get('replayed'));self.assertEqual(replayed['jobId'],job)
    self.assertEqual(calls,[1]);self.assertFalse(attached)
 def test_project_engine_unverified_refused_and_resume_pauses_before_debit(self):
  from unittest.mock import patch
  def outage(*args):raise RuntimeError('Synthetic probe failure')
  env={'BK_PROJECTS':'1','BK_PROJECTS_ALLOW':A,'BK_SECRET_ANTHROPIC':'SYNTHETIC_TEST_NOT_A_KEY'}
  caps=lambda *_:server.provider_router.capabilities_for('anthropic')
  with patch.object(server,'DASHBOARD_CLIENT_ID',A),patch.object(server,'engine_capabilities',caps):
   service,api=server.projects_wiring.build(server,env=env,resolve_scope=lambda c:dict(chloe=True,allowed=['alex'],denied=[]))
   with patch.object(server,'PROJECTS',service),patch.object(server,'PROJECTS_API',api):
    code,out=self.req('/api/projects',dict(goal='Projet fictif à reprendre'))
    self.assertEqual(code,201,out);pid=out['projectId']
    for label,probe in [('outage',outage),('none',None),('invalid',lambda *_:dict(engine='anthropic',longProjects='true',toolUse='reliable')),('ollama',lambda *_:server.provider_router.capabilities_for('ollama'))]:
     with self.subTest(label=label),patch.object(server,'engine_capabilities',probe):
      code,out=self.req('/api/projects',dict(goal='Contrôle fictif du moteur'))
      self.assertEqual(code,400,out);self.assertEqual(out.get('error'),'ENGINE_NO_PROJECTS');self.assertNotIn('projectId',out)
    with patch.object(server,'engine_capabilities',outage):
     code,out=self.req('/api/projects',dict(goal='Choix explicite fictif',projectEngine='anthropic'))
     self.assertEqual(code,400,out);self.assertEqual(out.get('error'),'ENGINE_NO_PROJECTS')
     for index in range(2):
      if index:
       code,out=self.req('/api/projects/'+pid+'/resume',{})
       self.assertEqual(code,200,out);self.assertEqual(out['status'],'PLANNING')
      self.assertFalse(service._start_step(pid,'PLAN1',service.now()))
      st=service.store.state(pid);self.assertEqual(st['status'],'PAUSED');self.assertEqual(st['statusReason'],'ENGINE_NO_PROJECTS')
      self.assertEqual(st['budget']['creditsCharged'],0);self.assertEqual(st['counters']['stepsRun'],0)
     code,out=self.req('/api/projects/'+pid+'/cancel',{});self.assertEqual(code,200,out)
     self.assertEqual(service.store.state(pid)['status'],'CANCELLED');self.assertFalse(service._start_step(pid,'PLAN1',service.now()))
if __name__=='__main__':unittest.main(verbosity=2)
