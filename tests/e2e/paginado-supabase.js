// Prototipo (Supabase): las pantallas principales se ven igual con lectura por página que contra una base que aún no tiene las funciones
// (la base real antes de aplicar 20261229000100), y contra esa base la SPA no pide nada que no exista. Datos sintéticos.
const { chromium, launchOpts, URL_BACKEND } = require('./_pw');
const URL = process.env.APIH_URL || 'http://localhost:8765/demo/index.html';
const NUEVAS = /rpc\/(apih_lista_\w+|apih_contadores|apih_inicio|apih_pantalla_\w+|apih_responsables|apih_iniciativas_de|apih_tenedores_cartera)\b/;
const PESADAS = ['APIH_Riesgos', 'APIH_Hitos', 'APIH_Decisiones', 'APIH_Compromisos', 'APIH_Cambios'];
const VISTAS = ['dashboard', 'cielo', 'portfolio', 'proyectos', 'propuestas', 'hitos', 'riesgos', 'decisiones', 'compromisos', 'cambios', 'bitacora', 'roadmap', 'hojaruta', 'gantt', 'fases', 'calendario', 'analisis', 'capacidad'];
const sql = async q => { const r = await fetch(URL_BACKEND + '/__pruebas/sql', { method: 'POST', body: JSON.stringify({ sql: q }) }); const j = await r.json(); if (!r.ok) throw new Error(j.error); return j.rows; };
/* como la base real hoy: sin las funciones nuevas y con el arranque anterior */
const BASE_ANTERIOR = `do $$ declare f record; begin
  for f in select p.oid::regprocedure::text as n from pg_proc p where p.pronamespace = 'public'::regnamespace
    and (p.proname like 'apih\\_lista\\_%' or p.proname like 'apih\\_pantalla\\_%' or p.proname in ('apih_contadores','apih_inicio','apih_responsables','apih_iniciativas_de','apih_tenedores_cartera')
         or (p.proname in ('apih_cielo','apih_trabajo') and p.pronargs = 1)) loop execute 'drop function ' || f.n; end loop;
end $$;
create or replace function public.apih_arranque(p_listas text[]) returns jsonb language sql stable security invoker set search_path = public as
$f$ select jsonb_build_object(
     'filas', coalesce((select jsonb_agg(jsonb_build_object('lista', lista, 'id', id, 'datos', datos, 'actualizado', actualizado, 'puede_editar', puede_editar) order by lista, id) from public.registros_v where lista = any(p_listas)), '[]'::jsonb),
     'defaults', public.apih_defaults(), 'contexto', public.apih_contexto(), 'personas', public.apih_personas()) $f$;`;
(async () => {
  if (!URL_BACKEND) { console.log('OK paginado-supabase (no aplica: sin backend)'); return; }
  const b = await chromium.launch(launchOpts), p = await b.newPage({ viewport: { width: 1440, height: 1000 } }); const errs = [];
  p.on('pageerror', e => errs.push(e.message));
  await p.addInitScript(() => localStorage.setItem('apih_tour22', '1'));
  let pedidas = [], malas = [], arranques = [];
  p.on('request', q => pedidas.push(decodeURIComponent(q.url())));
  p.on('response', async r => { if (r.status() >= 400 && r.url().includes('/rest/v1/')) malas.push(r.status() + ' ' + r.url()); if (r.url().endsWith('rpc/apih_arranque')) arranques.push(await r.json().catch(() => null)); });
  const reposo = async () => { await p.waitForTimeout(700); await p.evaluate(async () => { await DataService.resto; }); await p.waitForFunction(() => !/Cargando|Calculando|Actualizando/.test(document.getElementById('main').innerText), null, { timeout: 30000 }).catch(() => { }); await p.waitForTimeout(500); };
  const abrir = async () => { await p.goto(URL); await p.reload(); await p.waitForFunction(() => window.DataService && DataService.svc && window.St && St.ini && St.ini.length, null, { timeout: 30000 }); await reposo(); };
  await p.goto(URL); await p.waitForTimeout(1500);
  await p.evaluate(async () => {
    const yo = miUsuario(), g = async (c, a) => { const r = await DataService.svc.rpc(c, a); return r && r.id; };
    for (let n = 0; n < 8; n++) {
      const prop = n > 5, ini = await g('apih_guardar_iniciativa', { p_id: null, p_tipo: prop ? 'Propuesta' : 'Proyecto', p_datos: { titulo: 'Sintética ' + n, lider: n % 2 ? 'Persona Ficticia' : yo, sponsor: yo, area: n % 3 ? 'BISE' : 'TI', motivoAlta: 'prueba', inicioPlan: addD(hoy(), -90 + n * 5), finPlan: addD(hoy(), 30 + n * 20), presupuesto: 1000000 * (n + 1) } });
      if (prop) continue;
      for (let k = 0; k < 3; k++) await g('apih_guardar_hito', { p_id: null, p_datos: { ini, nombre: 'Hito ' + n + '-' + k, fecha: addD(hoy(), -12 + n * 3 + k * 9), resp: k ? yo : 'Persona Ficticia' } });
      await g('apih_guardar_riesgo', { p_id: null, p_datos: { ini, desc: 'Riesgo ' + n, cat: 'Proveedor', prob: 1 + n % 5, imp: 5 - n % 4, mit: 'Plan sintético', dueno: yo, estado: 'Abierto', fRev: addD(hoy(), n - 3) } });
      await g('apih_guardar_decision', { p_id: null, p_datos: { ini, titulo: 'Decisión ' + n, tipo: 'Acelerar', solicita: yo, limite: addD(hoy(), n - 2) } });
      await g('apih_guardar_compromiso', { p_id: null, p_datos: { ini, texto: 'Compromiso ' + n, resp: yo, de: 'Persona Ficticia', limite: addD(hoy(), n - 3) } });
      await DataService.svc.rpc('apih_solicitar_cambio', { p_ini: ini, p_tipo: 'Alcance', p_desc: 'Cambio ' + n, p_motivo: 'prueba' });
      await DataService.svc.rpc('apih_comentar', { p_ini: ini, p_texto: 'Nota ' + n, p_tema: null });
    }
  });
  const foto = async () => {
    const out = {};
    await abrir();
    for (const v of VISTAS) {
      await p.evaluate(v => go(v), v); await reposo();
      out[v] = await p.evaluate(() => document.getElementById('main').innerText.replace(/\s+/g, ' ').trim());
    }
    await p.evaluate(() => go('dashboard')); await reposo();
    out.menu = await p.evaluate(() => [...document.querySelectorAll('a.nav')].map(a => a.textContent.trim()).join('|'));
    const id = await p.evaluate(() => St.ini.find(i => i.titulo === 'Sintética 1').id);
    await p.evaluate(id => Acts.sel({ t: 'ini', id }), id); await reposo(); await reposo();
    out.panel = await p.evaluate(() => document.getElementById('panel').innerText.replace(/\s+/g, ' ').trim());
    return out;
  };
  const r = {};
  pedidas = []; malas = []; arranques = [];
  const con = await foto();
  r.conPaginas = await p.evaluate(() => DataService.svc.paginas === true) && pedidas.some(u => NUEVAS.test(u));
  r.arranqueLiviano = arranques.some(Boolean) && arranques.filter(Boolean).every(a => !a.filas.some(f => PESADAS.includes(f.lista)));
  r.sinErroresCon = !malas.length; if (malas.length) errs.push(malas[0]);
  await sql(BASE_ANTERIOR);
  pedidas = []; malas = []; arranques = [];
  const sin = await foto();
  r.sinPaginas = await p.evaluate(() => DataService.svc.paginas === false && !DataService.sinListas);
  r.nadaNuevo = !pedidas.some(u => NUEVAS.test(u));
  r.completo = arranques.some(Boolean) && arranques.filter(Boolean).at(-1).filas.some(f => f.lista === 'APIH_Hitos') && !pedidas.some(u => /registros_v\?select=id,.*lista=eq\.APIH_(Hitos|Riesgos)/.test(u));
  r.sinErroresSin = !malas.length; if (malas.length) errs.push(malas[0]);
  for (const k of Object.keys(sin)) {
    // propio de la lectura por página (igual que en el Corporativo): pie «N de N» y «agregar a la hoja de ruta» escribiendo en vez de desplegar
    const norma = t => t.replace(/ ?\b(\d+) de \1\b/g, '').replace(/ \+ Agregar iniciativa….*$/, '');
    const a = norma(con[k]), z = norma(sin[k]); r['igual ' + k] = a === z && a.length > 0;
    if (a !== z) { let j = 0; while (a[j] === z[j]) j++; errs.push(k + ' CON «' + a.slice(Math.max(0, j - 60), j + 140) + '» SIN «' + z.slice(Math.max(0, j - 60), j + 140) + '»'); }
  }
  const ok = !errs.length && Object.values(r).every(v => v === true);
  console.log(ok ? 'OK paginado-supabase (' + Object.keys(sin).length + ' pantallas iguales)' : 'FALLA paginado-supabase ' + Object.keys(r).filter(k => r[k] !== true).join(',') + ' ' + errs.join('\n')); await b.close(); process.exit(ok ? 0 : 1);
})().catch(e => { console.log('FALLA paginado-supabase ' + e.message.replace(/\n/g, ' | ').slice(0, 600)); process.exit(1); });
