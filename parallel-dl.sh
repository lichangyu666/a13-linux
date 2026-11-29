#!/bin/bash
# 16 段并发下载 GitHub Actions artifact（代理按连接限速，并发叠加）
set -u
cd /f/a13 || exit 1

REPO="lichangyu666/a13-linux"
ART_ID=15298362225
SIZE=442513137
N=16
URL="https://api.github.com/repos/$REPO/actions/artifacts/$ART_ID/zip"

TOKEN=$(printf 'protocol=https\nhost=github.com\n\n' | git credential fill 2>/dev/null | sed -n 's/^password=//p')
if [ -z "$TOKEN" ]; then echo "NO_TOKEN"; exit 1; fi
umask 077
printf 'header = "Authorization: Bearer %s"\n' "$TOKEN" > .c

rm -f part_* art.zip
CHUNK=$(( SIZE / N ))

echo "start $(date +%H:%M:%S)  N=$N chunk=$((CHUNK/1048576))MB"
for i in $(seq 0 $((N-1))); do
    s=$(( i * CHUNK ))
    e=$(( s + CHUNK - 1 ))
    if [ "$i" -eq $((N-1)) ]; then e=$(( SIZE - 1 )); fi
    (
        for try in 1 2 3 4 5; do
            curl -sk -L -m 2400 -r "${s}-${e}" -K .c -o "part_$(printf %02d $i)" "$URL" && break
            sleep 3
        done
    ) &
done
wait

echo "分段下载结束 $(date +%H:%M:%S)"
ls -l part_* | awk '{s+=$5} END {print "分段合计字节: " s}'

cat part_00 part_01 part_02 part_03 part_04 part_05 part_06 part_07 \
    part_08 part_09 part_10 part_11 part_12 part_13 part_14 part_15 > art.zip 2>/dev/null

GOT=$(stat -c %s art.zip 2>/dev/null || echo 0)
echo "拼接后: $GOT / $SIZE"
rm -f part_* .c

if [ "$GOT" -eq "$SIZE" ]; then echo "DOWNLOAD_OK"; else echo "DOWNLOAD_BAD"; fi
