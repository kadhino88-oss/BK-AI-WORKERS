# Fixed one-call, read-only broker using existing CLI-DASHBOARD credential.
# No refresh, no raw customer data/model context, no token argument/output.
[CmdletBinding()]
param([switch]$MetadataOnly)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$VerbosePreference = 'SilentlyContinue'
$DebugPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'
$phase=0; $attempted=0; $code=1; $statusBucket=0
try {
  if ($env:BK_ROOT -cne '/data/app') { throw 'ROOT' }
  $phase=1; $code=2
  if (-not $MetadataOnly) {
    $approved = [Console]::In.ReadLine()
  if ($approved -cnotmatch '\A[a-f0-9]{64}\z') { throw 'ROUTE' }
  if ($null -ne [Console]::In.ReadLine()) { throw 'ROUTE_TRAILING' }
  }
  $phase=2; $code=3
  $client = 'CLI-DASHBOARD'
  $activePath = '/data/app/core/connectors/data/CLI-DASHBOARD.json'
  if (-not (Test-Path -LiteralPath $activePath -PathType Leaf)) { throw 'INACTIVE' }
  $active = @(Get-Content -LiteralPath $activePath -Raw | ConvertFrom-Json)
  if ($active -cnotcontains 'hubspot.controlled' -and $active -cnotcontains 'hubspot') { throw 'INACTIVE' }
  $phase=3; $code=4
  if ($MetadataOnly) {
    if (-not (Test-Path -LiteralPath '/data/app/core/connectors/Client-Credential-Store.ps1' -PathType Leaf) -or
        -not (Test-Path -LiteralPath '/data/app/core/connectors/client-credentials/data/CLI-DASHBOARD/hubspot.json' -PathType Leaf) -or
        [string]::IsNullOrWhiteSpace($env:BK_SECRET_CRED_ENCRYPTION_KEY)) { throw 'METADATA_MISSING' }
    [Console]::WriteLine('{"status":"METADATA_CONFIRMED","phase":3,"attempted":0,"code":0,"httpBucket":0}')
    exit 0
  }
  . '/data/app/core/connectors/Client-Credential-Store.ps1'
  if (-not (Test-BKClientCredential -ClientId $client -Provider 'hubspot')) { throw 'NO_CREDENTIAL' }
  $phase=4; $code=5
  $secret = Get-BKClientCredentialValue -ClientId $client -Provider 'hubspot'
  if (-not $secret) { throw 'NO_CREDENTIAL_VALUE' }
  $phase=5; $code=6
  if ($secret.TrimStart().StartsWith('{')) {
    $record = $secret | ConvertFrom-Json
    if (-not $record.access_token -or ($record.vendor -and $record.vendor -cne 'hubspot')) { throw 'BAD_TOKEN' }
    $code=7
    if ($record.expires_at -and [int64]$record.expires_at -le ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds()+60)) { throw 'EXPIRED_NO_REFRESH' }
    $secret = [string]$record.access_token
  }
  $code=8
  if ($secret.Length -gt 4096 -or $secret -notmatch '\A[A-Za-z0-9._~+/-]+={0,32}\z') { throw 'BAD_TOKEN_FORMAT' }
  $phase=6; $code=9
  $handler = [System.Net.Http.HttpClientHandler]::new()
  $handler.AllowAutoRedirect = $false
  $handler.UseProxy = $false
  $http = [System.Net.Http.HttpClient]::new($handler)
  $http.Timeout = [TimeSpan]::FromSeconds(15)
  $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get,'https://api.hubapi.com/crm/v3/pipelines/deals')
  $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$secret)
  $req.Headers.Accept.Add([System.Net.Http.Headers.MediaTypeWithQualityHeaderValue]::new('application/json'))
  $phase=7; $code=10; $attempted=1
  $res = $http.SendAsync($req,[System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
  $phase=8; $code=11
  $statusBucket=switch ([int]$res.StatusCode) { 200 {200}; 401 {401}; 403 {403}; 429 {429}; default {999} }
  if ([int]$res.StatusCode -ne 200) { throw 'HTTP_NOT_200' }
  $phase=9; $code=12
  $stream=$res.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
  $buffer=New-Object byte[] 65536
  $mem=[System.IO.MemoryStream]::new()
  $cts=[System.Threading.CancellationTokenSource]::new([TimeSpan]::FromSeconds(12))
  while (($n=$stream.ReadAsync($buffer,0,$buffer.Length,$cts.Token).GetAwaiter().GetResult()) -gt 0) {
    if ($mem.Length+$n -gt 1048576) { throw 'BODY_LIMIT' }
    $mem.Write($buffer,0,$n)
  }
  $phase=10; $code=13
  $obj = [Text.Encoding]::UTF8.GetString($mem.ToArray()) | ConvertFrom-Json
  if ($null -eq $obj.results -or $null -ne $obj.paging) { throw 'BAD_RESPONSE' }
  $p=0; $s=0
  foreach ($pipeline in @($obj.results)) {
    if ($null -eq $pipeline.stages) { throw 'BAD_RESPONSE' }
    $p++; $s += @($pipeline.stages).Count
  }
  if ($p -gt 10000 -or $s -gt 10000) { throw 'COUNT' }
  [Console]::WriteLine((@{status='SUCCESS';httpRequests=1;pipelines=$p;stages=$s;phase=10;attempted=1;code=0;httpBucket=200} | ConvertTo-Json -Compress))
  exit 0
} catch {
  # No exception text, headers, token, PII or HTTP response body reaches stdout.
  [Console]::WriteLine((@{status='REFUSED';phase=$phase;attempted=$attempted;code=$code;httpBucket=$statusBucket} | ConvertTo-Json -Compress))
  exit 2
} finally {
  foreach ($var in @('stream','mem','cts','req','res','http','handler')) {
    $v=Get-Variable -Name $var -ValueOnly -ErrorAction SilentlyContinue
    if ($null -ne $v) { try { $v.Dispose() } catch {} }
  }
}
