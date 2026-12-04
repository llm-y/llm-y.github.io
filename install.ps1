# Pasang llmy dari GitHub Release: https://ll.my.id
#   irm https://ll.my.id/install.ps1 | iex
# $env:LLMY_VERSION = 'v0.1.0'  versi tertentu (bawaan: terbaru)
# $env:LLMY_GIT = 'yes'|'no'      pasang Git for Windows bila belum ada, tanpa bertanya (bawaan: tanya)
# $env:LLMY_SEARXNG = 'yes'|'no'  pasang pencarian web SearXNG, tanpa bertanya (bawaan: tanya)
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    $repo = 'https://github.com/llm-y/agent/releases'
    # Windows ARM menjalankan binary x64 lewat emulasi.
    $file = 'llmy-x86_64-pc-windows-msvc.zip'
    if ($env:LLMY_VERSION) {
        $url = "$repo/download/v$($env:LLMY_VERSION.TrimStart('v'))"
    } else {
        $url = "$repo/latest/download"
    }
    $dir = Join-Path $env:LOCALAPPDATA 'Programs\llmy'
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())
    New-Item -ItemType Directory $tmp | Out-Null
    try {
        Write-Host "Mengunduh $file"
        Invoke-WebRequest -UseBasicParsing "$url/$file" -OutFile "$tmp\$file"
        Invoke-WebRequest -UseBasicParsing "$url/SHA256SUMS" -OutFile "$tmp\SHA256SUMS"
        $line = Get-Content "$tmp\SHA256SUMS" | Where-Object { $_.EndsWith(" $file") }
        if (-not $line) { throw "checksum untuk $file tidak ada" }
        $want = ($line -split '\s+')[0]
        $got = (Get-FileHash "$tmp\$file" -Algorithm SHA256).Hash
        if ($got -ne $want) { throw 'checksum tidak cocok; instalasi dibatalkan' }
        Expand-Archive "$tmp\$file" "$tmp\isi"
        New-Item -ItemType Directory -Force $dir | Out-Null
        Copy-Item -Force "$tmp\isi\llmy.exe" "$dir\llmy.exe"
    } finally {
        Remove-Item -Recurse -Force $tmp
    }
    $path = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($path -split ';') -notcontains $dir) {
        [Environment]::SetEnvironmentVariable('Path', "$path;$dir".TrimStart(';'), 'User')
        Write-Host 'PATH diperbarui; buka terminal baru.'
    }
    $env:Path += ";$dir"
    Write-Host "Terpasang: $(& "$dir\llmy.exe" --version) di $dir"
    # Ya/tidak; bawaan ya. Tanpa terminal interaktif (CI, input dialihkan): tidak.
    $tanya = {
        param($q)
        if ($env:CI -or [Console]::IsInputRedirected -or ([Environment]::GetCommandLineArgs() -contains '-NonInteractive')) { return $false }
        $j = Read-Host "$q [Y/n]"
        return -not ($j -match '^[nN]')
    }
    $mau = {
        param($var, $q)
        $v = [Environment]::GetEnvironmentVariable($var)
        if ($v -eq 'no') { return $false }
        if ($v -eq 'yes') { return $true }
        return (& $tanya $q)
    }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        $saran = 'Pasang nanti: winget install --id Git.Git -e, atau https://git-scm.com/download/win'
        if (& $mau 'LLMY_GIT' 'llmy membutuhkan Git for Windows untuk tool bash (snapshot dan undo llmy jalan tanpa git). Pasang sekarang lewat winget?') {
            if (Get-Command winget -ErrorAction SilentlyContinue) {
                winget install --id Git.Git -e --source winget --accept-package-agreements --accept-source-agreements
                $env:Path += ';' + (Join-Path $env:ProgramFiles 'Git\cmd')
                if (Get-Command git -ErrorAction SilentlyContinue) { Write-Host "Terpasang: $(git --version). Buka terminal baru agar PATH terbaca." }
                else { Write-Host "Git belum terbaca. Buka terminal baru; bila belum ada: $saran" }
            } else { Write-Host "winget tidak ada. $saran" }
        } else { Write-Host "Git dilewati. $saran" }
    }
    $status = (& "$dir\llmy.exe" searxng status) -join ' '
    if ($status -notmatch 'SearXNG (jalan|terpasang)') {
        $nanti = 'Nanti: ketik /searxng di llmy, atau jalankan llmy searxng install'
        if (& $mau 'LLMY_SEARXNG' 'Pasang pencarian web SearXNG untuk llmy (gratis, tanpa kunci, tanpa admin, sekitar 180 MB)?') {
            & "$dir\llmy.exe" searxng install
            if ($LASTEXITCODE -ne 0) { Write-Host "SearXNG gagal dipasang. $nanti" }
        } elseif (-not $env:LLMY_SEARXNG) { Write-Host "SearXNG dilewati. $nanti" }
    }
    if (-not (Get-Command ollama -ErrorAction SilentlyContinue)) {
        Write-Host 'Model: Ollama lokal tidak wajib. Jalankan llmy, atau llmy setup, lalu pilih API gratis (Groq, OpenRouter, Gemini, ...)'
        Write-Host '       atau Server sendiri (Ollama di komputer lain/domain, Ollama Cloud, vLLM, LM Studio).'
        Write-Host '       Ollama lokal: https://ollama.com/download, lalu: ollama pull qwen3.5:9b'
    }
}
