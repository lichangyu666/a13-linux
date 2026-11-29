#!/bin/bash
# A12-MID (Android 4.0.4) 硬件指纹采集
# 用途：在刷 Linux 之前，一次性把芯片/NAND/触屏/WiFi 全部读出来
# 用法：bash probe-a12.sh   （需平板已开 USB 调试并连上）

ADB="${ADB:-/c/leidian/LDPlayer9/adb.exe}"
OUT="$(dirname "$0")/probe-$(date +%Y%m%d-%H%M%S).txt"

say() { echo ""; echo "===== $1 ====="; }

run() { echo ""; echo "--- $1"; "$ADB" shell "$2" 2>&1 | tr -d '\r'; }

exec > >(tee "$OUT") 2>&1

echo "探测时间: $(date '+%Y-%m-%d %H:%M:%S')"

echo "等待设备..."
if ! "$ADB" wait-for-device; then
    echo "!! 没有检测到设备。请确认："
    echo "   1) 已开启 USB 调试"
    echo "   2) 用的是能传数据的线（不是纯充电线）"
    echo "   3) 平板已开机进系统"
    exit 1
fi

say "0. 基本身份"
for k in ro.product.model ro.product.brand ro.product.device ro.board.platform \
         ro.hardware ro.build.version.release ro.build.version.sdk ro.product.cpu.abi; do
    printf "%-32s " "$k"; "$ADB" shell getprop "$k" 2>&1 | tr -d '\r'
done

say "1. 芯片（最关键）"
run "/proc/cpuinfo" "cat /proc/cpuinfo"
run "硬件标识" "cat /proc/version; getprop | grep -iE 'sunxi|sun4i|sun5i|sun7i|rk29|rk30|mt65|aml'"

say "2. 内存与存储"
run "/proc/meminfo(前4行)" "head -4 /proc/meminfo"
run "/proc/partitions" "cat /proc/partitions"
run "/proc/mtd  (NAND 分区表!)" "cat /proc/mtd"
run "挂载" "mount | grep -E 'mtd|nand|mmc'"

say "3. 触摸屏控制器（i2c）"
run "i2c 设备" "ls -l /sys/bus/i2c/devices/ 2>/dev/null"
for d in $("$ADB" shell "ls /sys/bus/i2c/devices/" 2>/dev/null | tr -d '\r'); do
    n=$("$ADB" shell "cat /sys/bus/i2c/devices/$d/name 2>/dev/null" 2>/dev/null | tr -d '\r')
    [ -n "$n" ] && echo "  $d -> $n"
done
run "输入设备(input handler)" "cat /proc/bus/input/devices"

say "4. WiFi 芯片"
run "/sys/bus/usb/devices" "for f in /sys/bus/usb/devices/*/product; do cat \$f; done 2>/dev/null"
run "SDIO / 模块" "ls /sys/bus/sdio/devices/ 2>/dev/null; lsmod"
run "dmesg 里的 wifi 线索" "dmesg | grep -iE 'wlan|wifi|8188|8192|esp8089|8723|4330|bcm' | head -40"

say "5. 屏幕与电源"
run "framebuffer" "cat /sys/class/graphics/fb0/modes 2>/dev/null; cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null"
run "电池" "cat /sys/class/power_supply/*/uevent 2>/dev/null | head -20"

say "6. 分区布局（为刷机做准备）"
run "by-name 映射" "ls -l /dev/block/by-name 2>/dev/null; ls -l /dev/block/platform/*/by-name 2>/dev/null"
run "Android 分区表" "cat /proc/dumchar_info 2>/dev/null"

echo ""
echo "采集完成 -> $OUT"
