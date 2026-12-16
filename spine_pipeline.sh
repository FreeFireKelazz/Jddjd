#!/data/data/com.termux/files/usr/bin/bash
# =========================================================
# Pipeline full-auto: zip karakter baru -> ganti asset di
# repo -> push -> trigger GitHub Actions -> tunggu selesai
# -> download MP4 -> taruh balik ke folder /storage/.../spine
# =========================================================
set -euo pipefail

SPINE_DIR="/storage/emulated/0/spine"
REPO_DIR="$HOME/Jddjd"
ASSET_ROOT="$REPO_DIR/spine_renderer"
WORKDIR="$HOME/.spine_pipeline_tmp"
DL_DIR="$HOME/.spine_pipeline_dl"

FPS="${FPS:-60}"
SHARDS="${SHARDS:-6}"
ACTION_NAME="${ACTION_NAME:-action}"
IDLE_NAME="${IDLE_NAME:-idle}"
IDLE_DURATION="${IDLE_DURATION:-}"
# OPSIONAL, kosongkan kalau tidak perlu (default). Nama animasi ke-3
# yang diputar sekali setelah idle - fitur ini nonaktif total kalau
# variabel ini tidak diisi.
EXTRA_NAME="${EXTRA_NAME:-}"
EXTRA_DURATION="${EXTRA_DURATION:-}"
# OPSIONAL, buat zip yang isinya lebih dari 1 spine (mis. karakter + flare +
# light di subfolder). Kosong = pakai spine UTAMA (atlas paling atas/dangkal).
# Isi dengan nama atlas tanpa .atlas untuk pilih yang lain, contoh:
#   ATLAS_NAME=lucas_summertraining_light
ATLAS_NAME="${ATLAS_NAME:-}"
# KEEP_ZIP=1 -> zip tidak dihapus setelah selesai (otomatis aktif kalau zip
# berisi lebih dari 1 spine, biar yang lain masih bisa dirender).
KEEP_ZIP="${KEEP_ZIP:-}"
CRF="${CRF:-23}"
PRESET="${PRESET:-medium}"
SCALE="${SCALE:-}"
MAX_DIM="${MAX_DIM:-}"
FORMAT="${FORMAT:-webm}"
CHROMA_COLOR="${CHROMA_COLOR:-00B140}"
# dynamic (default) = scan semua frame, tidak pernah kepotong.
# game = bounds statis dari skeleton.json, persis kayak game asli.
BOUNDS_MODE="${BOUNDS_MODE:-dynamic}"
BOUNDS_ALPHA_THRESHOLD="${BOUNDS_ALPHA_THRESHOLD:-16}"
BOUNDS_PADDING="${BOUNDS_PADDING:-4}"
# Nama bone yang mau dikunci ke setup pose, contoh: Root  atau  Root,BoneLain
LOCK_BONE_TRANSLATE="${LOCK_BONE_TRANSLATE:-}"
# Opsional: render langsung di resolusi ini (skip PNG native + resize belakangan)
RENDER_MAX_DIM="${RENDER_MAX_DIM:-}"

# Kalau RENDER_MAX_DIM diisi, frame udah di-render di resolusi itu sejak awal -
# SCALE/MAX_DIM (dipakai lagi pas encode ffmpeg) harus dikosongin biar gak
# numpuk downscale dua kali (mis. RENDER_MAX_DIM=2000 + SCALE=50 -> jatuh ke 1000).
if [ -n "$RENDER_MAX_DIM" ] && { [ -n "$SCALE" ] || [ -n "$MAX_DIM" ]; }; then
    echo "Peringatan: RENDER_MAX_DIM aktif ($RENDER_MAX_DIM), SCALE/MAX_DIM diabaikan biar gak numpuk downscale." >&2
    SCALE=""
    MAX_DIM=""
fi

echo "[1/7] Cari file zip karakter di $SPINE_DIR ..."
ZIP_FILE=$(find "$SPINE_DIR" -maxdepth 1 -iname "*.zip" | head -n1)
if [ -z "$ZIP_FILE" ]; then
    echo "Tidak ada file .zip ditemukan di $SPINE_DIR" >&2
    exit 1
fi
echo "  Ditemukan: $ZIP_FILE"

echo "[2/7] Extract zip..."
rm -rf "$WORKDIR"
mkdir -p "$WORKDIR"
unzip -q "$ZIP_FILE" -d "$WORKDIR"

# Urutkan semua atlas dari yang paling dangkal (spine utama) ke yang paling dalam
ATLAS_LIST=()
while IFS= read -r line; do
    ATLAS_LIST+=("$line")
done < <(find "$WORKDIR" -iname "*.atlas" | awk -F/ '{print NF "\t" $0}' | sort -n -s -k1,1 | cut -f2-)

if [ "${#ATLAS_LIST[@]}" -eq 0 ]; then
    echo "Tidak ada file .atlas di dalam $ZIP_FILE" >&2
    exit 1
fi

if [ "${#ATLAS_LIST[@]}" -gt 1 ]; then
    echo "  Zip berisi ${#ATLAS_LIST[@]} spine:"
    for a in "${ATLAS_LIST[@]}"; do
        echo "    - $(basename "$a" .atlas)"
    done
fi

ATLAS_PATH=""
if [ -n "$ATLAS_NAME" ]; then
    for a in "${ATLAS_LIST[@]}"; do
        if [ "$(basename "$a" .atlas | tr '[:upper:]' '[:lower:]')" = "$(echo "$ATLAS_NAME" | tr '[:upper:]' '[:lower:]')" ]; then
            ATLAS_PATH="$a"
            break
        fi
    done
    if [ -z "$ATLAS_PATH" ]; then
        echo "ATLAS_NAME=$ATLAS_NAME tidak ada di zip (lihat daftar di atas)." >&2
        exit 1
    fi
else
    ATLAS_PATH="${ATLAS_LIST[0]}"
fi
SRC_DIR=$(dirname "$ATLAS_PATH")
CHAR_NAME=$(basename "$ATLAS_PATH" .atlas)
echo "  Karakter/spine dipakai: $CHAR_NAME"
if [ "${#ATLAS_LIST[@]}" -gt 1 ] && [ -z "$ATLAS_NAME" ]; then
    echo "  (spine lain di zip dilewati. Pakai ATLAS_NAME=<nama> buat render yang lain)"
fi

echo "[3/7] Hapus asset lama di repo, pasang yang baru..."
for d in "$ASSET_ROOT"/*/; do
    d="${d%/}"
    base="$(basename "$d")"
    case "$base" in
        node_modules|output) continue ;;
    esac
    if find "$d" -maxdepth 1 -iname "*.atlas" 2>/dev/null | grep -q .; then
        echo "  Hapus folder asset lama: $base"
        rm -rf "$d"
    fi
done

mkdir -p "$ASSET_ROOT/$CHAR_NAME"
# Salin cuma file di folder spine ini (tanpa subfolder, biar spine lain di zip
# yang sama gak ikut ke repo dan bikin bingung deteksi atlas).
find "$SRC_DIR" -maxdepth 1 -type f -exec cp {} "$ASSET_ROOT/$CHAR_NAME/" \;

echo "[4/7] Commit & push..."
cd "$REPO_DIR"
git add .
if git diff --cached --quiet; then
    echo "  Tidak ada perubahan untuk di-commit (asset sama seperti sebelumnya)"
else
    git commit -m "switch character: $CHAR_NAME"
    git push
fi

echo "[5/7] Trigger GitHub Actions workflow..."
gh workflow run render.yml \
    -f action_name="$ACTION_NAME" \
    -f idle_name="$IDLE_NAME" \
    -f idle_duration="$IDLE_DURATION" \
    -f extra_name="$EXTRA_NAME" \
    -f extra_duration="$EXTRA_DURATION" \
    -f fps="$FPS" \
    -f shards="$SHARDS" \
    -f crf="$CRF" \
    -f preset="$PRESET" \
    -f scale_percent="$SCALE" \
    -f max_dimension="$MAX_DIM" \
    -f format="$FORMAT" \
    -f chroma_color="$CHROMA_COLOR" \
    -f bounds_mode="$BOUNDS_MODE" \
    -f bounds_alpha_threshold="$BOUNDS_ALPHA_THRESHOLD" \
    -f bounds_padding="$BOUNDS_PADDING" \
    -f lock_bone_translate="$LOCK_BONE_TRANSLATE" \
    -f render_max_dim="$RENDER_MAX_DIM"

sleep 8
RUN_ID=$(gh run list --workflow=render.yml --limit 1 --json databaseId --jq '.[0].databaseId')
echo "  Run ID: $RUN_ID"

echo "[6/7] Menunggu workflow selesai (bisa beberapa menit)..."
gh run watch "$RUN_ID" --exit-status

echo "[7/7] Download hasil MP4 + thumbnail..."
rm -rf "$DL_DIR"
mkdir -p "$DL_DIR"
gh run download "$RUN_ID" --name rendered-video --dir "$DL_DIR"
gh run download "$RUN_ID" --name character-thumbnail --dir "$DL_DIR" || echo "  (thumbnail tidak ditemukan, dilewati)"

OUT_VIDEO=$(find "$DL_DIR" \( -iname "*.mp4" -o -iname "*.webm" \) | head -n1)
if [ -z "$OUT_VIDEO" ]; then
    echo "Tidak menemukan file video hasil download" >&2
    exit 1
fi
VIDEO_EXT="${OUT_VIDEO##*.}"

DEST="$SPINE_DIR/output"
mkdir -p "$DEST"
cp "$OUT_VIDEO" "$DEST/${CHAR_NAME}_action_idle.${VIDEO_EXT}"

OUT_THUMBS=$(find "$DL_DIR" -iname "thumbnail*.png")
if [ -n "$OUT_THUMBS" ]; then
    while IFS= read -r THUMB; do
        SUFFIX=$(basename "$THUMB" .png | sed 's/^thumbnail//')
        cp "$THUMB" "$DEST/${CHAR_NAME}_thumbnail${SUFFIX}.png"
    done <<< "$OUT_THUMBS"
fi

# Hapus zip yang sudah diproses biar tidak diproses ulang terus-terusan.
# Kalau zip berisi >1 spine (atau KEEP_ZIP=1), zip dibiarkan supaya spine
# lainnya masih bisa dirender pakai ATLAS_NAME=...
if [ "${#ATLAS_LIST[@]}" -gt 1 ] || [ -n "$KEEP_ZIP" ]; then
    echo "Zip TIDAK dihapus: $ZIP_FILE (hapus manual kalau semua spine sudah dirender)"
else
    rm -f "$ZIP_FILE"
fi

echo "========================================"
echo "SELESAI!"
echo "Video : $DEST/${CHAR_NAME}_action_idle.${VIDEO_EXT}"
if [ -n "$OUT_THUMBS" ]; then
    echo "Thumbnail:"
    find "$DEST" -iname "${CHAR_NAME}_thumbnail*.png" 2>/dev/null | while read -r t; do echo "  - $t"; done
fi
echo "========================================"
