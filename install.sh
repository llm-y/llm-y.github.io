#!/bin/sh
# Pasang llmy dari GitHub Release: https://ll.my.id
#   curl -fsSL https://ll.my.id/install.sh | sh
# LLMY_VERSION=v0.1.0   versi tertentu (bawaan: terbaru)
# LLMY_DIR=$HOME/bin    folder tujuan  (bawaan: ~/.local/bin)
# LLMY_GIT=yes|no       pasang git bila belum ada, tanpa bertanya (bawaan: tanya)
# LLMY_SEARXNG=yes|no   pasang pencarian web SearXNG, tanpa bertanya (bawaan: tanya)
# LLMY_LIBC=gnu|musl    paksa versi Linux (bawaan: glibc bila ada; musl statis untuk Alpine)
# LLMY_PATH=no          jangan tambahkan folder llmy ke file profil shell (.zshrc, .bashrc, ...)
set -eu

# Sistem memakai glibc (bukan musl seperti Alpine).
glibc() {
    [ -n "${LLMY_LIBC:-}" ] && { [ "$LLMY_LIBC" = gnu ]; return; }
    getconf GNU_LIBC_VERSION > /dev/null 2>&1 && return 0
    ldd --version 2>&1 | grep -qiE 'glibc|gnu libc'
}

main() {
    repo=https://github.com/llm-y/agent/releases
    dir=${LLMY_DIR:-$HOME/.local/bin}

    case $(uname -s) in
        # glibc: versi yang bisa memuat pustaka (PDFium); musl statis untuk Alpine dan sejenisnya.
        Linux) if glibc; then os=unknown-linux-gnu; else os=unknown-linux-musl; fi ;;
        Darwin) os=apple-darwin ;;
        *) gagal "sistem $(uname -s) belum didukung" ;;
    esac
    case $(uname -m) in
        x86_64 | amd64) arch=x86_64 ;;
        aarch64 | arm64) arch=aarch64 ;;
        *) gagal "arsitektur $(uname -m) belum didukung" ;;
    esac
    file=llmy-$arch-$os.tar.gz
    if [ -n "${LLMY_VERSION:-}" ]; then
        url=$repo/download/v${LLMY_VERSION#v}
    else
        url=$repo/latest/download
    fi

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    echo "Mengunduh $file"
    rc=0
    coba_unduh "$url/$file" "$tmp/$file" 2> "$tmp/galat" || rc=$?
    # Rilis lama belum punya versi glibc (server menjawab 404; jaringan putus bukan alasan pindah ke musl).
    if [ "$rc" != 0 ] && [ "$os" = unknown-linux-gnu ] && galat_http "$rc"; then
        file=llmy-$arch-unknown-linux-musl.tar.gz
        echo "Mengunduh $file"
        rc=0
        coba_unduh "$url/$file" "$tmp/$file" 2> "$tmp/galat" || rc=$?
    fi
    [ "$rc" = 0 ] || gagal_unduh "$url/$file" "$rc"
    rc=0
    coba_unduh "$url/SHA256SUMS" "$tmp/SHA256SUMS" 2> "$tmp/galat" || rc=$?
    [ "$rc" = 0 ] || gagal_unduh "$url/SHA256SUMS" "$rc"
    (
        cd "$tmp"
        grep " $file\$" SHA256SUMS > cek || gagal "checksum untuk $file tidak ada"
        if command -v sha256sum > /dev/null; then
            sha256sum -c cek > /dev/null
        else
            shasum -a 256 -c cek > /dev/null
        fi
    ) || gagal "checksum tidak cocok; instalasi dibatalkan"

    tar -xzf "$tmp/$file" -C "$tmp"
    mkdir -p "$dir"
    # Ganti lewat rename: aman walau versi lama sedang berjalan.
    cp "$tmp/llmy" "$dir/.llmy.baru"
    chmod 755 "$dir/.llmy.baru"
    mv -f "$dir/.llmy.baru" "$dir/llmy"
    echo "Terpasang: $("$dir/llmy" --version) di $dir/llmy"

    pasang_path "$dir"
    pasang_git
    pasang_searxng "$dir/llmy"
    if ! command -v ollama > /dev/null; then
        echo "Model: Ollama lokal tidak wajib. Jalankan llmy, atau llmy setup, lalu pilih API gratis (Groq, OpenRouter, Gemini, ...)"
        echo "       atau Server sendiri (Ollama di komputer lain/domain, Ollama Cloud, vLLM, LM Studio)."
        echo "       Ollama lokal: https://ollama.com/download, lalu: ollama pull qwen3.5:9b"
    fi
}

# Folder llmy ke PATH lewat file profil shell, untuk terminal baru. Terminal tempat `curl | sh` dijalankan tidak bisa
# diubah dari sini. macOS tidak punya ~/.local/bin di PATH; Linux Mint/Ubuntu menambahkannya lewat ~/.profile hanya bila
# folder itu sudah ada saat login (laporan pengguna 2026-12-11). LLMY_PATH=no: tidak menyentuh file profil.
pasang_path() {
    case ":$PATH:" in *":$1:"*) return 0 ;; esac
    sekarang="export PATH=\"$1:\$PATH\""
    if [ "${LLMY_PATH:-yes}" = no ]; then
        echo "Tambahkan ke PATH: $sekarang"
        return 0
    fi
    case ${SHELL:-} in
        */zsh | zsh) rc=${ZDOTDIR:-$HOME}/.zshrc ;;
        # Terminal macOS membuka shell login (membaca .bash_profile, bukan .bashrc).
        */bash | bash) if [ "$(uname -s)" = Darwin ]; then rc=$HOME/.bash_profile; else rc=$HOME/.bashrc; fi ;;
        */fish | fish) rc=${XDG_CONFIG_HOME:-$HOME/.config}/fish/conf.d/llmy.fish ;;
        *) rc=$HOME/.profile ;;
    esac
    if [ "${rc##*.}" = fish ]; then
        baris=$(printf 'contains "%s" $PATH; or set -gx PATH "%s" $PATH' "$1" "$1")
    else
        baris=$(printf 'case ":$PATH:" in *":%s:"*) ;; *) export PATH="%s:$PATH" ;; esac' "$1" "$1")
    fi
    # Dalam daftar ||: kegagalan tidak menghentikan skrip (set -e).
    grep -qsF "$1" "$rc" || { mkdir -p "$(dirname "$rc")" && printf '\n# llmy\n%s\n' "$baris" >> "$rc"; } 2> /dev/null || {
        echo "Tidak bisa menulis $rc. Tambahkan ke PATH: $sekarang"
        return 0
    }
    echo "PATH diatur di $rc (berlaku di terminal baru)."
    echo "Terminal ini: $sekarang"
}

# Ya/tidak dari terminal (stdin berisi skrip saat `curl | sh`); bawaan ya. Tanpa terminal: tidak.
tanya() {
    # Subshell: di dash, redirect gagal pada builtin khusus (:) mengakhiri seluruh skrip.
    (: < /dev/tty) 2> /dev/null || return 1
    printf '%s [Y/n] ' "$1" > /dev/tty
    read -r jawab < /dev/tty || return 1
    case $jawab in [nN]*) return 1 ;; *) return 0 ;; esac
}

# git disarankan (perintah git dari model); snapshot dan undo llmy jalan tanpa git (gitoxide di dalam llmy).
# Paket sistem: lewat sudo, password ditanya sudo sendiri.
pasang_git() {
    command -v git > /dev/null && return 0
    saran="Pasang nanti: sudo apt install git (Linux) atau xcode-select --install (macOS)"
    case ${LLMY_GIT:-tanya} in
        no) echo "git tidak dipasang; snapshot dan undo llmy tetap jalan. $saran"; return 0 ;;
        yes) ;;
        *) tanya "git belum terpasang (disarankan untuk perintah git; snapshot dan undo llmy jalan tanpa git). Pasang sekarang?" || { echo "git dilewati. $saran"; return 0; } ;;
    esac
    sudo=""
    if [ "$(id -u)" -ne 0 ]; then
        command -v sudo > /dev/null || { echo "Butuh sudo untuk memasang git. $saran"; return 0; }
        sudo=sudo
    fi
    if [ "$(uname -s)" = Darwin ]; then
        if command -v brew > /dev/null; then brew install git || true; else xcode-select --install || true; echo "Ikuti jendela pemasangan Command Line Tools dari Apple."; fi
    elif command -v apt-get > /dev/null; then $sudo apt-get update -qq && $sudo apt-get install -y -qq git || true
    elif command -v dnf > /dev/null; then $sudo dnf install -y git || true
    elif command -v yum > /dev/null; then $sudo yum install -y git || true
    elif command -v pacman > /dev/null; then $sudo pacman -S --noconfirm git || true
    elif command -v zypper > /dev/null; then $sudo zypper install -y git || true
    elif command -v apk > /dev/null; then $sudo apk add git || true
    else echo "Pengelola paket tidak dikenal. $saran"; return 0
    fi
    if command -v git > /dev/null; then echo "Terpasang: $(git --version)"; else echo "git belum terpasang. $saran"; fi
}

# Pencarian web tanpa kunci untuk model: SearXNG di folder state llmy (uv dan Python milik llmy, tanpa admin).
pasang_searxng() {
    "$1" searxng status 2> /dev/null | grep -q "SearXNG \(jalan\|terpasang\)" && return 0
    nanti="Nanti: ketik /searxng di llmy, atau jalankan llmy searxng install"
    case ${LLMY_SEARXNG:-tanya} in
        no) return 0 ;;
        yes) ;;
        *) tanya "Pasang pencarian web SearXNG untuk llmy (gratis, tanpa kunci, tanpa admin, sekitar 180 MB)?" || { echo "SearXNG dilewati. $nanti"; return 0; } ;;
    esac
    "$1" searxng install || echo "SearXNG gagal dipasang. $nanti"
}

# Unduh tanpa menghentikan skrip bila gagal.
coba_unduh() {
    if command -v curl > /dev/null; then
        curl -fsSL --proto '=https' -o "$2" "$1"
    elif command -v wget > /dev/null; then
        wget -q -O "$2" "$1"
    else
        gagal "butuh curl atau wget"
    fi
}

# Kode keluar curl/wget yang berarti server menjawab dengan galat HTTP (berkas tidak ada), bukan jaringan putus.
galat_http() {
    if command -v curl > /dev/null; then [ "$1" = 22 ]; else [ "$1" = 8 ]; fi
}

# Unduhan gagal: sebut alamat yang tidak tersambung dan jalan keluarnya (laporan pengguna 2026-12-14, Windows:
# "Unable to connect to the remote server"; ll.my.id terbuka, unduhan dari GitHub tidak).
gagal_unduh() {
    echo "install.sh: gagal mengunduh $1" >&2
    [ ! -s "$tmp/galat" ] || sed 's/^/  /' "$tmp/galat" >&2
    if galat_http "$2"; then
        echo "  Server GitHub menjawab, tetapi berkas itu tidak ada.${LLMY_VERSION:+ Periksa LLMY_VERSION=$LLMY_VERSION.}" >&2
        exit 1
    fi
    # Unduhan rilis: github.com, lalu dialihkan ke release-assets.githubusercontent.com.
    for h in github.com release-assets.githubusercontent.com; do
        r=0
        if command -v curl > /dev/null; then
            curl -s -o /dev/null --connect-timeout 8 -m 15 "https://$h" 2> /dev/null || r=$?
            case $r in 0 | 22) k=tersambung ;; 6) k="nama tidak ditemukan (DNS)" ;; *) k="tidak tersambung (curl $r)" ;; esac
        else
            wget -q --spider -T 8 -t 1 "https://$h" 2> /dev/null || r=$?
            case $r in 0 | 8) k=tersambung ;; *) k="tidak tersambung (wget $r)" ;; esac
        fi
        echo "  $h: $k" >&2
    done
    px=${https_proxy:-${HTTPS_PROXY:-}}
    [ -z "$px" ] || echo "  proxy: $px" >&2
    f=$file
    echo "  Jaringan ini kemungkinan memblokir GitHub (DNS ISP, firewall kampus/kantor, atau proxy)." >&2
    echo "  - Coba jaringan lain (hotspot HP) atau DNS 1.1.1.1 / 8.8.8.8, lalu ulangi:" >&2
    echo "      curl -fsSL https://ll.my.id/install.sh | sh" >&2
    echo "  - Atau unduh $f lewat browser dari https://github.com/llm-y/agent/releases/latest, lalu:" >&2
    echo "      tar -xzf $f && mkdir -p $dir && mv llmy $dir/" >&2
    exit 1
}

gagal() {
    echo "install.sh: $1" >&2
    exit 1
}

# Di dalam fungsi, supaya unduhan yang terpotong tidak menjalankan separuh skrip.
main
