# -Otomatik: started by the icon's update button, so nothing is asked.
# -Eski: skip the update check and use the versions already in the package (internal fallback).
param([switch]$Kaldir, [switch]$Guncelle, [switch]$Eski, [switch]$Otomatik)
# Routes only Discord through Cloudflare WARP (wgcf + WireSock). Undoes its own changes if the tunnel does not work.
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$log     = Join-Path $env:TEMP 'discord-vpn-kurulum.log'
$verFile = Join-Path $PSScriptRoot 'surumler.json'
$root    = "$env:ProgramFiles\WireSock Secure Connect"
$ws      = "$root\sdk\wiresock-client.exe"
$svc     = 'wiresock-client-service'
$tag     = 'DiscordVPN-DNS'
$domains = 'discord.com', 'discord.gg', 'discordapp.com', 'discordapp.net', '.discord.com', '.discord.gg', '.discordapp.com', '.discordapp.net', '.discord.media', '.discordcdn.com'
$simge   = 'Discord VPN Simgesi'
$simgeDir = "$env:ProgramFiles\Discord VPN"
$updateDir = "$simgeDir Guncelleme"
$work    = Join-Path $env:TEMP ('dcvpn-' + [guid]::NewGuid().ToString('N'))

function L($s, $renk = 'Gray') {
    Write-Host $s -ForegroundColor $renk
    "$(Get-Date -Format HH:mm:ss) $s" | Out-File $log -Append -Encoding utf8
}
# Native tools write normal messages to stderr, which 'Stop' would turn into errors.
function Run([scriptblock]$b) {
    $ErrorActionPreference = 'Continue'
    & $b 2>&1 | Out-Null
    $LASTEXITCODE
}
function Read-Versions { [IO.File]::ReadAllText($verFile) | ConvertFrom-Json }
function Save-Versions($v) { [IO.File]::WriteAllText($verFile, ($v | ConvertTo-Json), (New-Object Text.UTF8Encoding($false))) }

# Latest versions with the SHA-256 published by GitHub (wgcf) and Microsoft's winget repository (WireSock).
function Get-Latest {
    $h = @{ 'User-Agent' = 'discord-vpn-kurulum' }
    $r = Invoke-RestMethod 'https://api.github.com/repos/ViRb3/wgcf/releases/latest' -Headers $h -TimeoutSec 20
    $a = $r.assets | Where-Object name -match '^wgcf_[\d.]+_windows_amd64\.exe$' | Select-Object -First 1
    if ($a.digest -notmatch '^sha256:([0-9a-fA-F]{64})$') { throw 'wgcf sürüm bilgisi okunamadı.' }
    $wg = [pscustomobject]@{ surum = $r.tag_name.TrimStart('v'); url = $a.browser_download_url; sha256 = $Matches[1].ToUpper() }

    $dirs = Invoke-RestMethod 'https://api.github.com/repos/microsoft/winget-pkgs/contents/manifests/n/NTKERNEL/WireSockVPNClientCLI' -Headers $h -TimeoutSec 20
    $v = $dirs | ForEach-Object name | Where-Object { $_ -match '^\d+(\.\d+){1,3}$' } | Sort-Object { [version]$_ } -Descending | Select-Object -First 1
    $m = Invoke-RestMethod "https://raw.githubusercontent.com/microsoft/winget-pkgs/master/manifests/n/NTKERNEL/WireSockVPNClientCLI/$v/NTKERNEL.WireSockVPNClientCLI.installer.yaml" -Headers $h -TimeoutSec 20
    if ($m -notmatch 'Architecture:\s*x64\s+InstallerUrl:\s*(https://wiresock\.net/\S+)\s+InstallerSha256:\s*([0-9a-fA-F]{64})') { throw 'WireSock sürüm bilgisi okunamadı.' }
    [pscustomobject]@{ wgcf = $wg; wiresock = [pscustomobject]@{ surum = $v; url = $Matches[1]; sha256 = $Matches[2].ToUpper() } }
}
function Get-Updates($cur, $new) {
    foreach ($n in 'wgcf', 'wiresock') { if ([version]$new.$n.surum -gt [version]$cur.$n.surum) { $n } }
}

function Remove-Dns {
    Get-DnsClientNrptRule | Where-Object Comment -eq $tag | ForEach-Object { Remove-DnsClientNrptRule -Name $_.Name -Force }
    Clear-DnsClientCache
}
function Remove-Svc {
    if (Get-Service $svc -EA SilentlyContinue) {
        Stop-Service $svc -Force -EA SilentlyContinue
        [void](Run { & $ws uninstall })
        for ($i = 0; $i -lt 10 -and (Get-Service $svc -EA SilentlyContinue); $i++) { Start-Sleep 1 }
    }
}
function Install-Svc($name) {
    if ((Run { & $ws install -start-type 2 -config $name -log-level error }) -ne 0) { throw 'VPN servisi kurulamadı.' }
    Start-Service $svc
}
function Get-WireSock {
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -EA SilentlyContinue |
        Where-Object { $_.DisplayName -like 'WireSock Secure Connect SDK*' -and $_.QuietUninstallString } |
        Sort-Object { [version]$_.DisplayVersion } -Descending | Select-Object -First 1
}
function Remove-WireSock {
    if ((Get-WireSock).QuietUninstallString -match '^"([^"]+)"') {
        $p = Start-Process $Matches[1] -ArgumentList '/uninstall /quiet /norestart' -Wait -PassThru
        L "WireSock kaldırıldı (kod $($p.ExitCode))."
    }
}

# Icon next to the clock: shows the state and moves to the next server when the tunnel stops working.
function Stop-Simge {
    Stop-ScheduledTask $simge -EA SilentlyContinue
    Get-Process DiscordVPN -EA SilentlyContinue | Stop-Process -Force
    Start-Sleep 1
}
function Remove-Simge {
    Stop-Simge
    Unregister-ScheduledTask $simge -Confirm:$false -EA SilentlyContinue
    foreach ($d in $simgeDir, $updateDir) { if (Test-Path $d) { Remove-Item $d -Recurse -Force -EA SilentlyContinue } }
}
function Install-Simge($results, $limit) {
    # Runs elevated at logon, so it must live where only administrators can write.
    New-Item -ItemType Directory $simgeDir -Force | Out-Null
    $exe = "$simgeDir\DiscordVPN.exe"
    # The working icon is kept until the new one has proved itself.
    if (Test-Path $exe) { Copy-Item $simgeDir "$work\simge" -Recurse; Remove-Item $exe -Force }
    Add-Type -Path "$PSScriptRoot\izleyici.cs" -OutputAssembly $exe -OutputType WindowsApplication -ReferencedAssemblies System.dll, System.Drawing.dll, System.Windows.Forms.dll, System.ServiceProcess.dll, System.IO.Compression.FileSystem.dll
    [IO.File]::WriteAllLines("$simgeDir\profiller.txt", [string[]]($results | ForEach-Object { "$($_.profil)`t$($_.ping)`t$($_.sehir)" }))
    [IO.File]::WriteAllText("$simgeDir\sinir.txt", "$limit`r`n$($results[0].ping)")
    Copy-Item $verFile $simgeDir -Force
    # Without its own path through the VPN it would see every server as broken and keep switching.
    if ((Start-Process $exe -ArgumentList '-test' -Wait -PassThru).ExitCode -ne 0) { throw 'simge VPN''i göremedi' }
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    Register-ScheduledTask $simge -Force -Action (New-ScheduledTaskAction -Execute $exe) `
        -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $me) `
        -Principal (New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Highest) `
        -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 0) | Out-Null
    Start-ScheduledTask $simge
}

"==== $(Get-Date) Kaldir=$Kaldir Guncelle=$Guncelle ====" | Out-File $log -Append -Encoding utf8

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$updates = @()
# Guncelle checks before asking for administrator rights, so an up-to-date package ends here.
if ($Guncelle -or ($admin -and -not $Kaldir -and -not $Eski)) {
    try {
        $cur = Read-Versions
        L 'Yeni sürüm var mı bakılıyor...' Cyan
        $latest = Get-Latest
        $updates = @(Get-Updates $cur $latest)
        foreach ($n in 'wgcf', 'wiresock') { L "    ${n}: paketteki $($cur.$n.surum), en yeni $($latest.$n.surum)" }
        if ($Guncelle -and -not $updates) {
            L 'BİTTİ: Paket zaten güncel.' Green
            [void](Read-Host 'Kapatmak için Enter'); exit
        }
    } catch {
        $updates = @()
        if (-not $Guncelle) { L "Güncelleme kontrol edilemedi, paketteki sürümle devam ediliyor. ($($_.Exception.Message))" Yellow }
        else {
            L "HATA: $($_.Exception.Message)" Red
            L 'BİTTİ: Güncelleme kontrol edilemedi, hiçbir şey değişmedi.' Red
            [void](Read-Host 'Kapatmak için Enter'); exit 1
        }
    }
}

if (-not $admin) {
    $a = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    if ($Kaldir) { $a += ' -Kaldir' }
    if ($Guncelle) { $a += ' -Guncelle' }
    try { Start-Process powershell.exe -Verb RunAs -ArgumentList $a }
    catch { Write-Host 'Yönetici izni verilmedi, hiçbir şey yapılmadı.' -ForegroundColor Red; [void](Read-Host 'Kapatmak için Enter') }
    exit
}

$hadWs = Test-Path $ws
$old = $null
$oldVersions = $null
$added = @()
$changed = $false
$retry = $false
$failed = $false
try {
    if ($Kaldir) {
        L 'Discord VPN kaldırılıyor...' Cyan
        Remove-Simge
        Remove-Dns
        if ($hadWs) { Remove-Svc; Remove-WireSock }
        L 'BİTTİ: Kaldırıldı. Bilgisayarı yeniden başlat.' Green
        return
    }

    L 'Discord VPN kurulumu' Cyan
    Write-Host 'Bu kurulum ücretsiz bir Cloudflare WARP hesabı açar ve WireSock programını kurar.'
    Write-Host 'Devam edersen Cloudflare ve WireSock kullanım şartlarını kabul etmiş olursun.'
    if (-not $Eski -and -not $Otomatik -and (Read-Host 'Devam edilsin mi? (E/H)') -notmatch '^[eEyY]') { L 'Vazgeçildi, hiçbir şey yapılmadı.'; return }
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Bu paket 64 bit Windows içindir.' }
    New-Item -ItemType Directory $work | Out-Null

    $pkg = Read-Versions
    if ($updates) {
        foreach ($n in $updates) {
            $l = $latest.$n
            L "Yeni $n $($l.surum) indiriliyor..."
            $tmp = "$work\$n.exe"
            if ((Run { curl.exe -sSL --fail --max-time 180 -o $tmp $l.url }) -ne 0) { throw "$n indirilemedi." }
            if ((Get-FileHash $tmp -Algorithm SHA256).Hash -ne $l.sha256) { throw "$n doğrulanamadı, kullanılmadı." }
            if ($n -eq 'wiresock') {
                $sig = Get-AuthenticodeSignature $tmp
                if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=The Anti-Cloud Corporation,') { throw 'WireSock imzası beklenen yayımcıya ait değil, kullanılmadı.' }
            }
            $file = "$n-$($l.surum).exe"
            Copy-Item $tmp (Join-Path $PSScriptRoot $file) -Force
            if ($file -ne $pkg.$n.dosya) { $added += $file }
            $pkg.$n = [pscustomobject]@{ surum = $l.surum; dosya = $file; sha256 = $l.sha256 }
        }
        # Old files stay until the new versions have worked.
        $oldVersions = Read-Versions
        Save-Versions $pkg
    }
    foreach ($n in 'wgcf', 'wiresock') {
        $f = Join-Path $PSScriptRoot $pkg.$n.dosya
        if (-not (Test-Path $f)) {
            # The shared package ships no programs: fetch the pinned version from its official address.
            if (-not $pkg.$n.url) { throw "Eksik dosya: $f" }
            L "$n $($pkg.$n.surum) resmî adresinden indiriliyor..."
            $tmp = "$work\$n.exe"
            if ((Run { curl.exe -sSL --fail --max-time 180 -o $tmp $pkg.$n.url }) -ne 0) { throw "$n indirilemedi. İnternetini kontrol et." }
            if ((Get-FileHash $tmp -Algorithm SHA256).Hash -ne $pkg.$n.sha256) { throw "$n doğrulanamadı, kullanılmadı." }
            Copy-Item $tmp $f
        }
        if ((Get-FileHash $f -Algorithm SHA256).Hash -ne $pkg.$n.sha256) { throw "Dosya bozuk ya da değişmiş: $f" }
    }
    $wgcf  = Join-Path $PSScriptRoot $pkg.wgcf.dosya
    $wsExe = Join-Path $PSScriptRoot $pkg.wiresock.dosya

    L '1/4 VPN profili oluşturuluyor...'
    Push-Location $work
    try {
        if ((Run { & $wgcf register --accept-tos }) -ne 0) { throw 'Cloudflare hesabı açılamadı. İnternetini kontrol et.' }
        if ((Run { & $wgcf generate }) -ne 0) { throw 'VPN profili oluşturulamadı.' }
    } finally { Pop-Location }
    $base = [IO.File]::ReadAllText("$work\wgcf-profile.conf") -replace '(?m)^\[Peer\]\s*?$', "[Peer]`r`nAllowedApps = Discord.exe, DiscordSetup.exe, DiscordVPN.exe"
    if ($base -notmatch 'AllowedApps') { throw 'VPN profili beklenen biçimde değil.' }

    # Imported profiles are readable by LocalSystem only, so keep the old one in place and import under a new name.
    if ((Get-CimInstance Win32_Service -Filter "Name='$svc'").PathName -match '-config "([^"]+)"') { $old = $Matches[1] }
    $stamp = Get-Date -Format yyyyMMddHHmmss

    $have = (Get-WireSock).DisplayVersion
    if (-not $hadWs -or -not $have -or [version]$have -lt [version]$pkg.wiresock.surum) {
        L "2/4 WireSock $($pkg.wiresock.surum) kuruluyor..."
        $changed = $true
        Remove-Svc
        $p = Start-Process $wsExe -ArgumentList '/quiet /norestart' -Wait -PassThru
        if ($p.ExitCode -notin 0, 3010 -or -not (Test-Path $ws)) { throw "WireSock kurulamadı (kod $($p.ExitCode))." }
        if ($p.ExitCode -eq 3010) { L 'WireSock yeniden başlatma istiyor; bağlantı olmazsa yeniden başlatıp tekrar dene.' Yellow }
    } else { L "2/4 WireSock $have zaten kurulu." }

    L '3/4 Bağlantı deneniyor...'
    $changed = $true
    # A curl copy named Discord.exe goes through the same per-app rule as the real client.
    $curl = "$work\Discord.exe"
    Copy-Item "$env:SystemRoot\System32\curl.exe" $curl
    Stop-Simge
    # The Discord rules come first, so a server that cannot reach Discord is skipped below.
    Remove-Dns
    foreach ($d in $domains) { Add-DnsClientNrptRule -Namespace $d -NameServers '1.1.1.1', '1.0.0.1' -Comment $tag }
    Clear-DnsClientCache
    # Which city each address leads to depends on the internet provider, so all are measured below.
    $first = '162.159.192.10:2408', '162.159.192.5:4500', '162.159.195.5:2408', '162.159.195.10:4500', '162.159.192.10:500', '162.159.192.5:1701', 'engage.cloudflareclient.com:4500', '188.114.98.5:500'
    # Other address ranges and ports, for providers that block or slow down the usual ones.
    $extra = '188.114.96.10:2408', '188.114.97.10:1701', '188.114.99.10:4500', '162.159.192.100:854', '162.159.195.100:880', '188.114.96.100:8854', '188.114.98.100:854', 'engage.cloudflareclient.com:2408'
    $servers = @($first) + $extra
    # All servers are imported now, because the icon switches between them later.
    $profiles = foreach ($i in 1..$servers.Count) {
        $name = "discord-warp-$stamp-$i.conf"
        $tmp = "$work\$name"
        [IO.File]::WriteAllText($tmp, ($base -replace '(?m)^Endpoint[ \t]*=[^\r\n]*', "Endpoint = $($servers[$i - 1])"), (New-Object Text.UTF8Encoding($false)))
        if ((Run { & $ws import $tmp }) -ne 0) { throw 'VPN profili eklenemedi.' }
        Remove-Item $tmp -Force
        "$name.dpapi"
    }
    L '    Sunucular ölçülüyor, bir iki dakika sürebilir...'
    # Cloudflare names its cities by airport; others are shown by that code.
    $cities = @{ IST = 'İstanbul'; AMS = 'Amsterdam'; FRA = 'Frankfurt'; SOF = 'Sofya'; OTP = 'Bükreş'; ATH = 'Atina'; VIE = 'Viyana'; BUD = 'Budapeşte'; WAW = 'Varşova'; MXP = 'Milano'; CDG = 'Paris'; LHR = 'Londra' }
    $good = 0
    $results = foreach ($n in 1..$servers.Count) {
        if ($n -gt $first.Count) {
            if ($good -ge 4) { break }
            if ($n -eq $first.Count + 1) { L '    Yeterince iyi sunucu çıkmadı, başka adresler de deneniyor...' }
        }
        $up = $false
        $ping = 9999
        $city = 'Sunucu'
        Remove-Svc
        Install-Svc $profiles[$n - 1]
        foreach ($i in 1..3) {
            Start-Sleep 3
            $t = (& $curl -s --max-time 6 https://www.cloudflare.com/cdn-cgi/trace) -join ' '
            if ($t -match 'warp=(on|plus)') { $up = (& $curl -s -o NUL --max-time 8 -w '%{http_code}' https://discord.com/) -ne '000' }
            if ($up) { break }
        }
        if ($up) {
            if ($t -match 'colo=(\w+)') { $city = $cities[$Matches[1]]; if (-not $city) { $city = $Matches[1] } }
            $ms = foreach ($i in 1..5) {
                $v = (& $curl -s -o NUL --max-time 5 -w '%{time_namelookup} %{time_connect}' https://www.cloudflare.com/cdn-cgi/trace) -split ' '
                if ([double]$v[1] -gt 0) { [int](([double]$v[1] - [double]$v[0]) * 1000) }
            }
            if ($ms) { $ping = @($ms | Sort-Object)[[int][Math]::Floor(@($ms).Count / 2)] }
        }
        L $(if ($ping -lt 9999) { "    Sunucu ${n}: $ping ms ($city)" } else { "    Sunucu ${n}: çalışmadı" })
        if ($ping -le 70) { $good++ }
        [pscustomobject]@{ sira = $n; ping = $ping; sehir = $city; profil = $profiles[$n - 1] }
    }
    # Servers that failed stay at the end of the list: they may work another day.
    $results = @($results | Sort-Object ping, sira)
    $best = $results[0]
    # The icon changes server above this ping. Someone whose best is 80 ms must not be switched all the time.
    $limit = [Math]::Max(70, $best.ping + 60)
    if ($best.ping -lt 9999) {
        Remove-Svc
        Install-Svc $best.profil
        $up = $false
        foreach ($i in 1..3) {
            Start-Sleep 3
            if (((& $curl -s --max-time 6 https://www.cloudflare.com/cdn-cgi/trace) -join ' ') -match 'warp=(on|plus)') { $up = $true; break }
        }
        if ($up) { L "    En hızlısı seçildi: sunucu $($best.sira), $($best.ping) ms." }
    }
    if (-not $up) { throw 'VPN üzerinden Discord''a ulaşılamadı. İnternet sağlayıcın engelliyor olabilir.' }

    L '4/4 Discord adresleri deneniyor...'
    foreach ($h in 'updates.discord.com', 'discord.com', 'gateway.discord.gg') {
        $code = & $curl -s -o NUL --max-time 10 -w '%{http_code}' "https://$h/"
        if ($code -eq '000') { throw "$h adresine ulaşılamadı." }
    }

    try { Install-Simge $results $limit; L 'Saatin yanına durum simgesi eklendi.' }
    catch {
        L "Durum simgesi eklenemedi, VPN onsuz da çalışır. ($($_.Exception.Message))" Yellow
        if (Test-Path "$work\simge") { Stop-Simge; Copy-Item "$work\simge\*" $simgeDir -Recurse -Force; Start-ScheduledTask $simge -EA SilentlyContinue; L 'Önceki simge geri konuldu.' Yellow }
        else { Remove-Simge }
    }

    if ($oldVersions) {
        foreach ($n in $updates) {
            if ($oldVersions.$n.dosya -ne $pkg.$n.dosya) { Remove-Item (Join-Path $PSScriptRoot $oldVersions.$n.dosya) -Force -EA SilentlyContinue }
        }
        $oldVersions = $null
        L "Paket güncellendi: $($updates -join ', ')"
    }

    if (-not (Test-Path "$env:LOCALAPPDATA\Discord\Update.exe")) {
        # Discord updates itself after setup, so the packaged installer may be old.
        $setup = Join-Path $PSScriptRoot 'DiscordSetup.exe'
        if (-not (Test-Path $setup)) {
            L 'Discord indiriliyor...'
            $setup = "$env:PUBLIC\Downloads\DiscordSetup.exe"
            [void](Run { & $curl -sL --max-time 300 -o $setup 'https://discord.com/api/download?platform=win' })
        }
        $sig = if (Test-Path $setup) { Get-AuthenticodeSignature $setup }
        if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match '^CN="?Discord Inc') {
            # explorer starts it without administrator rights
            Start-Process explorer.exe -ArgumentList "`"$setup`""
            L 'Discord kurulumu açıldı.'
        } else { L 'Discord kurulum dosyası yok ya da doğrulanamadı. VPN hazır; Discord''u kendin kur.' Yellow }
    }
    L 'BİTTİ: Discord VPN çalışıyor. Discord açıksa tamamen kapatıp yeniden aç.' Green
} catch {
    $failed = $true
    L "HATA: $($_.Exception.Message)" Red
    if ($oldVersions) { Save-Versions $oldVersions; L 'Paket eski sürümüne döndürüldü.' }
    foreach ($f in $added) { Remove-Item (Join-Path $PSScriptRoot $f) -Force -EA SilentlyContinue }
    if ($changed) {
        L 'Yapılanlar geri alınıyor...'
        try {
            if ($old) {
                # An earlier working setup existed: put it back instead of removing WireSock.
                Remove-Svc
                Install-Svc $old
                Start-ScheduledTask $simge -EA SilentlyContinue
                L 'Önceki VPN ayarı geri yüklendi.'
            } else {
                Remove-Simge
                Remove-Dns
                Remove-Svc
                if (-not $hadWs) { Remove-WireSock }
            }
        } catch { L "Geri alma tamamlanamadı: $($_.Exception.Message)" Red }
    }
    $retry = $updates -and -not $Guncelle
    if (-not $retry) { L 'BİTTİ: İşlem olmadı.' Red }
} finally {
    if (Test-Path $work) { Remove-Item $work -Recurse -Force -EA SilentlyContinue }
    if (-not $retry) {
        Write-Host "Kayıt: $log"
        if ($Otomatik) {
            # The icon closed itself for the update. After a failure the old one has to come back.
            if (-not (Get-Process DiscordVPN -EA SilentlyContinue)) { Start-ScheduledTask $simge -EA SilentlyContinue }
            if ($PSScriptRoot -like "$updateDir\*") { Remove-Item $updateDir -Recurse -Force -EA SilentlyContinue }
        }
        if ($Otomatik -and -not $failed) { Start-Sleep 5 } else { [void](Read-Host 'Kapatmak için Enter') }
    }
}
if ($retry) {
    L 'Yeni sürüm olmadı, paketteki eski sürümle deneniyor...' Yellow
    & $PSCommandPath -Eski -Otomatik:$Otomatik
}
