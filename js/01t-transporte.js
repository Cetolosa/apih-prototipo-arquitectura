/* =====================================================================
   TRANSPORTE · lo propio del ambiente (APIH Prototipo): Supabase (PostgREST + RPC) y acceso con contraseña propia.
   Es el único archivo de la SPA que difiere entre el Prototipo y el Corporativo (junto con 10b-acceso.js);
   el resto de js/ es idéntico y lo comprueba tools/paridad (ver docs/paridad.md).
   ===================================================================== */
import { APIH_CONFIG, St, _nrm, esAdminReal } from './01-nucleo.js';

/* Esquema y mapeo de datos: los define 02-datos.js (común) y los entrega al cargar, con usarDatos() */
let ESQUEMA = {}, MapaDatos = null, DATOS_COL = null;
export function usarDatos(d) { ({ ESQUEMA, MapaDatos, DATOS_COL } = d); }

export const BACKEND = {
  nombre: 'Supabase', etiqueta: 'Servidor seguro · acceso individual',
  modo: c => (c.auth.provider === 'supabase' && c.supabase && c.supabase.url && c.supabase.anonKey ? 'supabase' : 'demo'),
  nuevo: c => new SupabaseService(c),
};

/* ==========================================================================
   Proveedor Supabase · acceso individual (correo corporativo + contraseña propia) y tabla `registros(lista, id, datos)`.
   `datos` = 'p1.' + JSON en texto. La autorización se hace cumplir en el servidor (RLS, disparador y comandos RPC).
   ========================================================================== */
export const SB = {
  KEY: 'APIH_SB', sess: null,
  restore() {
    for (const st of [sessionStorage, localStorage]) { try { const j = st.getItem(SB.KEY); if (j) { SB.sess = JSON.parse(j); SB.sess._st = st === localStorage ? 'l' : 's'; return; } } catch (e) { } }
  },
  persist() { if (!SB.sess) return; const { _st, ...s } = SB.sess; try { (_st === 'l' ? localStorage : sessionStorage).setItem(SB.KEY, JSON.stringify(s)); } catch (e) { } },
  clear() { SB.sess = null; try { sessionStorage.removeItem(SB.KEY); localStorage.removeItem(SB.KEY); } catch (e) { } },
  get cfg() { return APIH_CONFIG.supabase || {}; },
  async _auth(grant, body) {
    const r = await fetch(SB.cfg.url + '/auth/v1/token?grant_type=' + grant, { method: 'POST', headers: { apikey: SB.cfg.anonKey, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    const j = await r.json().catch(() => ({}));
    if (!r.ok) { const e = new Error(j.error_description || j.msg || j.message || ('HTTP ' + r.status)); e.status = r.status; e.code = j.error_code || j.error; throw e; }
    return j;
  },
  async token() {
    if (!SB.sess) throw new Error('Sesión no iniciada');
    if (SB.sess.exp - 60 < Date.now() / 1000) await SB.refrescar();
    return SB.sess.access;
  },
  /* una sola renovación a la vez: el refresh token rota y dos llamadas simultáneas invalidarían la sesión */
  refrescar() {
    if (SB._rp) return SB._rp;
    SB._rp = (async () => {
      try { const j = await SB._auth('refresh_token', { refresh_token: SB.sess.refresh }); SB.sess.access = j.access_token; SB.sess.refresh = j.refresh_token || SB.sess.refresh; SB.sess.exp = Math.floor(Date.now() / 1000) + (j.expires_in || 3600); SB.persist(); }
      catch (e) { if (e.status === 400 || e.status === 401 || e.status === 403) { SB.clear(); SBLogin.show('Tu sesión expiró. Ingresa nuevamente.'); throw new Error('Sesión expirada'); } throw new Error('Sin conexión para renovar la sesión'); }
      finally { SB._rp = null; }
    })();
    return SB._rp;
  },
  logout() { SB.clear(); }
};

export const SBLogin = {};

/* ---- AuthService · Supabase Auth (correo corporativo + contraseña propia) ---- */
export const AuthService = {
  get cfg() { return APIH_CONFIG.auth; },
  get provider() { return this.cfg.provider || 'none'; },
  get needsLogin() { return this.provider === 'supabase' && !SB.sess; },
  user() {
    if (this.provider !== 'supabase' || !SB.sess) return null;
    const e = SB.sess.email;
    return { name: e.split('@')[0].split(/[._-]/).map(s => s.charAt(0).toUpperCase() + s.slice(1)).join(' '), email: e };
  },
  async init() {
    if (this.provider !== 'supabase') return;
    if (!(SB.cfg.url && SB.cfg.anonKey)) throw new Error('supabase.url / supabase.anonKey vacíos');
    if (/type=signup/.test(location.hash)) {   // llegada desde el correo de confirmación de cuenta: la persona ya queda con sesión
      try {
        const q = new URLSearchParams(location.hash.slice(1)), tk = q.get('access_token'), rf = q.get('refresh_token'), pl = JSON.parse(atob(tk.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')));
        if (tk && rf && tk.split('.').length === 3 && String(pl.email || '')) { SB.sess = { email: String(pl.email).toLowerCase(), access: tk, refresh: rf, exp: Math.floor(Date.now() / 1000) + (+q.get('expires_in') || 3600), _st: 's' }; SB.persist(); }
      } catch (e) { }
      history.replaceState(null, '', location.pathname + location.search);
    }
    if (/type=recovery/.test(location.hash)) SB.clear(); else SB.restore();
    if (!SB.sess) SBLogin.show();
  },
  getToken() { return this.provider === 'supabase' ? SB.token() : null; },
  async login() { SBLogin.show(); throw new Error('Ingresa tus datos en la ventana de acceso'); },
  async logout() { SB.logout(); }
};

/* ---- Servicio de datos ---- */
const ENT_DE = { APIH_Proyectos: 'projects', APIH_Propuestas: 'proposals', APIH_Riesgos: 'risks', APIH_Hitos: 'milestones', APIH_Decisiones: 'decisions', APIH_Compromisos: 'commitments', APIH_Cambios: 'changes', APIH_Bitacora: 'audit' };
const DIFERIBLES = ['risks', 'milestones', 'decisions', 'commitments', 'changes'];   // con lectura por página no viajan en el arranque: la pantalla las pide cuando las usa
const LECTURAS = new Set(['apih_finanzas', 'apih_tenedores_cartera', 'apih_iniciativas_de', 'apih_inicio', 'apih_pantalla_capacidad', 'apih_pantalla_hojaruta', 'apih_pantalla_analisis', 'apih_pantalla_resumen', 'apih_contadores', 'apih_responsables', 'apih_lista_ficha', 'apih_lista_registros', 'apih_lista_hitos', 'apih_lista_bitacora', 'apih_lista_riesgos', 'apih_lista_decisiones', 'apih_lista_cambios', 'apih_lista_compromisos', 'apih_lista_iniciativas', 'apih_lista_portafolio', 'apih_lista_tablero', 'apih_lista_cronograma', 'apih_lista_roadmap', 'apih_lista_calendario', 'apih_contexto', 'apih_usuarios', 'apih_personas', 'apih_calculos', 'apih_cielo', 'apih_trabajo', 'apih_defaults', 'apih_arranque', 'apih_cambios', 'apih_ver_como', 'apih_etapas', 'apih_pres_evaluar']);
const VERSIONADOS = /^(cfg|eventos|pres|ptpl|ptema)$|^(psnap|cfgU):/;   // ajustes que no se reemplazan sin la versión leída
export class SupabaseService {
  constructor(cfg) {
    this.cfg = cfg;
    this.ids = {};                       // ent -> { id: id del registro }
    Object.keys(ESQUEMA).forEach(e => this.ids[e] = {}); this.ids.settings = {}; this.ids.roles = {};
  }
  get mode() { return 'supabase'; }
  /* Lecturas por página y por pantalla: solo si la base las tiene (apih_arranque lo avisa); si no, todo se calcula con las listas completas */
  get paginas() { return !!this._paginas; }
  inicio(p_filtros) { return this.rpc('apih_inicio', { p_filtros }); }
  finanzas(p_ids, p_grupo) { return this.rpc('apih_finanzas', { p_ids, p_grupo }); }
  contadores(p_filtros) { return this.rpc('apih_contadores', { p_filtros }); }
  responsables() { return this.rpc('apih_responsables', {}); }
  iniciativasDe(persona) { return this.rpc('apih_iniciativas_de', { p_filtros: { persona } }); }
  capacidad(p_filtros) { return this.rpc('apih_pantalla_capacidad', { p_filtros }); }
  hojaruta(p_filtros) { return this.rpc('apih_pantalla_hojaruta', { p_filtros }); }
  analisis(p_filtros) { return this.rpc('apih_pantalla_analisis', { p_filtros }); }
  resumenEj(p_filtros) { return this.rpc('apih_pantalla_resumen', { p_filtros }); }
  buscarIni(p_filtros) { return this.rpc('apih_lista_iniciativas', { p_filtros, p_limite: 20 }); }   // el servidor resuelve las tablas por página (apih_lista_*)
  /* Registros por código, ya con la misma forma que los de la carga completa: [{ coll, objeto, puedeEditar }] */
  _sueltos(r) { return r.filas.map(x => { const ent = ENT_DE[x.lista]; return { coll: ESQUEMA[ent].coll, objeto: MapaDatos.objOf(ent, { [this._idCol(ent)]: x.id, [DATOS_COL.n]: JSON.stringify(x.registro) }), puedeEditar: x.puedeEditar }; }); }
  async hijas(inis, desde) { const out = []; for (let k = 0; k < inis.length; k += 50) out.push(...this._sueltos(await this.rpc('apih_lista_ficha', { p_filtros: { inis: inis.slice(k, k + 50), desde }, p_cursor: null, p_limite: 1 }))); return out; }
  /* mis compromisos, también los de iniciativas que no lidero */
  async misCompromisos() {
    const ids = []; let cursor = null;
    do { const r = await this.rpc('apih_lista_compromisos', { p_filtros: { vista: 'debo', estado: '' }, p_cursor: cursor, p_limite: 100 }); ids.push(...r.filas.filter(x => x.src !== 'com').map(x => x.id)); cursor = r.cursor; } while (cursor);
    const out = []; for (let k = 0; k < ids.length; k += 200) out.push(...this._sueltos(await this.porCodigo(['APIH_Compromisos'], ids.slice(k, k + 200))));
    return out;
  }
  async ficha(ini) { return this._sueltos(await this.rpc('apih_lista_ficha', { p_filtros: { ini }, p_cursor: null, p_limite: 1 })); }
  /* Búsqueda global en el servidor: por inicio de palabra, con las lecturas de cada tabla; un código exacto se pide directo. Devuelve [{ t, id, l, s }] */
  async buscar(q) {
    const lee = (cmd, filtros) => this.rpc(cmd, { p_filtros: filtros, p_cursor: null, p_limite: 9 }).then(r => r.filas);
    const ini = x => ({ t: 'ini', id: x.id, l: x.registro.titulo, s: x.id + ' · ' + (x.registro.fase || '') }), risk = (id, x) => ({ t: 'risk', id, l: x.desc, s: id + ' · riesgo ' + (x.expo ?? (+x.prob || 0) * (+x.imp || 0)) });
    const hito = (id, x, de) => ({ t: 'hito', id, l: x.nombre, s: 'Hito' + (de ? ' · ' + de : '') }), dec = (id, x) => ({ t: 'dec', id, l: x.titulo, s: id + ' · decisión ' + (x.tipo || '') });
    const codigo = /^[a-z]+-?\d+$/i.test(q) ? this.porCodigo(['APIH_Proyectos', 'APIH_Propuestas', 'APIH_Riesgos', 'APIH_Hitos', 'APIH_Decisiones'], [...new Set([q, q.toUpperCase(), q.toLowerCase()])]) : null;
    const [exactos, is, rs, hs, ds] = await Promise.all([codigo, lee('apih_lista_portafolio', { q }), lee('apih_lista_riesgos', { q }), lee('apih_lista_hitos', { q }), lee('apih_lista_decisiones', { q, estado: '' })]);
    const de = { APIH_Proyectos: x => ini(x), APIH_Propuestas: x => ini(x), APIH_Riesgos: x => risk(x.id, x.registro), APIH_Hitos: x => hito(x.id, x.registro), APIH_Decisiones: x => dec(x.id, x.registro) };
    const todos = [...(exactos ? exactos.filas.map(x => de[x.lista](x)) : []), ...is.map(ini), ...rs.map(x => risk(x.id, x)), ...hs.map(x => hito(x.id, x, x.iniTitulo)), ...ds.map(x => dec(x.id, x))];
    return todos.filter((x, k) => todos.findIndex(y => y.t === x.t && y.id === x.id) === k);
  }
  porCodigo(listas, ids) { return this.rpc('apih_lista_registros', { p_filtros: { listas, ids }, p_cursor: null, p_limite: ids.length }); }   // solo lo visible de esos códigos
  get controlaCambios() { return true; }   // el servidor rechaza pisar lo que otra persona cambió
  get sb() { return this.cfg.supabase; }
  listName(ent) { return ent === 'settings' ? this.cfg.settingsList : ent === 'roles' ? (this.cfg.rolesList || 'APIH_Roles') : this.cfg[ESQUEMA[ent].cfg]; }
  /* --- API de dominio (lectura) --- */
  async _read(ent) {
    const items = await this.listItems(ent), idc = ESQUEMA[ent].cols.find(c => c.k === 'id');
    this.ids[ent] = {};
    return items.map(it => { const o = MapaDatos.objOf(ent, it.f); this.ids[ent][o.id] = it.spid; return o; })
      .filter(o => o.id || ent === 'committees');
  }
  getProjects() { return this._read('projects'); }
  async getProject(id) {
    return (await this.getProjects()).find(p => p.id === id) || null;
  }
  getProposals() { return this._read('proposals'); }
  getRisks() { return this._read('risks'); }
  getMilestones() { return this._read('milestones'); }
  getDecisions() { return this._read('decisions'); }
  getCommitments() { return this._read('commitments'); }
  getChanges() { return this._read('changes'); }
  getNotes() { return this._read('notes'); }
  getDocs() { return this._read('docs'); }
  getAudit() { return this._read('audit'); }
  getCommittees() { return this._read('committees'); }
  async _leerAjustes() {
    const items = await this.listItems('settings'), out = {}; this.ids.settings = {}; this.ids.roles = {};
    const raw = {}; items.forEach(it => { const k = it.f.Title; if (!k) return; this.ids.settings[k] = it.spid; raw[k] = it.f[DATOS_COL.n]; });
    const ver = {}; items.forEach(it => { if (VERSIONADOS.test(it.f.Title)) ver[it.f.Title] = (this.ver || {})['settings:' + it.f.Title] || ''; });
    out._ver = ver;
    Object.keys(raw).forEach(k => { if (/#\d+$/.test(k)) return; try { let v = JSON.parse(raw[k]); if (v && v.__chunks) { let s = ''; for (let n = 1; n <= v.__chunks; n++) s += raw[k + '#' + n] || ''; v = JSON.parse(s); } out[k] = v; } catch (e) { } });
    return out;
  }

  /* Escritura: la configuración la valida y escribe el servidor (apih_guardar_ajuste, única vía); todo registro de negocio, sus comandos (cmdServidor).
     La SPA no escribe tablas: no hay altas, cambios ni bajas genéricas. */
  /* `ver` = versiones de las filas tal como se leyeron los datos que están en pantalla (viaja con ellos, en St.vAj): si alguien guardó después (otra
     persona u otra pestaña), el servidor responde conflicto (409). Los contadores (seq) no la llevan: solo suben. */
  async _guardarAjuste(k, v, ver) {
    const args = { p_clave: k, p_valor: v };
    if (ver && VERSIONADOS.test(k)) {
      const duda = (this.dudas || (this.dudas = new Map())).get(k);
      if (duda !== undefined) {   // no se supo si el guardado anterior entró: si la fila quedó como se envió, su versión es la propia
        const fila = (await this.listItems('settings')).find(it => it.spid === k);
        if (fila && fila.f[DATOS_COL.n] === duda) ver[k] = (this.ver || {})['settings:' + k] || '';
        this.dudas.delete(k);
      }
      args.p_version = ver[k] || '';
    }
    try { const r = await this.rpc('apih_guardar_ajuste', args); if (ver && r && r.version) ver[k] = r.version; }
    catch (e) { if (args.p_version !== undefined && e.status !== 409) this.dudas.set(k, JSON.stringify(v)); throw e; }
  }

  _idCol(ent) { return ent === 'settings' || ent === 'roles' ? 'Title' : ESQUEMA[ent].key; }
  async _rest(path, opt = {}, tries = 3) {
    const lectura = !opt.method || opt.method === 'GET' || opt.lectura, dudoso = () => Object.assign(new Error('No se pudo confirmar si se guardó: revisa antes de repetirlo'), { incierto: true });   // una escritura no se repite sola: pudo haberse aplicado
    const mk = async () => Object.assign({ apikey: this.sb.anonKey, Authorization: 'Bearer ' + await SB.token(), 'Content-Type': 'application/json' }, opt.headers || {});
    let h = await mk(), res, ref = false;
    for (let n = 0; n < tries; n++) {
      const ac = new AbortController(), to = setTimeout(() => ac.abort(), 30000);
      try { res = await fetch(this.sb.url + '/rest/v1/' + path, { method: opt.method || 'GET', headers: h, body: opt.body, signal: ac.signal }); }
      catch (e) { clearTimeout(to); if (lectura && n < tries - 1) { await new Promise(r => setTimeout(r, 800 * (n + 1))); continue; } if (!lectura) throw dudoso(); throw new Error(e.name === 'AbortError' ? 'El servidor tardó demasiado en responder' : 'Sin conexión con el servidor'); }
      clearTimeout(to);
      if (res.status === 401 && !ref) { ref = true; try { await SB.refrescar(); h = await mk(); n--; continue; } catch (e) { throw e; } }
      if (res.status === 429 || (lectura && [502, 503, 504].includes(res.status))) { await new Promise(r => setTimeout(r, 800 * (n + 1))); continue; }
      break;
    }
    if (!lectura && [502, 503, 504].includes(res.status)) throw dudoso();
    if (!res.ok) { let m = '', campo = ''; try { const j = await res.json(); m = j.message || j.hint || ''; campo = (j.message && j.hint) || ''; } catch (e) { } const err = new Error('HTTP ' + res.status + (m ? ' · ' + m : '')); err.status = res.status; if (/operación ya se había guardado/.test(m)) err.yaGuardado = true; if (/^APIH:/.test(m)) { err.detalle = m.replace(/^APIH:\s*/, ''); if (campo) err.campo = campo; } if ((res.status === 401 || res.status === 403) && !err.detalle) err.message = 'Sin permiso para esta acción en el servidor (' + res.status + ')'; throw err; }
    if (res.status === 204) return { data: null, res };
    const t = await res.text(); return { data: t ? JSON.parse(t) : null, res };
  }
  /* Permisos y directorio: los entrega el servidor (apih_contexto / apih_personas); la interfaz solo los lee */
  async contexto() { return (await this.rpc('apih_contexto', {})) || null; }
  async usuarios() { return (await this.rpc('apih_usuarios', {})) || []; }
  async personas() { return (await this.rpc('apih_personas', {})) || []; }
  async calculos() { return (await this.rpc('apih_calculos', {})) || { hoy: '', ini: {}, hitos: {}, riesgos: {}, hallazgos: [], puntajes: {}, evm: {}, sem: {}, cambios: {}, capacidad: null, personas: [], mision: {}, notif: null, resumen: null }; }
  async verComo(correo) { return await this.rpc('apih_ver_como', { p_email: correo || null }); }
  /* cálculos, cocina y «Mi trabajo» en una sola consulta: el servidor calcula la base una vez */
  /* Arranque en una sola consulta: las filas quedan en espera y listItems() las consume. Con las listas ya leídas, solo viajan las filas que cambiaron */
  async arranque(ents) {
    const nombres = ents.map(e => this.listName(e)), difer = DIFERIBLES.filter(e => ents.includes(e)).map(e => this.listName(e)), sin = () => nombres.filter(n => !difer.includes(n));
    let viajan = this._paginas ? sin() : nombres, d = await this._cambios(viajan).catch(() => null);
    if (!d) {   // la marca «~» pide dejar fuera esa lista; una base sin lectura por página la ignora y entrega todo
      d = await this.rpc('apih_arranque', { p_listas: nombres.concat(difer.map(n => '~' + n)) });
      this._paginas = !!d.paginas; viajan = this._paginas ? sin() : nombres;
    }
    const pre = {};
    viajan.forEach(n => pre[n] = []); d.filas.forEach(r => pre[r.lista].push(r)); this.pre = pre;
    if (!d.delta) this.completa = Date.now();
    this.desde = d.filas.reduce((m, r) => r.actualizado && (!m || Date.parse(r.actualizado) > Date.parse(m)) ? r.actualizado : m, d.delta ? this.desde : null);
    this.quien = JSON.stringify(d.contexto);
    return d;
  }
  /* null = hace falta la lectura completa: primera vez, hace más de 10 min, cambió quién mira o apareció un registro que no está en la copia */
  async _cambios(nombres) {
    const c = this.copia;
    if (!this.desde || !c || !nombres.every(n => c[n]) || Date.now() - this.completa > 600000) return null;
    const d = await this.rpc('apih_cambios', { p_listas: nombres, p_desde: this.desde });
    if (JSON.stringify(d.contexto) !== this.quien) return null;
    const nuevas = new Map(d.filas.map(r => [r.lista + '|' + r.id, r])), filas = [];
    for (const n of nombres) for (const [id, edita] of d.ids[n] || []) {
      const r = nuevas.get(n + '|' + id) || c[n].get(id);
      if (!r) return null;
      filas.push(Object.assign({}, r, { lista: n, puede_editar: edita }));
    }
    return Object.assign(d, { filas, delta: true });
  }
  async listItems(ent) {
    const l = encodeURIComponent(this.listName(ent)), idc = this._idCol(ent), out = [], PAGE = 1000;
    const nombre = this.listName(ent), pre = this.pre && this.pre[nombre], leidas = new Map(); if (pre) delete this.pre[nombre];
    for (let off = 0; ; off += PAGE) {
      const { data } = pre ? { data: pre } : await this._rest('registros_v?select=id,datos,actualizado,puede_editar&lista=eq.' + l + '&order=id&limit=' + PAGE + '&offset=' + off);
      for (const r of data || []) {
        let txt;
        if (String(r.datos).startsWith('p1.')) txt = r.datos.slice(3);
        else throw new Error('«' + r.id + '» tiene un formato antiguo (cifrado) y no se puede leer. Avisa al administrador.');
        (this.ver = this.ver || {})[ent + ':' + r.id] = r.actualizado || null; (this.edit = this.edit || new Map()).set(r.id, !!r.puede_editar);
        out.push({ spid: r.id, f: { [idc]: r.id, [DATOS_COL.n]: txt } }); leidas.set(r.id, r);
      }
      if (pre || !data || data.length < PAGE) break;
    }
    (this.copia = this.copia || {})[nombre] = leidas;   // copia de lo leído: base para traer después solo lo que cambie
    return out;
  }
  async stamp() {
    const { data, res } = await this._rest('registros_v?select=actualizado&order=actualizado.desc&limit=1', { headers: { Prefer: 'count=exact' } });
    const cr = res.headers.get('Content-Range') || '', n = cr.split('/')[1] || '?';
    return ((data && data[0] && data[0].actualizado) || '0') + '|' + n;
  }
  /* Comandos del servidor (funciones RPC): la lógica transaccional vive en la base, no en el navegador */
  /* Cada escritura lleva un identificador de operación: el servidor las atiende de a una y no aplica dos veces la misma.
     Si no se supo el resultado, el identificador se conserva para que repetir el mismo envío no duplique nada. */
  async rpc(nombre, args) {
    const body = JSON.stringify(args || {}), lectura = LECTURAS.has(nombre), k = nombre + body, ops = this.ops || (this.ops = new Map());
    if (!lectura && !ops.has(k)) ops.set(k, Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 12));
    try {
      const { data } = await this._rest('rpc/' + nombre, { method: 'POST', body, lectura, headers: lectura ? undefined : { 'x-apih-op': ops.get(k) } });
      ops.delete(k); return data;
    } catch (e) { if (!e.incierto) ops.delete(k); throw e; }
  }
  /* Configuración por alcance: cada persona guarda sus preferencias en su propio registro «cfgU:<correo>» (el servidor solo deja escribirlo a su dueño o al admin). */
  _emailPropio() { const u = typeof AuthService !== 'undefined' && AuthService.user && AuthService.user(); return _nrm(u && (u.email || u.username)); }
  _cfgUKey(nombre) {
    const u = (typeof St !== 'undefined' && St && St.usuarios || []).find(x => _nrm(x.n) === _nrm(nombre)), mio = this._emailPropio();
    const correo = _nrm(u && u.correo) || (typeof St !== 'undefined' && St && St.cfg && _nrm(St.cfg.usuario) === _nrm(nombre) ? mio : '');
    return 'cfgU:' + (correo || '~' + _nrm(nombre));
  }
  async getSettings() {
    const out = await this._leerAjustes(), m = Object.assign({}, out.cfgU || {}); this._cfgUsig = {};
    Object.keys(out).forEach(k => { if (!k.startsWith('cfgU:')) return; const r = out[k]; delete out[k]; if (r && r.n) { m[r.n] = r.v; this._cfgUsig[r.n] = JSON.stringify(r.v); } });
    out.cfgU = m; return out;
  }
  async saveSetting(k, v, ver) {
    if (k !== 'cfgU') return this._guardarAjuste(k, v, ver);
    const mio = 'cfgU:' + this._emailPropio();
    for (const [nombre, val] of Object.entries(v || {})) {
      const sig = JSON.stringify(val); if ((this._cfgUsig || {})[nombre] === sig) continue;
      const key = this._cfgUKey(nombre); if (key !== mio && !esAdminReal()) continue;   // la preferencia de otra persona solo la escribe el admin
      await this._guardarAjuste(key, { n: nombre, v: val }, ver); (this._cfgUsig = this._cfgUsig || {})[nombre] = sig;
    }
  }
}

/* Nombres comunes con el Corporativo: la sesión y la pantalla de acceso (sus pantallas se completan en 10b-acceso.js) */
export const Sesion = SB;
export const PantallaAcceso = SBLogin;
