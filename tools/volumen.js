#!/usr/bin/env node
'use strict';
/* Prueba de volumen: Postgres temporal con las migraciones reales y N registros sintéticos; mide las consultas de la app como una persona con sesión.
   Uso: node tools/volumen.js [1000,10000,100000] · no toca Supabase. */
const http = require('http'), { levantar } = require('./backend-pruebas');
const TAM = (process.argv[2] || '1000,10000,100000').split(',').map(Number);
const LIMITE = process.env.LIMITES ? { arranque: 1500, cambios: 1200, marca: 400, calculos: 8000, cielo: 8000 } : {};   // ms, a 10.000 registros: si se superan, la CI falla
let fallas = 0;
(async () => {
  const be = await levantar(), srv = http.createServer((q, r) => be.manejar(q, r)); await new Promise(ok => srv.listen(0, ok));
  const url = 'http://localhost:' + srv.address().port;
  const admin = (await be.sql("select email from public.perfiles where rol='admin' and activo limit 1")).rows[0].email, tk = be.sesion(admin).access_token;
  const pedir = async (ruta, body, h = {}) => { const t = performance.now(), r = await fetch(url + '/rest/v1/' + ruta, { method: body ? 'POST' : 'GET', headers: { Authorization: 'Bearer ' + tk, 'Content-Type': 'application/json', ...h }, body: body && JSON.stringify(body) }), x = await r.text(); if (!r.ok) throw new Error(x.slice(0, 200)); return [Math.round(performance.now() - t), x.length]; };
  const L = ['APIH_Proyectos', 'APIH_Hitos', 'APIH_Riesgos'];
  let hay = 0;
  for (const n of TAM) {
    const nuevos = n - hay;
    await be.sql(`set session_replication_role = replica;
      insert into public.registros(lista,id,datos,actualizado,area)
      select 'APIH_Proyectos','PRJ-V'||g,'p1.'||json_build_object('id','PRJ-V'||g,'titulo','Proyecto '||g,'area','BISE','tipo','Proyecto','fase','Ejecución','estado','En curso')::text, now()-interval '1 day','BISE,@PRJ-V'||g from generate_series(${Math.floor(hay / 20) + 1},${Math.floor(n / 20)}) g on conflict do nothing;
      insert into public.registros(lista,id,datos,actualizado,area)
      select l, pre||g, 'p1.'||json_build_object('id',pre||g,'ini','PRJ-V'||(1+g%${Math.floor(n / 20)}),'nombre','Elemento '||g,'desc','Elemento sintético '||g,'fecha','2026-12-01','completado',false,'fase','Ejecución','prob',3,'impacto',3,'estado','Abierto')::text, now()-interval '1 day','BISE,@PRJ-V'||(1+g%${Math.floor(n / 20)})
      from (values ('APIH_Hitos','HIT-V'),('APIH_Riesgos','RSG-V')) t(l,pre), generate_series(1,${Math.floor(nuevos * 0.475)}) s, lateral (select s+${Math.floor(hay / 2)} as g) x on conflict do nothing;
      set session_replication_role = origin; analyze public.registros;`);
    hay = n;
    const total = (await be.sql('select count(*)::int n from public.registros')).rows[0].n, m = { registros: total };
    const medir = async (k, f) => { try { const [ms, b] = await f(); m[k] = ms + ' ms · ' + Math.round(b / 1024) + ' KB'; if (ms > LIMITE[k]) { fallas++; console.log('FALLA ' + k + ': ' + ms + ' ms (límite ' + LIMITE[k] + ')'); } } catch (e) { fallas++; m[k] = 'ERROR ' + e.message.slice(0, 90); } };
    await medir('arranque', () => pedir('rpc/apih_arranque', { p_listas: L }));
    await medir('cambios', () => pedir('rpc/apih_cambios', { p_listas: L, p_desde: new Date().toISOString() }));
    await medir('marca', () => pedir('registros_v?select=actualizado&order=actualizado.desc&limit=1', null, { Prefer: 'count=exact' }));
    if (n <= 10000) { await medir('calculos', () => pedir('rpc/apih_calculos', {})); await medir('cielo', () => pedir('rpc/apih_cielo', {})); }
    console.log(JSON.stringify(m));
  }
  srv.close(); await be.cerrar(); process.exit(fallas ? 1 : 0);
})().catch(e => { console.error(e.message); process.exit(1); });
