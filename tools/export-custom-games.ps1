<#
  롤 클라이언트(LCU)에서 최근 내전(사용자 설정 게임) 전적을 읽어
  현상금 랭크보드의 "JSON으로 여러 경기 한번에 추가" 형식으로 내보냅니다.

  사용법: 롤 클라이언트를 켠 상태에서 이 파일을 우클릭 → "PowerShell에서 실행"
  결과 JSON은 클립보드에 복사되고, 바탕화면 custom-games.json 에도 저장됩니다.

  옵션: -Count 50  (최근 몇 게임까지 볼지, 기본 20)
        -All       (내전뿐 아니라 모든 게임 포함)
        -GameId 7412345678,7412345679  (최근 목록 대신 이 게임 ID들만 가져오기)
#>
param(
  [int]$Count = 20,
  [switch]$All,
  [string[]]$GameId,
  [string]$Port,
  [string]$Token,
  [switch]$NoPause
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

function Finish([int]$code) {
  if (-not $NoPause) { Write-Host ''; Read-Host '엔터를 누르면 창이 닫힙니다' | Out-Null }
  exit $code
}

function Read-Lockfile([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return $null }
  $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite')
  try { $text = (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Close() }
  $parts = $text.Split(':')
  if ($parts.Length -lt 4) { return $null }
  return @{ Port = $parts[2]; Token = $parts[3] }
}

function Get-LcuAuth {
  try {
    $ux = Get-CimInstance Win32_Process -Filter "Name='LeagueClientUx.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($ux -and $ux.CommandLine) {
      $p = [regex]::Match($ux.CommandLine, '--app-port=(\d+)').Groups[1].Value
      $t = [regex]::Match($ux.CommandLine, '--remoting-auth-token=([\w-]+)').Groups[1].Value
      if ($p -and $t) { return @{ Port = $p; Token = $t } }
    }
  } catch {}
  $dirs = @()
  try {
    $lc = Get-CimInstance Win32_Process -Filter "Name='LeagueClient.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($lc -and $lc.ExecutablePath) { $dirs += (Split-Path -Parent $lc.ExecutablePath) }
  } catch {}
  $dirs += 'C:\Riot Games\League of Legends'
  foreach ($d in $dirs) {
    $auth = Read-Lockfile (Join-Path $d 'lockfile')
    if ($auth) { return $auth }
  }
  return $null
}

# 자리 순서(참가자 번호 1~5 / 6~10) = 탑, 정글, 미드, 원딜, 서폿
$PosOrder = @('TOP', 'JUNGLE', 'MID', 'ADC', 'SUP')

$psCore = $PSVersionTable.PSVersion.Major -ge 6
if (-not $psCore) {
  # Windows PowerShell 5.1: 롤 클라이언트의 자체 서명 인증서 허용 (이 창에서만)
  if (-not ('LcuTrustAll' -as [type])) {
    Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class LcuTrustAll : ICertificatePolicy {
  public bool CheckValidationResult(ServicePoint sp, X509Certificate cert, WebRequest req, int problem) { return true; }
}
"@
  }
  [Net.ServicePointManager]::CertificatePolicy = New-Object LcuTrustAll
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

if ($Port -and $Token) { $auth = @{ Port = $Port; Token = $Token } } else { $auth = Get-LcuAuth }
if (-not $auth) {
  Write-Host '롤 클라이언트를 찾지 못했어요. 클라이언트를 켜고 로그인한 뒤 다시 실행해주세요.' -ForegroundColor Red
  Finish 1
}

$basic = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('riot:' + $auth.Token))
$headers = @{ Authorization = 'Basic ' + $basic; Accept = 'application/json' }

function Lcu([string]$path) {
  $uri = 'https://127.0.0.1:' + $auth.Port + $path
  if ($psCore) {
    $r = Invoke-WebRequest -Uri $uri -Headers $headers -SkipCertificateCheck -UseBasicParsing
  } else {
    $r = Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing
  }
  # 한글이 깨지지 않도록 본문을 UTF-8로 직접 디코딩
  $json = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
  return $json | ConvertFrom-Json
}

try {
  $champNames = @{}
  try {
    foreach ($c in (Lcu '/lol-game-data/assets/v1/champion-summary.json')) { $champNames[[string]$c.id] = $c.name }
  } catch {}

  if ($GameId) {
    # "KR_7412345678" 형식도 허용
    $games = @($GameId | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ gameId = ($_ -replace '^[A-Za-z0-9]+_', '') } })
    Write-Host ('게임 ID ' + $games.Count + '개를 가져올게요.')
  } else {
  $list = Lcu ('/lol-match-history/v1/products/lol/current-summoner/matches?begIndex=0&endIndex=' + $Count)
  $games = @($list.games.games)
  $total = $games.Count
  if (-not $All) { $games = @($games | Where-Object { $_.gameType -eq 'CUSTOM_GAME' -or $_.queueId -eq 0 }) }
  if (-not $All -and $games.Count -eq 0 -and $total -gt 0) {
    Write-Host '최근 게임 종류:' -ForegroundColor Yellow
    $list.games.games | Select-Object -First 5 | ForEach-Object { Write-Host ('  gameType=' + $_.gameType + ' queueId=' + $_.queueId + ' mode=' + $_.gameMode) }
  }
  Write-Host ('최근 ' + $Count + '게임 중 ' + ($(if ($All) { '' } else { '내전 ' })) + $games.Count + '게임을 찾았어요.')
  }

  $out = New-Object System.Collections.ArrayList
  foreach ($g in $games) {
    try {
      $d = Lcu ('/lol-match-history/v1/games/' + $g.gameId)
    } catch {
      Write-Host ('  게임 ' + $g.gameId + ' 를 불러오지 못했어요: ' + $_.Exception.Message) -ForegroundColor Yellow
      continue
    }
    $names = @{}
    foreach ($pi in $d.participantIdentities) {
      $pl = $pi.player
      $n = if ($pl.gameName) { $pl.gameName } else { $pl.summonerName }
      $rid = if ($pl.gameName -and $pl.tagLine) { $pl.gameName + '#' + $pl.tagLine } else { '' }
      $names[[string]$pi.participantId] = @{ name = $n; riotId = $rid }
    }
    $team1 = New-Object System.Collections.ArrayList
    $team2 = New-Object System.Collections.ArrayList
    foreach ($p in $d.participants) {
      $who = $names[[string]$p.participantId]
      if (-not $who -or -not $who.name) { continue }  # 봇 등 이름 없는 참가자 제외
      $s = $p.stats
      $champ = $champNames[[string]$p.championId]
      if (-not $champ) { $champ = '' }
      $row = [ordered]@{
        name = $who.name; riotId = $who.riotId; champion = $champ
        pos = $PosOrder[([int]$p.participantId - 1) % 5]
        k = [int]$s.kills; d = [int]$s.deaths; a = [int]$s.assists
        cs = [int]$s.totalMinionsKilled + [int]$s.neutralMinionsKilled
        dmg = [int]$s.totalDamageDealtToChampions; vision = [int]$s.visionScore
      }
      if ($p.teamId -eq 200) { [void]$team2.Add($row) } else { [void]$team1.Add($row) }
    }
    $win = $d.teams | Where-Object { $_.win -eq 'Win' } | Select-Object -First 1
    $created = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$d.gameCreation).ToLocalTime()
    [void]$out.Add([ordered]@{
      gameId = [string]$d.gameId
      date = $created.ToString('yyyy-MM-dd')
      winner = $(if ($win -and $win.teamId -eq 200) { 2 } else { 1 })
      minutes = [int][math]::Round([double]$d.gameDuration / 60)
      team1 = [object[]]$team1.ToArray()
      team2 = [object[]]$team2.ToArray()
    })
    Write-Host ('  ' + $created.ToString('MM-dd HH:mm') + '  ' + $team1.Count + ' vs ' + $team2.Count + '  (' + $d.gameMode + ')')
  }

  if ($out.Count -eq 0) {
    Write-Host '내보낼 경기가 없어요. (-Count 50 처럼 더 많은 게임을 보거나, 내전 기록이 있는지 확인해주세요)' -ForegroundColor Yellow
    Finish 0
  }

  $json = ConvertTo-Json -InputObject ([object[]]$out.ToArray()) -Depth 6
  $dir = [Environment]::GetFolderPath('Desktop')
  if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { $dir = (Get-Location).Path }
  $file = Join-Path $dir 'custom-games.json'
  [IO.File]::WriteAllText($file, $json, (New-Object Text.UTF8Encoding($false)))
  $copied = $false
  try { Set-Clipboard -Value $json; $copied = $true } catch {}

  Write-Host ''
  Write-Host ($out.Count.ToString() + '경기를 내보냈어요.') -ForegroundColor Green
  if ($copied) { Write-Host '클립보드에 복사됨 → 보드의 "JSON으로 여러 경기 한번에 추가"에 붙여넣으세요.' }
  Write-Host ('파일로도 저장됨: ' + $file)
  Finish 0
} catch {
  Write-Host ('오류: ' + $_.Exception.Message) -ForegroundColor Red
  Finish 1
}
