#!/bin/bash
# A13 Q8 平板 —— legacy 3.4 内核 + legacy U-Boot 构建（在 ubuntu:14.04 容器里跑）
# 目标：先做"能不能点亮屏幕"的最小验证镜像（内核 + initramfs，无 rootfs）
set -e
export LC_ALL=C
WORK=$(pwd)/work34
OUT=$(pwd)/out
FEX=$(pwd)/legacy/script.fex
mkdir -p "$WORK" "$OUT"
CROSS=arm-linux-gnueabihf-

say(){ echo ""; echo "======== $* ========"; }

say "0/7 依赖检查"
for t in arm-linux-gnueabihf-gcc make bc cpio mkimage curl xz; do
  command -v $t >/dev/null 2>&1 || { echo "缺少 $t"; exit 1; }
done
arm-linux-gnueabihf-gcc --version | head -1

say "1/7 下载 legacy 内核 sunxi-3.4"
cd "$WORK"
if [ ! -d linux-sunxi-sunxi-3.4 ]; then
  curl -kL --retry 3 -o k.tar.gz "https://codeload.github.com/linux-sunxi/linux-sunxi/tar.gz/refs/heads/sunxi-3.4"
  tar xzf k.tar.gz
fi
cd linux-sunxi-sunxi-3.4
echo "内核版本: $(make kernelversion 2>/dev/null || true)"

say "2/7 配置并编译内核 (sun5i_defconfig)"
make ARCH=arm CROSS_COMPILE=$CROSS sun5i_defconfig >/dev/null
# 打开控制台/帧缓冲相关（存在的才开，避免报错）
for s in FRAMEBUFFER_CONSOLE FB_VESA_LOGO SUNXI_DISP2 SUNXI_FB SUNXI_CONSOLE \
         SUNXI_LCD SUNXI_DISP2_LCD SUNXI_AXP20X_POWER SUNXI_CTP; do
  ./scripts/config --enable CONFIG_$s 2>/dev/null || true
done
make ARCH=arm CROSS_COMPILE=$CROSS olddefconfig >/dev/null 2>&1 || true
grep -E "^CONFIG_(FB|FRAMEBUFFER_CONSOLE|SUNXI)" .config | head -20
make -j"$(nproc)" ARCH=arm CROSS_COMPILE=$CROSS zImage
ls -lh arch/arm/boot/zImage
cp arch/arm/boot/zImage "$OUT/"

say "3/7 下载并编译 legacy U-Boot (u-boot-sunxi)"
cd "$WORK"
UB=""
for br in sunxi sunxi-next master; do
  if [ ! -d "u-boot-sunxi-$br" ]; then
    if curl -kL --retry 2 -o ub.tar.gz "https://codeload.github.com/linux-sunxi/u-boot-sunxi/tar.gz/refs/heads/$br" 2>/dev/null; then
      mkdir -p "u-boot-sunxi-$br" && tar xzf ub.tar.gz -C "u-boot-sunxi-$br" --strip-components=1 && UB="u-boot-sunxi-$br" && break
    fi
  fi
done
[ -n "$UB" ] || { echo "!! 拿不到 u-boot-sunxi 源码"; exit 1; }
cd "$UB"
make distclean >/dev/null 2>&1 || true
make sun5i CROSS_COMPILE=$CROSS
cp u-boot-sunxi-with-spl.bin "$OUT/" 2>/dev/null || cp u-boot-spl.bin "$OUT/"
ls -lh "$OUT"/u-boot* 2>/dev/null

say "4/7 编译 sunxi-tools (fex2bin)"
cd "$WORK"
if [ ! -d sunxi-tools-master ]; then
  curl -kL --retry 3 -o st.tar.gz "https://codeload.github.com/linux-sunxi/sunxi-tools/tar.gz/refs/heads/master"
  tar xzf st.tar.gz
fi
cd sunxi-tools-master
make fex2bin 2>/dev/null || make
cp fex2bin "$OUT/"
"$OUT/fex2bin" "$FEX" "$OUT/script.bin" 2>&1 | head -5 || true
ls -lh "$OUT/script.bin"

say "5/7 准备 busybox (armhf 静态) 与 initramfs"
cd "$WORK"
mkdir -p bb && cd bb
BBDEB=$(curl -skL "https://deb.debian.org/debian/pool/main/b/busybox/" | grep -o 'busybox-static_[^"]*_armhf.deb' | tail -1)
echo "busybox 包: $BBDEB"
curl -kL --retry 3 -o bb.deb "https://deb.debian.org/debian/pool/main/b/busybox/$BBDEB"
ar x bb.deb && tar xf data.tar.* ./bin/busybox 2>/dev/null || tar xf data.tar.*
find . -name busybox -type f | head -3
BUSY=$(find . -name busybox -type f | head -1)
[ -n "$BUSY" ] || { echo "!! busybox 取不到"; exit 1; }

IR="$WORK/initramfs"
rm -rf "$IR"; mkdir -p "$IR"/{bin,sys,proc,dev,tmp}
cp "$BUSY" "$IR/bin/busybox"; chmod +x "$IR/bin/busybox"
for a in sh mount cat dmesg ls echo sleep; do ln -sf busybox "$IR/bin/$a"; done
cat > "$IR/init" <<'INIT'
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc none /proc
mount -t sysfs none /sys
clear
echo ""
echo "################################################"
echo "#   A13 legacy 3.4 kernel booted"
echo "#   if you can read this, the LCD is ALIVE"
echo "################################################"
echo ""
echo "--- dmesg (lcd/disp/pwm/axp) ---"
dmesg | grep -iE "lcd|disp|pwm|axp|fb|backlight|console" | head -40
echo ""
echo "--- frame buffer ---"
cat /proc/fb 2>/dev/null
cat /sys/class/graphics/fb0/virtual_size 2>/dev/null
echo ""
echo "--- full dmesg tail ---"
dmesg | tail -30
echo ""
echo "shell on tty0. power off to exit."
exec sh
INIT
chmod +x "$IR/init"
cd "$IR" && find . | cpio -o -H newc 2>/dev/null | gzip -9 > "$OUT/initrd.img"
ls -lh "$OUT/initrd.img"

say "6/7 组装镜像"
IMG="$OUT/a13-legacy-test.img"
rm -f "$IMG"
truncate -s 96M "$IMG"
# 分区1: 1MiB~33MiB FAT16
parted -s "$IMG" mklabel msdos
parted -s "$IMG" mkpart primary fat16 1MiB 33MiB
parted -s "$IMG" set 1 lba on

# U-Boot 写到 8KiB
UBIN="$OUT/u-boot-sunxi-with-spl.bin"
[ -f "$UBIN" ] || { echo "!! 缺 u-boot-sunxi-with-spl.bin"; exit 1; }
dd if="$UBIN" of="$IMG" bs=1024 seek=8 conv=notrunc status=none

# FAT 分区
FATDIR="$WORK/fat"; rm -rf "$FATDIR"; mkdir -p "$FATDIR"
cp "$OUT/zImage" "$OUT/script.bin" "$OUT/initrd.img" "$FATDIR/"
cat > "$FATDIR/boot.cmd" <<'BCMD'
fatload mmc 0 0x43000000 script.bin
fatload mmc 0 0x48000000 zImage
fatload mmc 0 0x4b000000 initrd.img
setenv initrd_size ${filesize}
setenv bootargs console=tty0 console=ttyS0,115200 root=/dev/ram0 rw loglevel=8
bootz 0x48000000 0x4b000000:${initrd_size}
BCMD
mkimage -C none -A arm -T script -d "$FATDIR/boot.cmd" "$FATDIR/boot.scr" >/dev/null
# 把 FAT 写进分区偏移 1MiB
FATIMG="$WORK/fat.img"
rm -f "$FATIMG"
dd if=/dev/zero of="$FATIMG" bs=1M count=32 status=none
mkfs.vfat -F 16 -n BOOT "$FATIMG" >/dev/null
if command -v mcopy >/dev/null 2>&1; then
  for f in "$FATDIR"/*; do mcopy -i "$FATIMG" "$f" :: || true; done
  echo "==> 用 mtools 写入 FAT"
else
  mkdir -p "$WORK/mnt"
  mount -o loop "$FATIMG" "$WORK/mnt"
  cp "$FATDIR"/* "$WORK/mnt/"
  sync; umount "$WORK/mnt"
  echo "==> 用 loop 挂载写入 FAT"
fi
mtype -i "$FATIMG" :: 2>/dev/null || true
dd if="$FATIMG" of="$IMG" bs=1M seek=1 conv=notrunc status=none

say "7/7 压缩产物"
cd "$OUT"
ls -lh
xz -T0 -9 -k -f "$IMG"
ls -lh
echo ""
echo "===== BUILD OK ====="
