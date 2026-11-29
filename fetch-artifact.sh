#!/bin/bash
# 等待 GitHub Actions 完成 -> 下载 artifact -> 解压成 .img
# 用法: bash fetch-artifact.sh [最长等待秒数]

REPO="lichangyu666/a13-linux"
API="https://api.github.com/repos/$REPO"
WORK="/f/a13"
WAIT="${1:-540}"

mkdir -p "$WORK"
cd "$WORK" || exit 1

# 代理会做 TLS 中间人，证书不被信任，必须 -k
CURL="curl -sk -m 60"

echo "== 等待编译完成（最多 ${WAIT}s）=="
START=$(date +%s)
RUN_ID=""
while true; do
    NOW=$(date +%s)
    ELAPSED=$((NOW - START))
    if [ "$ELAPSED" -gt "$WAIT" ]; then
        echo "STILL_RUNNING 已等 ${ELAPSED}s"
        exit 10
    fi

    JSON=$($CURL "$API/actions/runs?per_page=1")
    STATUS=$(echo "$JSON" | tr ',' '\n' | grep -m1 '"status"' | sed 's/.*: *"//;s/".*//')
    CONCL=$(echo "$JSON" | tr ',' '\n' | grep -m1 '"conclusion"' | sed 's/.*: *"//;s/".*//')
    RUN_ID=$(echo "$JSON" | tr ',' '\n' | grep -m1 '"id"' | sed 's/.*: *//;s/[,}].*//')

    echo "[${ELAPSED}s] status=$STATUS conclusion=$CONCL run=$RUN_ID"

    if [ "$STATUS" = "completed" ]; then
        if [ "$CONCL" != "success" ]; then
            echo "FAILED 编译未成功: $CONCL"
            exit 11
        fi
        break
    fi
    sleep 45
done

echo "== 查找 artifact =="
ART_JSON=$($CURL "$API/actions/runs/$RUN_ID/artifacts")
ART_ID=$(echo "$ART_JSON" | tr ',' '\n' | grep -A2 '"name": "a13-sd-image"' | grep -m1 '"id"' | sed 's/.*: *//;s/[,}].*//')
if [ -z "$ART_ID" ]; then
    ART_ID=$(echo "$ART_JSON" | tr ',' '\n' | grep -m1 '"id"' | sed 's/.*: *//;s/[,}].*//')
fi
SIZE=$(echo "$ART_JSON" | tr ',' '\n' | grep -m1 'size_in_bytes' | sed 's/.*: *//;s/[,}].*//')
echo "artifact id=$ART_ID size=$(( ${SIZE:-0} / 1048576 )) MB"

echo "== 下载 =="
rm -f art.zip
CODE=$($CURL -L -o art.zip -w "%{http_code}" "$API/actions/artifacts/$ART_ID/zip")
if [ "$CODE" != "200" ]; then
    echo "无认证下载失败($CODE)，改用 git 凭据"
    TOKEN=$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill 2>/dev/null | grep '^password=' | cut -d= -f2-)
    if [ -z "$TOKEN" ]; then echo "拿不到凭据"; exit 12; fi
    umask 077
    printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" > .curlcache
    CODE=$(curl -sk -m 1800 -L -K .curlcache -o art.zip -w "%{http_code}" "$API/actions/artifacts/$ART_ID/zip")
    rm -f .curlcache
    echo "带认证下载 code=$CODE"
fi
ls -lh art.zip 2>/dev/null || { echo "没有 art.zip"; exit 13; }

echo "== 解压 zip =="
"/c/leidian/LDPlayer9/7za.exe" x -y art.zip >/dev/null 2>&1
ls -lh ./*.xz 2>/dev/null
echo "== 解压 xz =="
for f in ./*.xz; do
    [ -f "$f" ] || continue
    "/c/leidian/LDPlayer9/7za.exe" x -y "$f" >/dev/null 2>&1
done
ls -lh ./*.img 2>/dev/null
echo "DONE"
