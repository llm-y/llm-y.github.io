# Model lokal untuk llmy: llama.cpp + Qwen abliterated di GPU NVIDIA (mis. RTX 5060 Ti 16 GB). Tanpa API: percakapan tidak keluar komputer.
#   irm https://ll.my.id/lokal.ps1 | iex
# $env:LLMY_LOKAL_MODEL = '9b'|'27b'|'35b'      model (bawaan: tanya; tanpa terminal pilih otomatis menurut VRAM)
# $env:LLMY_LOKAL_BUILD = 'cuda'|'vulkan'|'cpu' build llama.cpp (bawaan: cuda bila driver mendukung, selain itu vulkan)
# $env:LLMY_LOKAL_TAG = 'b13368'                versi llama.cpp (bawaan: rilis stabil terbaru)
# $env:LLMY_LOKAL_DIR                           folder (bawaan: %LOCALAPPDATA%\llmy-lokal)
# $env:LLMY_LOKAL_PORT = '9931'                 port server di 127.0.0.1
# $env:LLMY_LOKAL_LLMY = 'yes'|'no'             pasang llmy bila belum ada (bawaan: tanya)
# $env:LLMY_LOKAL_DEFAULT = 'no'                jangan jadikan profil "lokal" bawaan llmy
# $env:LLMY_LOKAL_START = 'yes'|'no'            jalankan server sesudah dipasang (bawaan: tanya)
# Model GGUF lain: $env:LLMY_LOKAL_GGUF = <url>; $env:LLMY_LOKAL_SHA256 = <sha256>; $env:LLMY_LOKAL_CTX = 32768
#   $env:LLMY_LOKAL_TEMPLATE = <berkas.jinja>: template chat yang sudah Anda tinjau, menggantikan template di dalam GGUF
#   (--chat-template-file). Template GGUF pihak ketiga bisa disisipi instruksi tersembunyi (panduan: Keamanan Berkas Model).
# Template chat tiga model bawaan diperiksa 2026-12-22: 9B dan 35B identik dengan template resmi Qwen, 27B = resmi + perbaikan
# teknis Unsloth (tanpa URL/instruksi). Berkas dipatok sha256, jadi template yang terunduh sama dengan yang diperiksa.
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    # Tanpa exit: lewat `irm | iex`, exit menutup jendela PowerShell pengguna. Galat -> throw, ditangkap di bawah.
    $tanya = {
        param($q)
        if ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) { return (Read-Host $q) }
        return ''
    }
    $sha = { param($f) (Get-FileHash -Algorithm SHA256 $f).Hash.ToLower() }
    # Unduh dengan lanjutan (curl.exe -C -, ada sejak Windows 10 1803) ke .part, cek sha256, baru dipindah.
    $unduh = {
        param($url, $out, $want)
        if ((Test-Path $out) -and ((& $sha $out) -eq $want)) { Write-Host "  sudah ada: $(Split-Path -Leaf $out)"; return }
        Write-Host "  unduh $(Split-Path -Leaf $out)"
        $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
        if ($curl) {
            & $curl.Source -fL --retry 3 --retry-delay 2 -C - --progress-bar -o "$out.part" $url
            if ($LASTEXITCODE -ne 0) { throw "unduhan gagal: $url (jalankan lagi untuk melanjutkan)" }
        } else {
            Invoke-WebRequest -UseBasicParsing $url -OutFile "$out.part"
        }
        $got = & $sha "$out.part"
        if ($got -ne $want) {
            Remove-Item -Force "$out.part"
            throw "checksum $(Split-Path -Leaf $out) tidak cocok (dapat $got, harus $want); berkas dihapus"
        }
        Move-Item -Force "$out.part" $out
    }
    try {
        if (-not [Environment]::Is64BitOperatingSystem) { throw 'butuh Windows 64-bit' }
        $dir = if ($env:LLMY_LOKAL_DIR) { $env:LLMY_LOKAL_DIR } else { Join-Path $env:LOCALAPPDATA 'llmy-lokal' }
        $port = if ($env:LLMY_LOKAL_PORT) { $env:LLMY_LOKAL_PORT } else { '9931' }
        $bin = Join-Path $env:LOCALAPPDATA 'Programs\llmy'
        foreach ($d in "$dir\unduh", "$dir\model", "$dir\llama.cpp", $bin) { New-Item -ItemType Directory -Force $d | Out-Null }

        # GPU: nama, VRAM (MiB), versi CUDA tertinggi yang didukung driver.
        # vram = kartu terbesar; vramtot = jumlah semua kartu (multi-GPU dibagi otomatis oleh llama.cpp).
        $gpu = ''; $vram = 0; $vramtot = 0; $gpus = 0; $cuda = [version]'0.0'
        $smi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
        if ($smi) {
            $gpu = (& $smi.Source --query-gpu=name --format=csv,noheader | Select-Object -First 1)
            $mem = @(& $smi.Source --query-gpu=memory.total --format=csv,noheader,nounits) | ForEach-Object { [int]($_ -replace '\D', '') } | Where-Object { $_ -gt 0 }
            $gpus = $mem.Count
            if ($gpus) { $vram = ($mem | Measure-Object -Maximum).Maximum; $vramtot = ($mem | Measure-Object -Sum).Sum }
            $m = (& $smi.Source | Out-String) | Select-String 'CUDA Version:\s*([0-9.]+)'
            if ($m) { $cuda = [version]$m.Matches[0].Groups[1].Value }
            Write-Host "GPU: $gpu (x$gpus), VRAM total $vramtot MiB, driver mendukung CUDA $cuda"
        } else {
            Write-Host 'nvidia-smi tidak ada: driver NVIDIA belum terpasang (atau bukan GPU NVIDIA).'
        }
        $build = $env:LLMY_LOKAL_BUILD
        if (-not $build) {
            if ($cuda -ge [version]'13.5') { $build = 'cuda' }
            elseif ($cuda -ge [version]'12.4' -and $gpu -notmatch 'RTX 50|RTX PRO|Blackwell') { $build = 'cuda12' }
            else {
                $build = 'vulkan'
                Write-Host 'Driver NVIDIA belum mendukung CUDA 13.5 (RTX 50xx): memakai build Vulkan.'
                Write-Host 'Perbarui driver (GeForce/NVIDIA App) lalu jalankan skrip ini lagi untuk build CUDA (lebih cepat).'
            }
        }
        $asset = switch ($build) {
            'cuda' { 'win-cuda-13.5-x64' } 'cuda12' { 'win-cuda-12.4-x64' } 'vulkan' { 'win-vulkan-x64' } 'cpu' { 'win-cpu-x64' }
            default { throw 'LLMY_LOKAL_BUILD harus cuda, vulkan, atau cpu' }
        }

        # Versi llama.cpp: rilis stabil terbaru menunjuk build bNNNNN lewat nightly-tag.txt (tanpa API).
        $tag = $env:LLMY_LOKAL_TAG
        if (-not $tag) {
            # Aset rilis = application/octet-stream: Content berupa byte[] di PowerShell 5.1.
            $c = (Invoke-WebRequest -UseBasicParsing 'https://github.com/ggml-org/llama.cpp/releases/latest/download/nightly-tag.txt').Content
            if ($c -is [byte[]]) { $c = [Text.Encoding]::ASCII.GetString($c) }
            $tag = "$c".Trim()
        }
        if ($tag -notmatch '^b\d+$') { throw "versi llama.cpp tidak dikenal: $tag" }
        # Build di bawah b8146 punya celah parser GGUF (CVE-2026-27940, heap overflow dari berkas model yang dirusak).
        if ([int]$tag.Substring(1) -lt 8146) { throw "llama.cpp $tag terlalu lama (di bawah b8146 ada celah keamanan parser GGUF); pakai rilis terbaru" }
        Write-Host "llama.cpp $tag ($build)"
        # Checksum resmi GitHub (digest per aset). Halaman aset rilis dulu: API tanpa token dibatasi 60 permintaan/jam per IP dan
        # habis di jaringan bersama (kampus, kantor, runner CI). API hanya cadangan bila halaman berubah bentuk.
        $html = ''
        try { $html = (Invoke-WebRequest -UseBasicParsing "https://github.com/ggml-org/llama.cpp/releases/expanded_assets/$tag").Content } catch {}
        $rel = @{ v = $null }
        $digest = {
            param($f)
            $m = [regex]::Match("$html", 'sha256:([0-9a-f]{64})" aria-label="Copy to clipboard digest for ' + [regex]::Escape($f) + '"')
            if ($m.Success) { return $m.Groups[1].Value }
            if (-not $rel.v) {
                try { $rel.v = Invoke-RestMethod "https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/$tag" }
                catch { throw "checksum $f tidak terbaca dari halaman rilis, dan API GitHub menolak (batas 60/jam per IP). Coba lagi nanti." }
            }
            $a = $rel.v.assets | Where-Object { $_.name -eq $f } | Select-Object -First 1
            if (-not $a -or -not $a.digest) { throw "berkas $f tidak ada di rilis $tag" }
            $a.digest -replace '^sha256:', ''
        }
        $url = "https://github.com/ggml-org/llama.cpp/releases/download/$tag"
        $llama = Join-Path $dir "llama.cpp\$tag-$build"
        if (-not (Test-Path "$llama\llama-server.exe")) {
            $files = @("llama-$tag-bin-$asset.zip")
            if ($build -like 'cuda*') { $files += "cudart-llama-bin-$asset.zip" }
            if (Test-Path "$llama.tmp") { Remove-Item -Recurse -Force "$llama.tmp" }
            foreach ($f in $files) {
                & $unduh "$url/$f" "$dir\unduh\$f" (& $digest $f)
                New-Item -ItemType Directory -Force "$llama.tmp" | Out-Null
                # tar.exe (bsdtar, Windows 10 1803+) jauh lebih cepat dari Expand-Archive untuk zip ratusan MB.
                $tar = Get-Command tar.exe -ErrorAction SilentlyContinue
                if ($tar) { & $tar.Source -xf "$dir\unduh\$f" -C "$llama.tmp"; if ($LASTEXITCODE -ne 0) { throw "gagal mengekstrak $f" } }
                else { Expand-Archive -Force "$dir\unduh\$f" "$llama.tmp" }
            }
            if (Test-Path $llama) { Remove-Item -Recurse -Force $llama }
            Move-Item "$llama.tmp" $llama
            Remove-Item -Force "$dir\unduh\*.zip"
        }
        # PowerShell 5.1: stderr program lewat 2>&1 jadi galat yang menghentikan skrip bila ErrorActionPreference = Stop.
        $ErrorActionPreference = 'Continue'
        $v = & "$llama\llama-server.exe" --version 2>&1 | Out-String
        $ErrorActionPreference = 'Stop'
        if ($LASTEXITCODE -ne 0) { Write-Host $v; throw 'llama-server tidak bisa dijalankan (Visual C++ Redistributable 2015-2022 x64 mungkin belum terpasang)' }
        Set-Content -Encoding ASCII "$dir\llama.cpp\aktif.txt" $llama

        # Model. Commit Hugging Face dipatok: berkas dan checksum tidak berubah diam-diam.
        $extra = ''
        $tmpl = $false
        if ($env:LLMY_LOKAL_GGUF) {
            if (-not $env:LLMY_LOKAL_SHA256) { throw 'LLMY_LOKAL_GGUF butuh LLMY_LOKAL_SHA256' }
            $murl = $env:LLMY_LOKAL_GGUF; $want = $env:LLMY_LOKAL_SHA256.ToLower()
            $ctx = if ($env:LLMY_LOKAL_CTX) { $env:LLMY_LOKAL_CTX } else { '32768' }
            if ($env:LLMY_LOKAL_TEMPLATE) {
                if (-not (Test-Path -LiteralPath $env:LLMY_LOKAL_TEMPLATE)) { throw "LLMY_LOKAL_TEMPLATE tidak ditemukan: $env:LLMY_LOKAL_TEMPLATE" }
                $tmpl = $true
            } else {
                Write-Host 'Peringatan: template chat di dalam model ini belum diperiksa. Template GGUF pihak ketiga bisa disisipi'
                Write-Host '  instruksi tersembunyi. Tinjau dulu, lalu pasang ulang dengan LLMY_LOKAL_TEMPLATE=<berkas.jinja>.'
            }
        } else {
            $pilih = $env:LLMY_LOKAL_MODEL
            $rek = if ($vramtot -ge 30000) { '35b' } elseif ($vramtot -ge 15000) { '27b' } else { '9b' }
            if (-not $pilih) {
                Write-Host ''
                Write-Host "Pilih model Qwen abliterated (VRAM total: $vramtot MiB, $gpus GPU):"
                Write-Host '  1) Qwen3.5 9B    Q6_K       7,4 GB  cepat, context 64K, VRAM >= 10 GB'
                Write-Host '  2) Qwen3.8 27B   UD-Q3_K_XL 13,3 GB lebih pintar, context 32K, VRAM >= 16 GB (1x 5060 Ti)'
                Write-Host '  3) Qwen4-35B-A3B Q2_K      25,6 GB paling pintar, context 32K, VRAM >= 28 GB (2x 5060 Ti)'
                Write-Host "  Rekomendasi untuk komputer ini: $rek"
                $pilih = switch (& $tanya "Pilihan [1/2/3, Enter=$rek]") { '1' { '9b' } '2' { '27b' } '3' { '35b' } default { $rek } }
            }
            if (-not $pilih) { $pilih = $rek }
            switch ($pilih) {
                '9b' {
                    $murl = 'https://huggingface.co/mradermacher/Huihui-Qwen3.5-9B-abliterated-GGUF/resolve/419ca34f424adbd9276c09e0271cb6b718e8da1d/Huihui-Qwen3.5-9B-abliterated.Q6_K.gguf'
                    $want = 'c57ef5dc56ead87f054e808c14e4edbd4be60b3a32717cc38ea54e90dc296d2c'
                    $ctx = if ($env:LLMY_LOKAL_CTX) { $env:LLMY_LOKAL_CTX } else { '65536' }
                }
                '27b' {
                    $murl = 'https://huggingface.co/huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF/resolve/c4b90228246aef7ecc6cb2be9d80575a911a0f3a/Huihui-Qwen3.8-27B-abliterated-UD-Q3_K_XL.gguf'
                    $want = 'c6e144d78595c4656946187c2cee42f9062b3b4fa9874bc1be3e9263396253da'
                    $ctx = if ($env:LLMY_LOKAL_CTX) { $env:LLMY_LOKAL_CTX } else { '32768' }
                    $extra = '-ctk q8_0 -ctv q8_0'
                    if ($vram -lt 15000) { Write-Host "Peringatan: VRAM $vram MiB < 16 GB; sebagian model akan di RAM (lambat)." }
                }
                '35b' {
                    # Qwen4-35B-A3B abliterated (mradermacher, file tunggal). Q2_K 25,6 GB: muat 2x 16 GB; llama.cpp membagi antar-GPU otomatis.
                    $murl = 'https://huggingface.co/mradermacher/Qwen4-35B-A3B-abliterated-GGUF/resolve/44a5f2b18d57fc653e0791f32d20f55e65e94535/Qwen4-35B-A3B-abliterated.Q2_K.gguf'
                    $want = 'bd4828b7b1372a4cb542e50a27d331a933f736f583c3b00edf634c63cbd0d82a'
                    $ctx = if ($env:LLMY_LOKAL_CTX) { $env:LLMY_LOKAL_CTX } else { '32768' }
                    $extra = '-ctk q8_0 -ctv q8_0'
                    if ($vramtot -lt 24000) { Write-Host "Peringatan: VRAM total $vramtot MiB < 24 GB; model 25,6 GB akan banyak di RAM (sangat lambat) atau gagal muat. Disarankan 2x 16 GB." }
                }
                default { throw 'LLMY_LOKAL_MODEL harus 9b, 27b, atau 35b' }
            }
        }
        $file = Split-Path -Leaf ($murl -replace '\?.*$', '')
        Write-Host "Model: $file"
        & $unduh $murl "$dir\model\$file" $want
        # Template yang ditinjau: satu argumen utuh (path bisa berspasi), tidak lewat $extra yang dipecah per spasi.
        $tmplArg = ''
        if ($tmpl) {
            Copy-Item -LiteralPath $env:LLMY_LOKAL_TEMPLATE "$dir\model\$file.jinja" -Force
            $tmplArg = " + @('--chat-template-file', `"`$Dir\model\$file.jinja`")"
            Write-Host "Template chat: dari $env:LLMY_LOKAL_TEMPLATE (menggantikan template di dalam GGUF)"
        }

        # Peluncur: qwen-lokal start|stop|status|log|jalan. Server hanya di 127.0.0.1.
        $dirq = $dir -replace "'", "''"
        $ps1 = @"
# Server model lokal untuk llmy (dibuat oleh https://ll.my.id/lokal.ps1). Ubah CTX/PORT di sini bila perlu.
param([string]`$cmd = 'status', [int]`$n = 40)
`$Dir = '$dirq'
`$Port = $port
`$Ctx = $ctx
`$Server = Join-Path (Get-Content "`$Dir\llama.cpp\aktif.txt" | Select-Object -First 1) 'llama-server.exe'
`$SrvArgs = @('-m', "`$Dir\model\$file", '--alias', 'qwen-abliterated', '--host', '127.0.0.1', '--port', "`$Port", '-c', "`$Ctx", '-fa', 'on') + @('$($extra -split ' ' -join "','")' | Where-Object { `$_ })$tmplArg
# Start-Process (PowerShell 5.1) tidak memberi kutip: path berspasi (nama pengguna) dikutip sendiri.
`$ArgLine = (`$SrvArgs | ForEach-Object { if (`$_ -match '\s') { '"' + `$_ + '"' } else { `$_ } }) -join ' '
`$PidFile = "`$Dir\server.pid"
function Hidup { (Test-Path `$PidFile) -and (Get-Process -Id (Get-Content `$PidFile) -ErrorAction SilentlyContinue) }
switch (`$cmd) {
    'start' {
        if (Hidup) { Write-Host "sudah jalan: http://127.0.0.1:`$Port"; return }
        `$p = Start-Process -FilePath `$Server -ArgumentList `$ArgLine -WindowStyle Hidden -PassThru -RedirectStandardError "`$Dir\server.log" -RedirectStandardOutput "`$Dir\server.out"
        Set-Content `$PidFile `$p.Id
        Write-Host -NoNewline 'memuat model'
        for (`$i = 0; `$i -lt 300; `$i++) {
            try { if ((Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:`$Port/health" -TimeoutSec 2).Content -match 'ok') { Write-Host ''; Write-Host "siap: http://127.0.0.1:`$Port (llmy: profil lokal)"; return } } catch {}
            if (-not (Hidup)) { Write-Host ''; Write-Host 'server berhenti; lihat: qwen-lokal log'; return }
            Write-Host -NoNewline '.'; Start-Sleep 1
        }
        Write-Host ''; Write-Host 'belum siap sesudah 300 dtk; lihat: qwen-lokal log'
    }
    'stop' { if (Hidup) { Stop-Process -Id (Get-Content `$PidFile); Remove-Item `$PidFile; Write-Host 'berhenti' } else { Write-Host 'tidak jalan' } }
    'status' { if (Hidup) { Write-Host "jalan: http://127.0.0.1:`$Port" } else { Write-Host 'tidak jalan (qwen-lokal start)' } }
    'log' { Get-Content -Tail `$n "`$Dir\server.log" }
    'jalan' { & `$Server @SrvArgs }
    default { Write-Host 'pakai: qwen-lokal start|stop|status|log|jalan' }
}
"@
        Set-Content -Encoding UTF8 "$dir\qwen-lokal.ps1" $ps1
        Set-Content -Encoding ASCII "$bin\qwen-lokal.cmd" "@powershell -NoProfile -ExecutionPolicy Bypass -File `"$dir\qwen-lokal.ps1`" %*"
        Write-Host "Peluncur: $bin\qwen-lokal.cmd (start, stop, status, log)"

        # llmy dan profilnya.
        $llmy = (Get-Command llmy.exe -ErrorAction SilentlyContinue).Source
        if (-not $llmy -and (Test-Path "$bin\llmy.exe")) { $llmy = "$bin\llmy.exe" }
        if (-not $llmy) {
            $j = if ($env:LLMY_LOKAL_LLMY) { $env:LLMY_LOKAL_LLMY } else { & $tanya 'llmy belum terpasang. Pasang sekarang? [Y/n]' }
            if ($j -notmatch '^(n|no)$') {
                Invoke-RestMethod https://ll.my.id/install.ps1 | Invoke-Expression
                if (Test-Path "$bin\llmy.exe") { $llmy = "$bin\llmy.exe" }
            }
        }
        $def = $env:LLMY_LOKAL_DEFAULT -ne 'no'
        if ($llmy) {
            $a = @('api', 'set', 'lokal', '--protocol', 'openai', '--url', "http://127.0.0.1:$port/v1", '--no-key', '--model', 'qwen-abliterated')
            if ($def) { $a += '--default' }
            & $llmy @a
        }
        # Folder peluncur di PATH pengguna (sama dengan folder llmy dari install.ps1).
        $path = [Environment]::GetEnvironmentVariable('Path', 'User')
        if (($path -split ';') -notcontains $bin) {
            [Environment]::SetEnvironmentVariable('Path', ($(if ($path) { "$path;" } else { '' }) + $bin), 'User')
        }
        if (($env:Path -split ';') -notcontains $bin) { $env:Path += ";$bin" }

        $j = if ($env:LLMY_LOKAL_START) { $env:LLMY_LOKAL_START } else { & $tanya 'Jalankan server model sekarang? [Y/n]' }
        if ($j -notmatch '^(n|no)$') { & "$bin\qwen-lokal.cmd" start }

        Write-Host ''
        Write-Host 'Selesai. Pakai (buka PowerShell/Terminal baru bila perintah belum dikenal):'
        Write-Host '  qwen-lokal start      nyalakan server model (sekali tiap komputer menyala)'
        if ($def) { Write-Host '  llmy                  profil "lokal" sudah jadi bawaan' } else { Write-Host '  llmy api use lokal    jadikan model lokal bawaan llmy' }
        Write-Host '  qwen-lokal stop       matikan server (melepas VRAM)'
    } catch {
        Write-Host "lokal: $($_.Exception.Message)" -ForegroundColor Red
    }
}
