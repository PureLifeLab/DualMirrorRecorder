// 从 banner_en-US.html 派生其余 10 个语言的横幅 HTML（zh-Hans / zh-Hant 为独立母版，不由此脚本生成）
// 用法: node gen_banners.js  （在本目录执行，输出到本目录）
const fs = require('fs');
const path = require('path');
const DIR = __dirname;
const base = fs.readFileSync(path.join(DIR, 'banner_en-US.html'), 'utf8');

const LOCALES = {
  'ja':     { tag: '前後カメラ同時録画・分割画面',      ff: '"Hiragino Sans","Hiragino Kaku Gothic ProN","PingFang SC",sans-serif' },
  'ko':     { tag: '전후면 동시 녹화 · 분할 화면',      ff: '"Apple SD Gothic Neo","Malgun Gothic","PingFang SC",sans-serif' },
  'de-DE':  { tag: 'Dualkamera · Splitscreen · Vlog' },
  'fr-FR':  { tag: 'Caméras avant et arrière · Vlog' },
  'es-ES':  { tag: 'Cámara frontal y trasera · Vlog' },
  'pt-BR':  { tag: 'Câmera frontal e traseira · 4K' },
  'ar-SA':  { tag: 'كاميرا أمامية وخلفية · تسجيل متزامن', ff: '"Geeza Pro","Baghdad","Helvetica Neue",sans-serif' },
  'vi':     { tag: 'Quay video và chụp ảnh hai camera cùng lúc.' },
  'ms':     { tag: 'Video dan foto dengan dua kamera serentak.' },
  'th':     { tag: 'กล้องหน้า-หลัง บันทึกวิดีโอและถ่ายภาพพร้อมกัน', ff: '"Thonburi","Sukhumvit Set","Helvetica Neue",sans-serif' },
};

for (const [loc, { tag, ff }] of Object.entries(LOCALES)) {
  let html = base
    .replace('<html lang="en-US">', `<html lang="${loc}">`)
    .replace('<span>Dual-camera video and photos.</span>', `<span>${tag}</span>`);
  if (ff) html = html.replace('--tls:0.5px;--tmt:34px}</style>', `--tls:0.5px;--tmt:34px}</style><style>.tag span{font-family:${ff}}</style>`);
  fs.writeFileSync(path.join(DIR, `banner_${loc}.html`), html);
  console.log('written', loc, '→', tag);
}
