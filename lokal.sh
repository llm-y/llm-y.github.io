#!/bin/sh
# Model lokal untuk llmy: llama.cpp + Qwen abliterated di GPU NVIDIA (mis. RTX 5060 Ti 16 GB). Tanpa API: percakapan tidak keluar komputer.
#   curl -fsSL https://ll.my.id/lokal.sh | sh
# LLMY_LOKAL_MODEL=9b|27b|35b       model (bawaan: tanya; tanpa terminal pilih otomatis menurut VRAM)
# LLMY_LOKAL_BUILD=cuda|vulkan|cpu  build llama.cpp (bawaan: cuda bila driver NVIDIA mendukung CUDA 12.8, selain itu vulkan)
# LLMY_LOKAL_TAG=b13368             versi llama.cpp (bawaan: rilis stabil terbaru)
# LLMY_LOKAL_DIR=~/.local/share/llmy-lokal   folder llama.cpp, model, log
# LLMY_LOKAL_PORT=9931              port server di 127.0.0.1
# LLMY_LOKAL_LLMY=yes|no            pasang llmy bila belum ada (bawaan: tanya)
# LLMY_LOKAL_DEFAULT=no             jangan jadikan profil "lokal" bawaan llmy
# LLMY_LOKAL_START=yes|no           jalankan server sesudah dipasang (bawaan: tanya)
# Model GGUF lain: LLMY_LOKAL_GGUF=<url> LLMY_LOKAL_SHA256=<sha256> [LLMY_LOKAL_CTX=32768] [LLMY_LOKAL_TEMPLATE=<berkas.jinja>]
#   LLMY_LOKAL_TEMPLATE: template chat yang sudah Anda tinjau, dipakai menggantikan template di dalam GGUF (--chat-template-file).
#   Template di dalam GGUF dari pihak ketiga bisa disisipi instruksi tersembunyi; periksa dulu (panduan: Keamanan Berkas Model).
# Template chat tiga model bawaan diperiksa 2026-12-22: 9B dan 35B identik dengan template resmi Qwen, 27B = resmi + perbaikan
# teknis Unsloth (tanpa URL/instruksi). Berkas dipatok sha256, jadi template yang terunduh sama dengan yang diperiksa.
set -eu

gagal() { printf 'lokal: %s\n' "$*" >&2; exit 1; }
info() { printf '%s\n' "$*"; }

# [Y/n] dari terminal; tanpa terminal (CI, pipa) pakai bawaan. Di dash, redirect yang gagal mengakhiri skrip: cek di subshell.
tanya() {
    if (: < /dev/tty) 2> /dev/null; then
        printf '%s ' "$1" > /dev/tty
        read -r j < /dev/tty || j=
        printf '%s' "$j"
    fi
}

sha() {
    if command -v sha256sum > /dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# Unduh dengan lanjutan (-C -) ke .part, cek sha256, baru dipindah. Berkas yang sudah ada dan cocok tidak diunduh lagi.
unduh() {
    url=$1 out=$2 want=$3
    if [ -f "$out" ] && [ "$(sha "$out")" = "$want" ]; then info "  sudah ada: $(basename "$out")"; return; fi
    info "  unduh $(basename "$out")"
    curl -fL --retry 3 --retry-delay 2 -C - --progress-bar -o "$out.part" "$url" \
        || gagal "unduhan gagal: $url (jalankan lagi untuk melanjutkan)"
    got=$(sha "$out.part")
    if [ "$got" != "$want" ]; then
        rm -f "$out.part"
        gagal "checksum $(basename "$out") tidak cocok (dapat $got, harus $want); berkas dihapus"
    fi
    mv "$out.part" "$out"
}

main() {
    [ "$(uname -s)" = Linux ] || gagal "skrip ini untuk Linux; Windows: irm https://ll.my.id/lokal.ps1 | iex"
    case $(uname -m) in x86_64 | amd64) ;; *) gagal "arsitektur $(uname -m) belum didukung (x86_64 saja)" ;; esac
    command -v curl > /dev/null 2>&1 || gagal "butuh curl"
    command -v tar > /dev/null 2>&1 || gagal "butuh tar"

    dir=${LLMY_LOKAL_DIR:-$HOME/.local/share/llmy-lokal}
    bin=$HOME/.local/bin
    port=${LLMY_LOKAL_PORT:-9931}
    mkdir -p "$dir/unduh" "$dir/model" "$bin"

    # GPU: nama, VRAM (MiB), versi CUDA tertinggi yang didukung driver.
    # vram = kartu terbesar (satu model jalan di satu kartu); vramtot = jumlah semua kartu (multi-GPU llama.cpp dibagi otomatis).
    gpu= vram=0 vramtot=0 gpus=0 cuda=0
    if command -v nvidia-smi > /dev/null 2>&1; then
        gpu=$(nvidia-smi --query-gpu=name --format=csv,noheader 2> /dev/null | head -n1 || true)
        vlist=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2> /dev/null | tr -cd '0-9\n' || true)
        gpus=$(printf '%s\n' "$vlist" | grep -c '[0-9]' || true)
        vram=$(printf '%s\n' "$vlist" | sort -n | tail -n1 | tr -dc 0-9 || true)
        vramtot=$(printf '%s\n' "$vlist" | awk '{ s += $1 } END { print s + 0 }')
        cuda=$(nvidia-smi 2> /dev/null | sed -n 's/.*CUDA Version: *\([0-9.]*\).*/\1/p' | head -n1)
        vram=${vram:-0} vramtot=${vramtot:-0} gpus=${gpus:-0} cuda=${cuda:-0}
        info "GPU: ${gpu:-tidak terbaca} (x${gpus}), VRAM total ${vramtot} MiB, driver mendukung CUDA ${cuda}"
    else
        info "nvidia-smi tidak ada: driver NVIDIA belum terpasang (atau bukan GPU NVIDIA)."
    fi
    build=${LLMY_LOKAL_BUILD:-}
    if [ -z "$build" ]; then
        if awk -v c="$cuda" 'BEGIN { split(c, v, "."); exit !(v[1] > 12 || (v[1] == 12 && v[2] >= 8)) }'; then
            build=cuda
        else
            build=vulkan
            info "Driver NVIDIA belum mendukung CUDA 12.8 (RTX 50xx butuh driver 570 ke atas): memakai build Vulkan."
            info "Perbarui driver lalu jalankan skrip ini lagi untuk build CUDA (lebih cepat)."
        fi
    fi
    case $build in
        cuda) asset=ubuntu-cuda-12.8-x64 ;;
        vulkan) asset=ubuntu-vulkan-x64 ;;
        cpu) asset=ubuntu-x64 ;;
        *) gagal "LLMY_LOKAL_BUILD harus cuda, vulkan, atau cpu" ;;
    esac

    # Versi llama.cpp: rilis stabil terbaru menunjuk build bNNNNN lewat nightly-tag.txt (tanpa API).
    tag=${LLMY_LOKAL_TAG:-}
    if [ -z "$tag" ]; then
        tag=$(curl -fsSL https://github.com/ggml-org/llama.cpp/releases/latest/download/nightly-tag.txt | tr -dc 'a-z0-9') \
            || gagal "tidak bisa membaca versi llama.cpp dari github.com"
    fi
    case $tag in b[0-9]*) ;; *) gagal "versi llama.cpp tidak dikenal: $tag" ;; esac
    # Build di bawah b8146 punya celah parser GGUF (CVE-2026-27940, heap overflow dari berkas model yang dirusak).
    [ "${tag#b}" -ge 8146 ] 2> /dev/null || gagal "llama.cpp $tag terlalu lama (di bawah b8146 ada celah keamanan parser GGUF); pakai rilis terbaru"
    info "llama.cpp $tag ($build)"

    # Checksum resmi GitHub (digest per aset). Halaman aset rilis dulu: API tanpa token dibatasi 60 permintaan/jam per IP dan
    # habis di jaringan bersama (kampus, kantor, runner CI). API hanya cadangan bila halaman berubah bentuk.
    curl -fsSL "https://github.com/ggml-org/llama.cpp/releases/expanded_assets/$tag" -o "$dir/unduh/aset-$tag.html" 2> /dev/null || : > "$dir/unduh/aset-$tag.html"
    digest() {
        d=$(grep -o "sha256:[0-9a-f]\{64\}\" aria-label=\"Copy to clipboard digest for $1\"" "$dir/unduh/aset-$tag.html" | head -n1 | cut -c8-71)
        if [ -z "$d" ]; then
            [ -s "$dir/unduh/rilis-$tag.json" ] || curl -fsSL "https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/$tag" -o "$dir/unduh/rilis-$tag.json" \
                || gagal "checksum $1 tidak terbaca dari halaman rilis, dan API GitHub menolak (batas 60/jam per IP). Coba lagi nanti."
            d=$(awk -F'"' -v f="$1" '/"name": /{n=$4} /"digest": "sha256:/{ if (n == f) { sub("sha256:", "", $4); print $4; exit } }' "$dir/unduh/rilis-$tag.json")
        fi
        printf '%s' "$d"
    }
    rel=https://github.com/ggml-org/llama.cpp/releases/download/$tag
    llama=$dir/llama.cpp/$tag-$build
    if [ ! -x "$llama/llama-server" ]; then
        f=llama-$tag-bin-$asset.tar.gz
        d=$(digest "$f"); [ -n "$d" ] || gagal "berkas $f tidak ada di rilis $tag"
        unduh "$rel/$f" "$dir/unduh/$f" "$d"
        rm -rf "$llama.tmp" && mkdir -p "$llama.tmp"
        tar -xzf "$dir/unduh/$f" -C "$llama.tmp" --strip-components=1
        if [ "$build" = cuda ]; then
            f=cudart-llama-$tag-bin-$asset.tar.gz
            d=$(digest "$f"); [ -n "$d" ] || gagal "berkas $f tidak ada di rilis $tag"
            unduh "$rel/$f" "$dir/unduh/$f" "$d"
            tar -xzf "$dir/unduh/$f" -C "$llama.tmp" --strip-components=1
        fi
        rm -rf "$llama" && mv "$llama.tmp" "$llama"
        rm -f "$dir"/unduh/*.tar.gz
    fi
    "$llama/llama-server" --version > "$dir/versi.txt" 2>&1 || { cat "$dir/versi.txt" >&2; gagal "llama-server tidak bisa dijalankan"; }
    ln -sfn "$llama" "$dir/llama.cpp/aktif"

    # Model. Commit Hugging Face dipatok: berkas dan checksum tidak berubah diam-diam.
    pilih=${LLMY_LOKAL_MODEL:-}
    if [ -n "${LLMY_LOKAL_GGUF:-}" ]; then
        url=$LLMY_LOKAL_GGUF want=${LLMY_LOKAL_SHA256:?LLMY_LOKAL_GGUF butuh LLMY_LOKAL_SHA256}
        file=$(basename "${url%%\?*}") ctx=${LLMY_LOKAL_CTX:-32768} extra=
        if [ -n "${LLMY_LOKAL_TEMPLATE:-}" ]; then
            [ -f "$LLMY_LOKAL_TEMPLATE" ] || gagal "LLMY_LOKAL_TEMPLATE tidak ditemukan: $LLMY_LOKAL_TEMPLATE"
            mkdir -p "$dir/model"
            cp "$LLMY_LOKAL_TEMPLATE" "$dir/model/$file.jinja"
            extra="--chat-template-file \$DIR/model/$file.jinja"
            info "Template chat: dari $LLMY_LOKAL_TEMPLATE (menggantikan template di dalam GGUF)"
        else
            info "Peringatan: template chat di dalam model ini belum diperiksa. Template GGUF pihak ketiga bisa disisipi"
            info "  instruksi tersembunyi. Tinjau dulu, lalu pasang ulang dengan LLMY_LOKAL_TEMPLATE=<berkas.jinja>."
        fi
    else
        # Rekomendasi otomatis menurut VRAM total: 35B butuh ~2x 16 GB, 27B muat 16 GB, 9B untuk kartu kecil.
        if   [ "$vramtot" -ge 30000 ]; then rek=35b
        elif [ "$vramtot" -ge 15000 ]; then rek=27b
        else rek=9b; fi
        if [ -z "$pilih" ]; then
            info ""
            info "Pilih model Qwen abliterated (VRAM total terdeteksi: ${vramtot} MiB, ${gpus} GPU):"
            info "  1) Qwen3.5 9B    Q6_K       7,4 GB  cepat, context 64K, VRAM >= 10 GB"
            info "  2) Qwen3.8 27B   UD-Q3_K_XL 13,3 GB lebih pintar, context 32K, VRAM >= 16 GB (1x 5060 Ti)"
            info "  3) Qwen4-35B-A3B Q2_K      25,6 GB paling pintar, context 32K, VRAM >= 28 GB (2x 5060 Ti)"
            info "  Rekomendasi untuk komputer ini: $rek"
            j=$(tanya "Pilihan [1/2/3, Enter=$rek]:")
            case $j in 1) pilih=9b ;; 2) pilih=27b ;; 3) pilih=35b ;; *) pilih=$rek ;; esac
        fi
        [ -n "$pilih" ] || pilih=$rek
        case $pilih in
            9b)
                url=https://huggingface.co/mradermacher/Huihui-Qwen3.5-9B-abliterated-GGUF/resolve/419ca34f424adbd9276c09e0271cb6b718e8da1d/Huihui-Qwen3.5-9B-abliterated.Q6_K.gguf
                want=c57ef5dc56ead87f054e808c14e4edbd4be60b3a32717cc38ea54e90dc296d2c
                ctx=${LLMY_LOKAL_CTX:-65536} extra= ;;
            27b)
                url=https://huggingface.co/huihui-ai/Huihui-Qwen3.8-27B-abliterated-GGUF/resolve/c4b90228246aef7ecc6cb2be9d80575a911a0f3a/Huihui-Qwen3.8-27B-abliterated-UD-Q3_K_XL.gguf
                want=c6e144d78595c4656946187c2cee42f9062b3b4fa9874bc1be3e9263396253da
                ctx=${LLMY_LOKAL_CTX:-32768} extra="-ctk q8_0 -ctv q8_0"
                [ "$vram" -ge 15000 ] || info "Peringatan: VRAM ${vram} MiB < 16 GB; sebagian model akan di RAM (lambat)." ;;
            35b)
                # Qwen4-35B-A3B abliterated (mradermacher, file tunggal). Q2_K 25,6 GB: muat 2x 16 GB; llama.cpp membagi antar-GPU otomatis.
                url=https://huggingface.co/mradermacher/Qwen4-35B-A3B-abliterated-GGUF/resolve/44a5f2b18d57fc653e0791f32d20f55e65e94535/Qwen4-35B-A3B-abliterated.Q2_K.gguf
                want=bd4828b7b1372a4cb542e50a27d331a933f736f583c3b00edf634c63cbd0d82a
                ctx=${LLMY_LOKAL_CTX:-32768} extra="-ctk q8_0 -ctv q8_0"
                [ "$vramtot" -ge 24000 ] || info "Peringatan: VRAM total ${vramtot} MiB < 24 GB; model 25,6 GB akan banyak di RAM (sangat lambat) atau gagal muat. Disarankan 2x 16 GB." ;;
            *) gagal "LLMY_LOKAL_MODEL harus 9b, 27b, atau 35b" ;;
        esac
        file=$(basename "$url")
    fi
    info "Model: $file"
    unduh "$url" "$dir/model/$file" "$want"

    # Peluncur: qwen-lokal start|stop|status|log|jalan. Server hanya di 127.0.0.1.
    cat > "$bin/qwen-lokal" << EOF
#!/bin/sh
# Server model lokal untuk llmy (dibuat oleh https://ll.my.id/lokal.sh). Ubah CTX/PORT di sini bila perlu.
DIR="$dir"
MODEL="\$DIR/model/$file"
PORT=$port
CTX=$ctx
ARGS="-m \$MODEL --alias qwen-abliterated --host 127.0.0.1 --port \$PORT -c \$CTX -fa on $extra"
SERVER="\$DIR/llama.cpp/aktif/llama-server"
PID="\$DIR/server.pid"
hidup() { [ -f "\$PID" ] && kill -0 "\$(cat "\$PID")" 2> /dev/null; }
case "\${1:-status}" in
    start)
        if hidup; then echo "sudah jalan (pid \$(cat "\$PID")): http://127.0.0.1:\$PORT"; exit 0; fi
        # shellcheck disable=SC2086
        nohup "\$SERVER" \$ARGS > "\$DIR/server.log" 2>&1 < /dev/null &
        echo \$! > "\$PID"
        printf 'memuat model'
        i=0
        while [ \$i -lt 300 ]; do
            if curl -fs "http://127.0.0.1:\$PORT/health" 2> /dev/null | grep -q ok; then echo; echo "siap: http://127.0.0.1:\$PORT (llmy: profil lokal)"; exit 0; fi
            hidup || { echo; echo "server berhenti; lihat: qwen-lokal log" >&2; exit 1; }
            printf '.'; sleep 1; i=\$((i + 1))
        done
        echo; echo "belum siap sesudah 300 dtk; lihat: qwen-lokal log" >&2; exit 1 ;;
    stop) if hidup; then kill "\$(cat "\$PID")" && rm -f "\$PID" && echo berhenti; else echo "tidak jalan"; fi ;;
    status) if hidup; then echo "jalan (pid \$(cat "\$PID")): http://127.0.0.1:\$PORT"; else echo "tidak jalan (qwen-lokal start)"; fi ;;
    log) tail -n "\${2:-40}" "\$DIR/server.log" ;;
    jalan) exec "\$SERVER" \$ARGS ;;
    *) echo "pakai: qwen-lokal start|stop|status|log|jalan" >&2; exit 2 ;;
esac
EOF
    chmod +x "$bin/qwen-lokal"
    info "Peluncur: $bin/qwen-lokal (start, stop, status, log)"

    # llmy dan profilnya.
    def=
    llmy=$(command -v llmy 2> /dev/null || true)
    [ -z "$llmy" ] && [ -x "$bin/llmy" ] && llmy=$bin/llmy
    if [ -z "$llmy" ]; then
        j=${LLMY_LOKAL_LLMY:-}
        [ -z "$j" ] && j=$(tanya "llmy belum terpasang. Pasang sekarang? [Y/n]:")
        case $j in n | N | no) ;; *) curl -fsSL https://ll.my.id/install.sh | sh && llmy=$bin/llmy ;; esac
    fi
    if [ -n "$llmy" ]; then
        def=--default
        [ "${LLMY_LOKAL_DEFAULT:-}" = no ] && def=
        # shellcheck disable=SC2086
        "$llmy" api set lokal --protocol openai --url "http://127.0.0.1:$port/v1" --no-key --model qwen-abliterated $def
    fi

    j=${LLMY_LOKAL_START:-}
    [ -z "$j" ] && j=$(tanya "Jalankan server model sekarang? [Y/n]:")
    case $j in n | N | no) ;; *) "$bin/qwen-lokal" start ;; esac

    info ""
    info "Selesai. Pakai:"
    info "  qwen-lokal start      nyalakan server model (sekali tiap komputer menyala)"
    if [ -n "$def" ]; then
        info "  llmy                  profil \"lokal\" sudah jadi bawaan"
    else
        info "  llmy api use lokal    jadikan model lokal bawaan llmy"
    fi
    info "  qwen-lokal stop       matikan server (melepas VRAM)"
    case ":$PATH:" in *":$bin:"*) ;; *) info "Folder $bin belum ada di PATH: buka terminal baru, atau jalankan $bin/qwen-lokal" ;; esac
}

main "$@"
