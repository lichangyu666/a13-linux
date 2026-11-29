#!/usr/bin/env node
// 修改 SD 卡 FAT 分区里的 boot.scr 启动参数（不重编译、不重新烧卡）
// 用法: node patch-bootscr.js D:
const fs = require('fs');
const path = require('path');

const drive = process.argv[2] || 'D:';
const root = drive.endsWith('\\') ? drive : drive + '\\';
const scrPath = path.join(root, 'boot.scr');
const cmdPath = path.join(root, 'boot.cmd');

if (!fs.existsSync(scrPath)) {
  console.error('找不到 boot.scr：' + scrPath);
  process.exit(1);
}

const old = fs.readFileSync(scrPath);
const magic = old.readUInt32BE(0);
if (magic !== 0x27051956) {
  console.error('不是合法的 uImage，magic=0x' + magic.toString(16));
  process.exit(2);
}
console.log('原 boot.scr: ' + old.length + ' 字节, type=' + old[30] + ' arch=' + old[29]);

// 新的启动参数：把日志打到屏幕 + 不进图形界面
const cmd = [
  'setenv bootargs console=tty0 console=ttyS0,115200 root=/dev/mmcblk0p2 rootwait rw loglevel=8 consoleblank=0 systemd.unit=multi-user.target systemd.mask=getty@tty1.service',
  'load mmc 0:1 0x43000000 sun5i-a13-q8-tablet.dtb',
  'load mmc 0:1 0x42000000 zImage',
  'bootz 0x42000000 - 0x43000000',
  ''
].join('\n');

const payload = Buffer.from(cmd, 'ascii');

// CRC32 (与 u-boot / zlib 兼容)
const table = new Uint32Array(256);
for (let n = 0; n < 256; n++) {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
  table[n] = c >>> 0;
}
function crc32(buf) {
  let c = 0xFFFFFFFF;
  for (let i = 0; i < buf.length; i++) c = table[(c ^ buf[i]) & 0xFF] ^ (c >>> 8);
  return (c ^ 0xFFFFFFFF) >>> 0;
}

// 保留原头部，只改 size / dcrc / hcrc
const hdr = Buffer.from(old.subarray(0, 64));
hdr.writeUInt32BE(payload.length, 12);      // ih_size
hdr.writeUInt32BE(crc32(payload), 24);      // ih_dcrc
hdr.writeUInt32BE(0, 4);                    // 清零 hcrc 再算
hdr.writeUInt32BE(crc32(hdr), 4);           // ih_hcrc

const out = Buffer.concat([hdr, payload]);
fs.writeFileSync(scrPath, out);
fs.writeFileSync(cmdPath, cmd);

console.log('已写入新 boot.scr: ' + out.length + ' 字节');
console.log('--- 新的启动参数 ---');
console.log(cmd);
