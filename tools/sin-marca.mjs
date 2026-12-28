#!/usr/bin/env node
// Quita la marca del sitio YA ARMADO (lo que publica Pages). El código fuente no cambia: sigue igual al Corporativo.
// Uso: node tools/sin-marca.mjs <carpeta-del-sitio>   · falla si queda alguna referencia.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const SITIO = process.argv[2];
if (!SITIO || !fs.existsSync(path.join(SITIO, 'index.html'))) { console.error('Uso: node tools/sin-marca.mjs <carpeta-del-sitio>'); process.exit(2); }
const AQUI = path.dirname(fileURLToPath(import.meta.url));

const CAMBIOS = [
  ['APIH (Aramark Portfolio Intelligence Hub)', 'APIH (Portfolio Intelligence Hub)'], ['Aramark Portfolio Intelligence Hub', 'Portfolio Intelligence Hub'],
  [' de Aramark Chile', ''], ['Aramark Chile · ', ''], ['Aramark · PM: ', 'PM: '], ['PM Aramark: ', 'PM: '],
  ['Restablecer a Aramark corporativo', 'Restablecer estilo base'], ["'Aramark corporativo'", "'Base'"],
  ['nombre.apellido@aramark.cl', 'correo@ejemplo.com'], ['Correo corporativo', 'Correo'], ['correo corporativo', 'correo'],
  ['Aramark', 'APIH'], ['aramark', 'base'], ['--ar-', '--mk-'], ['#FC0119', '#0D446A'],
  // logos
  [', "bwdw": "img/bwdw.png"', ''],
  // un tema guardado con la clave anterior cae en el estilo base, no en el original crema
  ['TEMA_PRESETS[t.preset] || TEMA_BASE', 'TEMA_PRESETS[t.preset] || TEMA_PRESETS.base'],
  ['img/ar-c.png', 'img/marca.png'], ['img/ar-br.png', 'img/marca-clara.png'],
  // moneda: la clave de datos sigue siendo CLP; solo cambia lo que se lee
  ['MM CLP', 'MM u.'], ['CLP · millones', 'u. · millones'], ["St.cfg.unidad.replace('MM ', 'MM ')", "St.cfg.unidad.replace('CLP', 'u.')"],
  ["opts: ['CLP', 'USD', 'UF']", "opts: [{ v: 'CLP', t: 'Local' }, 'USD', 'UF']"],
  // cargo
  ['PMO / IT Business Partner', 'PMO'],
  ['(solo CLP)', '(solo moneda local)'], ['CLP en millones', 'Moneda local en millones'], ['CLP en MM', 'Local en MM'],
];
const PROHIBIDO = /aramark|be ?well|bwdw|IT Business|MM CLP|img\/ar-/i;

const archivos = d => fs.readdirSync(d, { withFileTypes: true }).flatMap(e => e.isDirectory() ? archivos(path.join(d, e.name)) : [path.join(d, e.name)]);
const quedan = [];
for (const f of archivos(SITIO).filter(f => /\.(html|js|css|svg|json)$/.test(f))) {
  let t = fs.readFileSync(f, 'utf8');
  t = t.replace(/<div class="side-f"><img[^>]*>/g, '<div class="side-f">');
  for (const [a, b] of CAMBIOS) t = t.split(a).join(b);
  fs.writeFileSync(f, t);
  const m = PROHIBIDO.exec(t); if (m) quedan.push(`${f}: «${m[0]}»`);
}
const img = x => path.join(SITIO, 'img', x);
for (const x of ['ar-c.png', 'ar-br.png', 'bwdw.png']) fs.rmSync(img(x), { force: true });
for (const x of ['marca.png', 'marca-clara.png']) fs.copyFileSync(path.join(AQUI, 'marca', x), img(x));
fs.writeFileSync(img('favicon.svg'), "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'><rect width='32' height='32' rx='7' fill='#0D446A'/><path d='M9 22v-7M16 22V10M23 22v-10' stroke='white' stroke-width='3.5' stroke-linecap='round'/></svg>\n");
if (quedan.length) { console.error('Quedan referencias:\n' + quedan.join('\n')); process.exit(1); }
console.log('sin-marca: OK');
