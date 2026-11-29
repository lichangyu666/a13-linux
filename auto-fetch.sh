#!/bin/bash
# 自动等待最新一次构建 -> 找到 artifact -> 32 段并发下载 -> 解压出 .img
# 用法: bash auto-fetch.sh [输出目录]
set -u

REPO="lichangyu666/a13-linux"
API="https://api.github.com/repos/$REPO"
OUTDIR="${1:-/f/a13/v2}"
N=32

mkdir -p "$OUTDIR" || exit 1
cd "$OUTDIR" || exit 1

C="curl -sk -m 60"

EXPECT_SHA="${EXPECT_SHA:-}"
echo "[$(date +%H:%M:%S)] 等待构建完成... (目标 commit: ${EXPECT_SHA:-任意最新})"
while true; do
    J=$($C -H "Cache-Control: no-cache" "$API/actions/runs?per_page=1&nocache=$(date +%s%N)")
    ST=$(echo "$J" | tr ',' '\n' | grep -m1 '"status"' | sed 's/.*: *"//;s/".*//')
    CO=$(echo "$J" | tr ',' '\n' | grep -m1 '"conclusion"' | sed 's/.*: *"//;s/".*//')
    RID=$(echo "$J" | tr ',' '\n' | grep -m1 '"id"' | sed 's/.*: *//;s/[,}].*//')
    SHA=$(echo "$J" | tr ',' '\n' | grep -m1 '"head_sha"' | sed 's/.*: *"//;s/".*//')
    echo "[$(date +%H:%M:%S)] run=$RID sha=${SHA:0:7} status=$ST conclusion=$CO"
    if [ -n "$EXPECT_SHA" ] && [ "${SHA:0:${#EXPECT_SHA}}" != "$EXPECT_SHA" ]; then
        echo "还没出现目标 commit 的运行，继续等..."
        sleep 45
        continue
    fi
    if [ "$ST" = "completed" ]; then
        [ "$CO" = "success" ] || { echo "BUILD_FAILED=$CO"; exit 11; }
        break
    fi
    sleep 60
done

echo "[$(date +%H:%M:%S)] 查找 artifact..."
A=$($C -H "Cache-Control: no-cache" "$API/actions/runs/$RID/artifacts?nocache=$(date +%s%N)")
AID=$(echo "$A" | tr ',' '\n' | grep -m1 '"id"' | sed 's/.*: *//;s/[,}].*//')
SZ=$(echo "$A" | tr ',' '\n' | grep -m1 'size_in_bytes' | sed 's/.*: *//;s/[,}].*//')
echo "artifact=$AID size=$(( ${SZ:-0} / 1048576 ))MB"

TOKEN=$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill 2>/dev/null | sed -n 's/^password=//p')
[ -z "$TOKEN" ] && { echo "NO_TOKEN"; exit 12; }
umask 077
printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" > .c

URL="$API/actions/artifacts/$AID/zip"
CHUNK=$(( SZ / N ))
rm -f part_* art.zip

echo "[$(date +%H:%M:%S)] 开始 ${N} 段并发下载"
for i in $(seq 0 $((N-1))); do
    s=$(( i * CHUNK )); e=$(( s + CHUNK - 1 ))
    [ "$i" -eq $((N-1)) ] && e=$(( SZ - 1 ))
    (
        for try in 1 2 3 4 5 6; do
            curl -sk -L -m 1800 -r "${s}-${e}" -K .c -o "part_$(printf %02d $i)" "$URL" && break
            sleep 3
        done
    ) &
done
wait
echo "[$(date +%H:%M:%S)] 下载结束"

for i in $(seq 0 $((N-1))); do cat "part_$(printf %02d $i)"; done > art.zip 2>/dev/null
GOT=$(stat -c %s art.zip 2>/dev/null || echo 0)
echo "拼接: $GOT / $SZ"
rm -f part_* .c
[ "$GOT" -eq "$SZ" ] || { echo "SIZE_MISMATCH"; exit 13; }

echo "[$(date +%H:%M:%S)] 解压"
"/c/leidian/LDPlayer9/7za.exe" x -y art.zip >/dev/null 2>&1
"/c/leidian/LDPlayer9/7za.exe" x -y sunxi-a13-sd.img.xz >/dev/null 2>&1
ls -lh ./*.img
sha256sum sunxi-a13-sd.img | tee sunxi-a13-sd.img.sha256
echo "FETCH_OK"
