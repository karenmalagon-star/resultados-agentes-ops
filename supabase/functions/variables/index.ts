// ============================================================================
// Edge Function `variables` — Módulo de Variables (Sprint 1 + maqueta aprobada + dinero para Admin + auditoría v2, input 18)
// DISENO_TECNICO_VARIABLES.md §2, §3.2, §3.5, §5.4
//  · Se despliega con verify_jwt = false en el gateway y valida ELLA MISMA el
//    token contra Auth (auth.getUser); el rol sale SOLO de var_usuarios.
//  · Negar por defecto: cada acción lista sus roles. El dinero (acción `dinero`) solo para admin.
//  · Para equipo/auditoria la respuesta de la matriz se CONSTRUYE con lista
//    blanca y pasa por una aserción que falla cerrada (500 sin cuerpo).
//  · CORS: orígenes permitidos en app_config 'variables_origins' (JSON array);
//    default = GitHub Pages del proyecto.
// ============================================================================
import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const SURL = Deno.env.get("SUPABASE_URL")!;
const SR = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const DBH: Record<string, string> = { apikey: SR, Authorization: `Bearer ${SR}`, "Content-Type": "application/json" };
const DEFAULT_ORIGINS = ["https://karenmalagon-star.github.io"];
// Palabras que jamás pueden viajar a las pantallas de Equipo/Auditoría (spec §4, decisión 25).
const PROHIBIDO = /\$|pago|peso|factor|subtotal|multiplicador|liquidaci|techo|escalera|variable/i;

type Rol = "admin" | "auditoria" | "equipo";
interface Usuario { auth_uid: string; email: string; nombre: string; rol: Rol; activo: boolean; puede_configurar: boolean; }

// ---------- utilidades de acceso a datos (service role) ----------
async function getRows(path: string): Promise<any[]> {
  const r = await fetch(`${SURL}/rest/v1/${path}`, { headers: DBH });
  if (!r.ok) throw new Error(`db ${r.status}: ${await r.text()}`);
  return await r.json();
}
async function rpc(fn: string, body: unknown): Promise<any> {
  const r = await fetch(`${SURL}/rest/v1/rpc/${fn}`, { method: "POST", headers: DBH, body: JSON.stringify(body) });
  const t = await r.text();
  if (!r.ok) { let j: any = {}; try { j = JSON.parse(t); } catch (_) { j = { message: t }; } throw Object.assign(new Error(j.message || t), { pg: j.code, hint: j.hint }); }
  return t ? JSON.parse(t) : null;
}
async function insert(table: string, row: unknown, merge = false): Promise<any> {
  const h = { ...DBH, Prefer: merge ? "resolution=merge-duplicates,return=representation" : "return=representation" };
  const r = await fetch(`${SURL}/rest/v1/${table}`, { method: "POST", headers: h, body: JSON.stringify(row) });
  const t = await r.text();
  if (!r.ok) { let j: any = {}; try { j = JSON.parse(t); } catch (_) { j = { message: t }; } throw Object.assign(new Error(j.message || t), { pg: j.code }); }
  return t ? JSON.parse(t) : null;
}
async function cfg(key: string): Promise<string | null> {
  for (let i = 0; i < 3; i++) {
    try { const rows = await getRows(`app_config?key=eq.${encodeURIComponent(key)}&select=value`); return rows[0]?.value ?? null; }
    catch (_) { await new Promise((res) => setTimeout(res, 200 * (i + 1))); }
  }
  return null;
}
// ---------- evidencias de auditoría (bucket privado; solo el service role toca el storage) ----------
const BUCKET = "auditoria-evidencias";
const MIME_OK = new Set(["image/png", "image/jpeg", "image/webp", "image/gif", "application/pdf"]);
const MAX_BYTES = 10 * 1024 * 1024;
function rutaSegura(nombre: string): string { return nombre.normalize("NFKD").replace(/[^\w.\-]+/g, "_").replace(/_+/g, "_").slice(0, 80) || "archivo"; }
async function storagePut(ruta: string, bytes: Uint8Array, mime: string): Promise<void> {
  const r = await fetch(`${SURL}/storage/v1/object/${BUCKET}/${ruta.split("/").map(encodeURIComponent).join("/")}`, { method: "POST", headers: { apikey: SR, Authorization: `Bearer ${SR}`, "Content-Type": mime, "x-upsert": "false" }, body: new Blob([bytes], { type: mime }) });
  if (!r.ok) throw new Error(`storage ${r.status}: ${await r.text()}`);
}
async function storageFirmarVarios(rutas: string[], segundos = 3600): Promise<Record<string, string | null>> {   // una sola llamada para el informe
  const out: Record<string, string | null> = {};
  for (let i = 0; i < rutas.length; i += 500) {
    const lote = rutas.slice(i, i + 500);
    const r = await fetch(`${SURL}/storage/v1/object/sign/${BUCKET}`, { method: "POST", headers: DBH, body: JSON.stringify({ expiresIn: segundos, paths: lote }) });
    if (!r.ok) { for (const x of lote) out[x] = null; continue; }
    for (const s of await r.json()) out[s.path] = s.signedURL ? `${SURL}/storage/v1${s.signedURL}` : null;
  }
  return out;
}
function tipoPorBytes(b: Uint8Array): string | null {   // el mime declarado por el navegador no basta: se mira el contenido
  if (b.length > 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4E && b[3] === 0x47) return "image/png";
  if (b.length > 3 && b[0] === 0xFF && b[1] === 0xD8 && b[2] === 0xFF) return "image/jpeg";
  if (b.length > 6 && b[0] === 0x47 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x38) return "image/gif";
  if (b.length > 12 && b[0] === 0x52 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x46 && b[8] === 0x57 && b[9] === 0x45 && b[10] === 0x42 && b[11] === 0x50) return "image/webp";
  if (b.length > 5 && b[0] === 0x25 && b[1] === 0x50 && b[2] === 0x44 && b[3] === 0x46) return "application/pdf";
  return null;
}
async function storageFirmar(ruta: string, segundos = 3600): Promise<string> {
  const r = await fetch(`${SURL}/storage/v1/object/sign/${BUCKET}/${ruta.split("/").map(encodeURIComponent).join("/")}`, { method: "POST", headers: DBH, body: JSON.stringify({ expiresIn: segundos }) });
  if (!r.ok) throw new Error(`storage sign ${r.status}: ${await r.text()}`);
  const j = await r.json();
  return `${SURL}/storage/v1${j.signedURL}`;
}
const AUD_SELECT = "id,momento,orden,tienda,pais,celular,fecha_auditoria,fecha_gestion,descripcion,registrado_por,agent_id,agente:var_agente(nombre),tipo:var_error_tipo!var_auditoria_tipo_id_fkey(id,nombre,color),tipos:var_auditoria_tipo(tipo:var_error_tipo!var_auditoria_tipo_tipo_id_fkey(id,nombre,color)),medio:var_medio_gestion(id,nombre),adjuntos:var_auditoria_adjunto(id,ruta,nombre,mime,bytes,creado_en)";
function filaAud(e: any, nombres: Record<string, string>, conRuta = false) {
  return { id: e.id, momento: e.momento, orden: e.orden, tienda: e.tienda, pais: e.pais, celular: e.celular, fecha_auditoria: e.fecha_auditoria, fecha_gestion: e.fecha_gestion, descripcion: e.descripcion,
    agent_id: e.agent_id, agente: e.agente?.nombre || "", tipo: e.tipo ? { id: e.tipo.id, nombre: e.tipo.nombre, color: e.tipo.color } : null, registrado_por: nombres[e.registrado_por] || "", medio: e.medio?.nombre || "", medio_id: e.medio?.id ?? null,
    tipos: ((e.tipos || []).map((x: any) => x.tipo).filter(Boolean).length ? (e.tipos || []).map((x: any) => x.tipo).filter(Boolean) : (e.tipo ? [e.tipo] : [])).map((x: any) => ({ id: x.id, nombre: x.nombre, color: x.color })),
    adjuntos: (e.adjuntos || []).map((a: any) => ({ id: a.id, nombre: a.nombre, mime: a.mime, bytes: a.bytes, creado_en: a.creado_en, ...(conRuta ? { ruta: a.ruta } : {}) })) };
}
async function nombresUsuarios(): Promise<Record<string, string>> {
  const out: Record<string, string> = {};
  try { for (const u of await getRows(`var_usuarios?select=auth_uid,nombre`)) out[u.auth_uid] = u.nombre; } catch (_) { /* sin nombres */ }
  return out;
}

// Alivio de carga (17-dic-2026): la lista de orígenes se leía de la base en CADA petición (y en cada preflight); ahora se guarda
// 10 minutos en la memoria de la función. Si la lectura falla se conserva la última lista buena y se reintenta al minuto.
let ORIGENES: { t: number; v: string[] } | null = null;
async function origenes(): Promise<string[]> {
  const ahora = Date.now();
  if (ORIGENES && ahora - ORIGENES.t < 600_000) return ORIGENES.v;
  try {
    const rows = await getRows(`app_config?key=eq.variables_origins&select=value`);
    const a = JSON.parse(rows[0]?.value || "");
    if (Array.isArray(a) && a.length) { ORIGENES = { t: ahora, v: a.filter((x) => typeof x === "string") }; return ORIGENES.v; }
  } catch (_) { /* última buena o default */ }
  ORIGENES = { t: ahora - 540_000, v: ORIGENES ? ORIGENES.v : DEFAULT_ORIGINS };
  return ORIGENES.v;
}
function corsHeaders(origin: string, allowed: string[]): Record<string, string> {
  const ok = allowed.includes(origin);
  return {
    "access-control-allow-origin": ok ? origin : allowed[0],
    "access-control-allow-headers": "authorization, apikey, content-type, x-client-info",
    "access-control-allow-methods": "GET, POST, OPTIONS",
    "vary": "origin",
  };
}

// ---------- identidad ----------
async function getUser(token: string): Promise<{ id: string; email?: string } | null> {
  if (!token || token === SR) return null;
  const r = await fetch(`${SURL}/auth/v1/user`, { headers: { apikey: SR, Authorization: `Bearer ${token}` } });
  if (r.status >= 500) throw new Error(`auth ${r.status}`);   // Auth caído u ocupado: no es una sesión inválida
  if (!r.ok) return null;
  const u = await r.json();
  return u && typeof u.id === "string" && u.id ? u : null;   // la anon key no tiene "sub" → Auth responde 401
}
async function getUsuario(uid: string): Promise<Usuario | null> {
  const rows = await getRows(`var_usuarios?auth_uid=eq.${uid}&select=auth_uid,email,nombre,rol,activo,puede_configurar`);
  const u = rows[0];
  return u && u.activo ? u : null;
}

// ---------- proyección por lista blanca (equipo / auditoria) ----------
function proyectarMatriz(r: any): any {
  // metas de la persona cuando es nueva (046): solo números de metas, nada de dinero
  const mp = (x: any) => x ? ({ efectividad: x.efectividad ?? null, cancelacion: x.cancelacion ?? null, compuerta_ritmo: x.compuerta_ritmo ?? null }) : null;
  // metas de nuevos por cargo (para colorear el detalle por tienda): solo estos cargos y estas llaves
  const nvCargos = (c: any) => { const o: any = {}; for (const k of ["verificacion", "v_historica"]) if (c && c[k]) o[k] = { efectividad: c[k].efectividad ?? null, cancelacion: c[k].cancelacion ?? null };
    if (c && c.novedades) o.novedades = { solucion: c.novedades.solucion ?? null, gestion_acida: c.novedades.gestion_acida ?? null, gestiones_hora: c.novedades.gestiones_hora ?? null }; return o; };
  const cargo = (c: any) => ({
    cargo: c.cargo, medible: c.medible, dias: c.dias, gest: c.gest, conf: c.conf, canc: c.canc, reprog: c.reprog, horas: c.horas,
    efectividad_real: c.efectividad_real, efectividad_cumpl: c.efectividad_cumpl,
    cancelacion_real: c.cancelacion_real, cancelacion_cumpl: c.cancelacion_cumpl,
    ritmo: c.ritmo, compuerta: c.compuerta, general: c.general, dias_nuevo: c.dias_nuevo ?? 0, metas_p: mp(c.metas_p),
  });
  const dia = (d: any) => ({ fecha: d.fecha, estado: d.estado, turno: d.turno, gest: d.gest, conf: d.conf, canc: d.canc, reprog: d.reprog, horas: d.horas, ...(d.bloque ? { bloque: d.bloque } : {}) });
  const diaX = (x: any) => x ? ({ fecha: x.fecha, cargo: x.cargo, turno: x.turno, gest: x.gest, conf: x.conf, canc: x.canc, reprog: x.reprog, horas: x.horas,
    efectividad_real: x.efectividad_real, efectividad_cumpl: x.efectividad_cumpl, cancelacion_real: x.cancelacion_real, cancelacion_cumpl: x.cancelacion_cumpl,
    ritmo: x.ritmo, compuerta: x.compuerta, general: x.general, medible: x.medible, nuevo: x.nuevo === true, metas_p: mp(x.metas_p) }) : null;
  const aud = (a: any) => a ? ({ auditadas: a.auditadas, errores: a.errores, pct: a.pct, cumpl: a.cumpl }) : null;
  const lider = (l: any) => l ? ({ nombre: l.nombre, etiqueta: l.etiqueta }) : null;
  const metas: any = {};
  for (const k of Object.keys(r.metas || {})) metas[k] = { efectividad: r.metas[k].efectividad, cancelacion: r.metas[k].cancelacion, medible: r.metas[k].medible };
  const lideres: any = {};
  for (const k of Object.keys(r.lideres || {})) lideres[k] = lider(r.lideres[k]);
  const consolidar = (src: any) => {
    const out: any = {};
    for (const k of Object.keys(src || {})) {
      const c = src[k];
      out[k] = { gest: c.gest, conf: c.conf, canc: c.canc, efectividad_real: c.efectividad_real, efectividad_cumpl: c.efectividad_cumpl,
        cancelacion_real: c.cancelacion_real, cancelacion_cumpl: c.cancelacion_cumpl, ritmo: c.ritmo, compuerta: c.compuerta, compuerta_ritmo: c.compuerta_ritmo ?? null, general: c.general, lider: lider(c.lider) };
    }
    return out;
  };
  const cons = consolidar(r.consolidado);
  const consDia = consolidar(r.consolidado_dia);   // fila del líder en la tabla de Hoy / Día (012)
  return {
    mes: r.mes, hoy: r.hoy, desde: r.desde, hasta: r.hasta, dia: r.dia, estado: r.estado, compuerta_ritmo: r.compuerta_ritmo, auditoria_meta_pct: r.auditoria_meta_pct, asignaciones_hoy: r.asignaciones_hoy,
    nuevos: r.nuevos ? { dias: r.nuevos.dias, compuerta_ritmo: r.nuevos.compuerta_ritmo ?? null, auditoria_meta_pct: r.nuevos.auditoria_meta_pct ?? null, cargos: nvCargos(r.nuevos.cargos) } : null,   // metas de personas nuevas (046)
    metas, lideres,
    agentes: (r.agentes || []).map((a: any) => ({
      agent_id: a.agent_id, nombre: a.nombre, cargo_permanente: a.cargo_permanente, cargo_hoy: a.cargo_hoy, turno_hoy: a.turno_hoy, asignado_hasta: a.asignado_hasta,
      dia: diaX(a.dia), auditoria: aud(a.auditoria), errores: a.errores, tardes: a.tardes,
      nuevo: a.nuevo ? { desde: a.nuevo.desde, hasta: a.nuevo.hasta, dias_mes: a.nuevo.dias_mes, dias_nuevo: a.nuevo.dias_nuevo, auditoria: a.nuevo.auditoria === true } : null,
      dia_bloques: Array.isArray(a.dia_bloques) ? a.dia_bloques.map((x: any) => ({ ...diaX(x), bloque: x.bloque, desde_hh: x.desde_hh, hasta_hh: x.hasta_hh, vuelve_hh: x.vuelve_hh, desde_min: x.desde_min ?? null, hasta_min: x.hasta_min ?? null, vuelve_min: x.vuelve_min ?? null })) : null,   // dos cargos en la jornada (033)
      cargos: (a.cargos || []).map(cargo), dias: (a.dias || []).map(dia),
    })),
    consolidado: cons, consolidado_dia: consDia,
    // consolidado por líder con la regla del cierre (036): los agentes que firmó cada uno
    lideres_mes: !Array.isArray(r.lideres_mes) ? undefined : r.lideres_mes.map((l: any) => ({ nombre: l.nombre, etiqueta: l.etiqueta, gest: l.gest, conf: l.conf, canc: l.canc, efectividad_real: l.efectividad_real, efectividad_cumpl: l.efectividad_cumpl,
      cancelacion_real: l.cancelacion_real, cancelacion_cumpl: l.cancelacion_cumpl, ritmo: l.ritmo, compuerta: l.compuerta, compuerta_ritmo: l.compuerta_ritmo ?? null, general: l.general })),
    sin_asignar: (r.sin_asignar || []).map((s: any) => ({ agent_id: s.agent_id, fecha: s.fecha, gest: s.gest, estado: s.estado })),
  };
}

// "General" del líder = lo mismo que reconoce el cierre (037): 70 % bloque Operación + 30 % bloque Novedades; si un bloque no tiene
// resultados, el otro pesa 100 %. var_resumen_mes da general_operacion y var_novedades_mes da reconoce por líder.
function generalLideres(r: any, nov: any): void {
  if (!r || !Array.isArray(r.lideres_mes)) return;
  const num = (x: unknown, d: number) => (x == null || !Number.isFinite(Number(x)) ? d : Number(x));
  const bo = num(r.bloques_lider?.operacion, 0.7), bn = num(r.bloques_lider?.novedades, 0.3);
  const pl: Record<string, any> = {}; for (const x of (nov?.por_lider || [])) pl[x.lider_uid] = x;
  for (const l of r.lideres_mes) {
    const so = l.general_operacion == null ? null : Number(l.general_operacion);
    const sn = pl[l.lider_uid]?.reconoce == null ? null : Number(pl[l.lider_uid].reconoce);
    const po = so == null ? 0 : (sn == null || bo + bn === 0 ? 1 : bo / (bo + bn));
    const pn = sn == null ? 0 : 1 - po;
    l.general = so == null && sn == null ? null : Math.round(((so ?? 0) * po + (sn ?? 0) * pn) * 10) / 10;
  }
}

// Novedades (D-024/D-027): bloque aparte de var_novedades_mes; lista blanca sin dinero
function proyectarNovedades(n: any): any {
  const d = (x: any) => x ? ({ fecha: x.fecha, turno: x.turno, intentos: x.intentos, ordenes: x.ordenes, ordenes_sol: x.ordenes_sol, intentos_validos: x.intentos_validos, ordenes_acidas: x.ordenes_acidas,
    pendientes: x.pendientes, horas: x.horas, solucion_real: x.solucion_real, acida_real: x.acida_real, gest_h: x.gest_h, ...(x.nuevo === true ? { nuevo: true } : {}) }) : null;
  const mt = (x: any) => x ? ({ solucion: x.solucion ?? null, gestion_acida: x.gestion_acida ?? null, gestiones_hora: x.gestiones_hora ?? null }) : null;   // metas de personas nuevas (046)
  const m = (x: any) => x ? ({ ...d(x), dias: x.dias, intentos_cerrados: x.intentos_cerrados, sin_pais: x.sin_pais, solucion_cumpl: x.solucion_cumpl, acida_cumpl: x.acida_cumpl, gest_h_cumpl: x.gest_h_cumpl, general: x.general, dias_nuevo: x.dias_nuevo ?? 0, metas_p: mt(x.metas_p) }) : null;
  return { mes: n?.mes, hoy: n?.hoy, desde: n?.desde, hasta: n?.hasta, dia: n?.dia,
    metas: { solucion: n?.metas?.solucion, gestion_acida: n?.metas?.gestion_acida, gestiones_hora: n?.metas?.gestiones_hora }, metas_nuevos: mt(n?.metas_nuevos),
    agentes: (n?.agentes || []).map((a: any) => ({ agent_id: a.agent_id, nombre: a.nombre, dia: d(a.dia), mes: m(a.mes), dias: (a.dias || []).map(d) })),
    sin_puente: (n?.sin_puente || []).map((s: any) => ({ agent_id: s.agent_id, nombre: s.nombre })),
    sin_asignar: (n?.sin_asignar || []).map((s: any) => ({ agent_id: s.agent_id, nombre: s.nombre, fecha: s.fecha, intentos: s.intentos })) };
}

// ---------- Resumen del mes compartido (alivio de carga, 17-dic-2026) ----------
// Cada pestaña abierta en Resumen pedía el cálculo completo del mes cada minuto (var_resumen_mes + var_novedades_mes, 1 a 8 s de base
// cada vez). Ahora el resultado se guarda 50 s en la memoria de la función y lo comparten todas las personas que piden lo mismo
// (mismo mes, día y rango); las peticiones simultáneas esperan el mismo cálculo en vez de lanzar otro. Se guarda el resultado
// completo y la lista blanca por rol se aplica en cada respuesta, igual que antes. Cualquier acción que escribe vacía la memoria.
const MATRIZ_TTL = 50_000;
type MatrizDatos = { r: any; nov: any; novErr: boolean };
const matrizMem = new Map<string, { t: number; p: Promise<MatrizDatos> }>();
function matrizDatos(args: { p_mes: string; p_dia: string | null; p_desde: string | null; p_hasta: string | null }, fresco: boolean): Promise<MatrizDatos> {
  const k = JSON.stringify(args), ahora = Date.now();
  const c = matrizMem.get(k);
  if (c && !fresco && ahora - c.t < MATRIZ_TTL) return c.p;
  for (const [kk, v] of matrizMem) if (ahora - v.t >= MATRIZ_TTL) matrizMem.delete(kk);
  const ent = { t: ahora, p: null as unknown as Promise<MatrizDatos> };
  ent.p = (async () => {
    const r = await rpc("var_resumen_mes", args);
    let nov: any = null; let novErr = false;
    try { nov = await rpc("var_novedades_mes", args); } catch (e) { novErr = true; console.error("novedades:", (e as Error)?.message); }
    generalLideres(r, nov);
    if (novErr) ent.t = Date.now() - MATRIZ_TTL + 15_000;   // sin Novedades: se reintenta a los 15 s
    return { r, nov, novErr };
  })();
  ent.p.catch(() => { if (matrizMem.get(k) === ent) matrizMem.delete(k); });   // un fallo no se guarda
  matrizMem.set(k, ent);
  return ent.p;
}
// Acciones que solo leen; cualquier otra vacía el Resumen guardado al terminar (una acción que falte aquí solo cuesta un cálculo de más).
const SOLO_LECTURA = new Set(["yo", "matriz", "errores", "ordenes", "tiendas_agentes", "roster", "tiendas_pais", "tiendas", "asignaciones", "orden_contacto", "tipos_error",
  "adjunto_url", "errores_dia", "informe", "nov_sin_gestion", "persona_correo", "personas_historico", "nov_sin_enlazar", "errores_mes", "lideres_semana", "lider_ausencias",
  "puntualidad_mes", "medios", "aud_tablero", "aud_detalle", "dinero", "usuarios", "agentes", "config_get"]);

const MES_RE = /^\d{4}-(0[1-9]|1[0-2])$/;
const FECHA_RE = /^\d{4}-\d{2}-\d{2}$/;
const fechaOk = (x: unknown): x is string => typeof x === "string" && FECHA_RE.test(x) && !isNaN(Date.parse(x)) && new Date(x).toISOString().slice(0, 10) === x;   // fecha real (no 2026-13-45)
// Hora exacta del segundo cargo (044): "07:10" <-> 430 (minutos desde la medianoche).
const minDe = (x: unknown): number | null => { const m = typeof x === "string" ? /^([01]?\d|2[0-3]):([0-5]\d)$/.exec(x.trim()) : null; return m ? Number(m[1]) * 60 + Number(m[2]) : null; };
const minTxt = (m: number | null | undefined): string => m == null ? "" : `${String(Math.floor(m / 60)).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
// minutos de una fila guardada: los exactos si existen; si no, sus medias horas (registros anteriores a la 044 y réplicas)
const minFila = (min: number | null | undefined, hh: number | null | undefined): number | null => min != null ? min : (hh != null ? hh * 30 : null);
const AUSENCIAS = new Set(["ausencia", "incapacidad", "vacaciones"]);
const ESTADOS = new Set(["verificacion", "v_historica", "novedades", "agente_whatsapp", "apoyo", "ausencia", "incapacidad", "vacaciones"]);
const PERMANENTES = ["verificacion", "v_historica", "novedades", "agente_whatsapp"];
const COLORES = new Set(["rojo", "amarillo", "verde"]);
function filtrosAud(body: any) {
  const txt = (v: any, n: number) => (typeof v === "string" && v.trim()) ? v.trim().slice(0, n) : null;
  const color = txt(body.color, 10);
  return { p_pais: txt(body.pais, 60), p_agent_id: txt(body.agent_id, 80), p_color: color && COLORES.has(color) ? color : null, p_tienda: txt(body.tienda, 200), p_medio_id: Number.isInteger(Number(body.medio_id)) && Number(body.medio_id) > 0 ? Number(body.medio_id) : null };
}

Deno.serve(async (req: Request) => {
  const origin = req.headers.get("origin") || "";
  const allowed = await origenes();
  const CORS = corsHeaders(origin, allowed);
  const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { ...CORS, "content-type": "application/json" } });
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });

  // 1) credencial
  const auth = req.headers.get("authorization") || "";
  const token = auth.toLowerCase().startsWith("bearer ") ? auth.slice(7).trim() : "";
  let user: { id: string; email?: string } | null = null; let yo0: Usuario | null = null;
  try { user = await getUser(token); if (user) yo0 = await getUsuario(user.id); }
  catch (e) { console.error("identidad:", (e as Error)?.message); return json({ error: "el servidor está ocupado" }, 503); }
  if (!user) return json({ error: "no autenticado" }, 401);
  const yo = yo0;
  if (!yo) return json({ error: "sin acceso: pide a un administrador que active tu usuario" }, 403);

  // 2) acción
  let body: any = {};
  if (req.method === "POST") body = await req.json().catch(() => ({}));
  else { const u = new URL(req.url); u.searchParams.forEach((v, k) => { body[k] = v; }); }
  const action = String(body.action || "");
  const permitido = (...roles: Rol[]) => roles.includes(yo.rol);
  const negar = () => json({ error: "acción no permitida para tu rol" }, 403);
  const uid = yo.auth_uid;

  try {
    switch (action) {
      case "yo":
        return json({ ok: true, auth_uid: uid, nombre: yo.nombre, rol: yo.rol, email: yo.email, puede_configurar: yo.puede_configurar, hoy: (await rpc("var_hoy_col", {})) });

      case "matriz": {
        const mes = String(body.mes || "");
        if (!MES_RE.test(mes)) return json({ error: "mes inválido (YYYY-MM)" }, 400);
        const dia = fechaOk(body.dia) && body.dia.slice(0, 7) === mes ? body.dia : null;   // el día debe estar dentro del mes
        const desde = fechaOk(body.desde) ? body.desde : null;   // filtro de fechas de la tabla mensual
        const hasta = fechaOk(body.hasta) ? body.hasta : null;
        // Vista normal (mes, sin día ni rango): se lee lo que la base ya tiene guardado (041). La base lo recalcula cuando llega
        // información (cron cada 10 min) o cuando alguien guarda un cambio; aquí no se calcula nada salvo que esté desactualizado.
        // Con día o rango: cálculo al pedirlo, compartido 50 s en memoria.
        let r: any, nov: any, novErr: boolean, calculado_en: string | null = null;
        if (!dia && !desde && !hasta) {
          const g = await rpc("var_resumen_leer", { p_mes: `${mes}-01` });
          r = g.resumen; nov = g.novedades; novErr = g.novedades_error === true; calculado_en = g.calculado_en || null;
          generalLideres(r, nov);
        } else {
          ({ r, nov, novErr } = await matrizDatos({ p_mes: `${mes}-01`, p_dia: dia, p_desde: desde, p_hasta: hasta }, body.fresco === true));
        }
        if (permitido("admin")) return json({ ok: true, ...r, novedades: nov, novedades_error: novErr, calculado_en });
        const p = proyectarMatriz(r); p.novedades = nov ? proyectarNovedades(nov) : null; p.novedades_error = novErr; p.calculado_en = calculado_en;
        const s = JSON.stringify(p);
        if (PROHIBIDO.test(s)) { console.error("proyeccion: palabra prohibida detectada; se responde 500 sin cuerpo"); return new Response(null, { status: 500, headers: CORS }); }
        return new Response(JSON.stringify({ ok: true, ...p }), { status: 200, headers: { ...CORS, "content-type": "application/json" } });
      }

      case "errores": {   // pop-up: errores de auditoría nuevos desde un id
        const desde = Number.isSafeInteger(Number(body.desde)) && Number(body.desde) >= 0 ? Number(body.desde) : 0;
        const desdeTs = typeof body.desde_ts === "string" && /^\d{4}-\d{2}-\d{2}T[\d:.]+Z$/.test(body.desde_ts) ? body.desde_ts : null;   // registros a los que se agregó un tipo (025)
        const filtro = desdeTs ? `or=(id.gt.${desde},actualizado_en.gt.${encodeURIComponent(desdeTs)})` : `id=gt.${desde}`;
        const rows = await getRows(`var_auditoria?${filtro}&anulado_por=is.null&select=id,momento,actualizado_en,orden,tienda,pais,descripcion,agente:var_agente(nombre),tipo:var_error_tipo!var_auditoria_tipo_id_fkey(nombre,color),tipos:var_auditoria_tipo(tipo:var_error_tipo!var_auditoria_tipo_tipo_id_fkey(nombre,color))&order=id.asc&limit=50`);
        return json({ ok: true, errores: rows.map((e: any) => { const ts = (e.tipos || []).map((x: any) => x.tipo).filter(Boolean); return { id: e.id, momento: e.momento, actualizado_en: e.actualizado_en, orden: e.orden, tienda: e.tienda, pais: e.pais, descripcion: e.descripcion, agente: e.agente?.nombre || "", tipo: ts.length ? ts.map((x: any) => x.nombre).join(" · ") : (e.tipo?.nombre || ""), color: e.tipo?.color || "", tipos: ts.map((x: any) => ({ nombre: x.nombre, color: x.color })) }; }) });
      }

      case "ordenes": {         // el "ojo": órdenes gestionadas por un agente en un rango (todos los roles)
        const agent_id = String(body.agent_id || ""); const desde = String(body.desde || ""); const hasta = String(body.hasta || "");
        if (!agent_id || !fechaOk(desde) || !fechaOk(hasta) || desde > hasta) return json({ error: "datos inválidos" }, 400);
        const tienda = typeof body.tienda === "string" && body.tienda ? String(body.tienda).slice(0, 200) : null;
        const r = await rpc("var_ordenes_agente", { p_agent_id: agent_id, p_desde: desde, p_hasta: hasta, p_tienda: tienda });
        return json({ ok: true, agent_id, desde, hasta, tienda, total: r.total, conf: r.conf, canc: r.canc, reprog: r.reprog,
          ordenes: (r.ordenes || []).map((o: any) => ({ orden: o.orden, celular: o.celular, tipo: o.tipo, fecha: o.fecha, hora: o.hora, motivo: o.motivo, nota: o.nota, tienda: o.tienda })) });
      }
      case "tiendas_agentes": {  // pestañas Efectividad/Cancelación/Gestiones: enteros por agente × tienda (todos los roles)
        const desde = String(body.desde || ""); const hasta = String(body.hasta || "");
        if (!fechaOk(desde) || !fechaOk(hasta) || desde > hasta) return json({ error: "datos inválidos" }, 400);
        const agente = typeof body.agent_id === "string" && body.agent_id ? String(body.agent_id) : null;   // pop-up de un agente
        const r = await rpc("var_tiendas_agentes", { p_desde: desde, p_hasta: hasta, p_agent_id: agente });
        return json({ ok: true, desde, hasta, agentes: (r.agentes || []).map((a: any) => ({ agent_id: a.agent_id, nombre: a.nombre, cargo_permanente: a.cargo_permanente,
          total: { gest: a.total.gest, conf: a.total.conf, canc: a.total.canc, reprog: a.total.reprog },
          tiendas: (a.tiendas || []).map((t: any) => ({ tienda: t.tienda, gest: t.gest, conf: t.conf, canc: t.canc, reprog: t.reprog })) })) });
      }
      case "roster": {          // personas activas; con fecha, solo las que estaban en el equipo ese día (ingreso/salida)
        const fecha = fechaOk(body.fecha) ? body.fecha : null;
        const ros: any[] = await rpc("var_roster", { p_fecha: fecha, p_incluir_salidos: body.incluir_salidos === true });
        if (!permitido("equipo", "admin")) for (const a of ros) { delete a.correo; delete a.sgn; }   // el correo (dato personal) solo a líderes y admin
        return json({ ok: true, agentes: ros });
      }
      case "tiendas_pais":      // países y tiendas del historial de gestiones (un país nuevo aparece solo)
        return json({ ok: true, paises: await rpc("var_tiendas_pais", {}) });

      case "tiendas":
        return json({ ok: true, tiendas: (await getRows(`v_tiendas?select=tienda&order=tienda.asc`)).map((t: any) => t.tienda) });

      case "asignaciones": {
        const fecha = String(body.fecha || "");
        if (!FECHA_RE.test(fecha)) return json({ error: "fecha inválida" }, 400);
        const rows = await getRows(`var_asignacion?vigente=is.true&fecha=eq.${fecha}&select=agent_id,turno,estado,es_na,lider_uid,replicada,creado_en,creado_por,revisada_por,revisada_en,bloque,desde_hh,hasta_hh,desde_min,hasta_min,lider:var_usuarios!var_asignacion_lider_uid_fkey(nombre)&order=agent_id.asc,bloque.asc`);
        const seg: Record<string, any> = {};   // segundo cargo del día (033), por agente
        for (const a of rows) if (a.bloque === 2) seg[a.agent_id] = a;
        // meta (028/029): réplica sin ajustes, réplica revisada (confirmada sin cambios) o último ajuste manual (quién y cuándo)
        const manuales = rows.filter((a: any) => !a.replicada);
        const ult = manuales.sort((a: any, b: any) => String(b.creado_en).localeCompare(String(a.creado_en)))[0];
        const rev = rows.filter((a: any) => a.replicada && a.revisada_en).sort((a: any, b: any) => String(b.revisada_en).localeCompare(String(a.revisada_en)))[0];
        const nombreDe = async (u: string | null) => u ? ((await getRows(`var_usuarios?auth_uid=eq.${u}&select=nombre`))[0]?.nombre || "") : "";
        const meta = { replicadas: rows.filter((a: any) => a.replicada && a.bloque !== 2).length, manuales: manuales.filter((a: any) => a.bloque !== 2).length, ajuste_por: ult ? await nombreDe(ult.creado_por) : "", ajuste_en: ult ? ult.creado_en : null,
                       revisada_por: !ult && rev ? await nombreDe(rev.revisada_por) : "", revisada_en: !ult && rev ? rev.revisada_en : null };
        return json({ ok: true, fecha, meta, asignaciones: rows.filter((a: any) => a.bloque !== 2).map((a: any) => ({ agent_id: a.agent_id, turno: a.turno, estado: a.estado, es_na: a.es_na, lider_uid: a.lider_uid, lider: a.lider?.nombre || "", replicada: a.replicada,
          estado2: seg[a.agent_id]?.estado || "", cambio: minTxt(minFila(seg[a.agent_id]?.desde_min, seg[a.agent_id]?.desde_hh)), hasta: minTxt(minFila(seg[a.agent_id]?.hasta_min, seg[a.agent_id]?.hasta_hh)) })) });
      }

      case "asignar": {
        if (!permitido("equipo", "admin")) return negar();
        const fecha = String(body.fecha || "");
        const items = Array.isArray(body.items) ? body.items.slice(0, 200) : [];
        if (!FECHA_RE.test(fecha)) return json({ error: "fecha inválida" }, 400);
        if (!items.length && body.confirmar !== true) return json({ error: "sin agentes" }, 400);   // confirmar=true: revisar una réplica sin cambios (029)
        // Fechas anteriores a hoy: admin cambia todo (inputs/13). El líder, en días anteriores del mes en curso, puede cambiar el
        // Estado (ausencia, incapacidad, vacaciones, o volver a "trabaja" con el cargo permanente; input 39) y el segundo cargo con
        // sus horas Desde/Hasta (input 40: ajustar las horas según el cargo en que estuvo cada agente). El cargo del día y el turno
        // de un día pasado siguen siendo de Administración.
        const hoyCol = await rpc("var_hoy_col", {});
        const pasadoLider = fecha < hoyCol && !permitido("admin");
        if (pasadoLider && fecha.slice(0, 7) !== String(hoyCol).slice(0, 7)) return json({ error: "solo un administrador puede modificar días de meses anteriores" }, 403);
        if (pasadoLider && !items.length) return json({ error: "sin agentes" }, 400);
        const previas: Record<string, any> = {};
        if (pasadoLider) for (const a of await getRows(`var_asignacion?vigente=is.true&bloque=eq.1&fecha=eq.${fecha}&select=agent_id,turno,estado,es_na,lider_uid`)) previas[a.agent_id] = a;
        const previas2: Record<string, any> = {};   // segundo cargo que ya tenía el día (para no dejar que el líder ponga o cambie "Apoyo otra área" en días anteriores)
        if (pasadoLider) for (const a of await getRows(`var_asignacion?vigente=is.true&bloque=eq.2&fecha=eq.${fecha}&select=agent_id,estado,desde_hh,hasta_hh,desde_min,hasta_min`)) previas2[a.agent_id] = a;
        // Tras el cierre de datos del mes solo escribe admin (diseño §5.6).
        const estado = await rpc("var_estado_mes", { p_mes: fecha.slice(0, 7) + "-01" });
        if (estado !== "abierto" && !permitido("admin")) return json({ error: `el mes está ${estado}: solo un administrador puede corregirlo` }, 403);
        // El líder firma SIEMPRE con su propio usuario; solo admin puede fijar otro (decisión 28, diseño §3.5).
        const lider = permitido("admin") && typeof body.lider_uid === "string" && body.lider_uid ? body.lider_uid : uid;
        const out: any[] = [];
        for (const it of items) {
          const agent_id = String(it.agent_id || ""); let turno = String(it.turno || body.turno || "");
          const esNa = it.estado === "" || it.estado === "na" || it.estado == null;
          const est = esNa ? "verificacion" : String(it.estado);   // con es_na el servidor usa el cargo permanente
          if (!agent_id || (!esNa && !ESTADOS.has(est))) { out.push({ agent_id, error: "estado inválido" }); continue; }
          // Segundo cargo de la jornada (033): cargo distinto + hora exacta de inicio y de fin (044), en minutos
          const est2 = it.estado2 == null || it.estado2 === "" ? null : String(it.estado2);
          const cambio = est2 ? minDe(it.cambio) : null;          // "Desde" del segundo cargo
          const hastaTxt = it.hasta == null ? "" : String(it.hasta).trim();
          const hasta = est2 && hastaTxt ? minDe(hastaTxt) : null;   // "Hasta" del segundo cargo (040); vacío = hasta el final de la jornada
          if (est2 && (!ESTADOS.has(est2) || AUSENCIAS.has(est2))) { out.push({ agent_id, error: "segundo cargo inválido" }); continue; }
          if (est2 && (cambio == null || (hastaTxt !== "" && hasta == null))) { out.push({ agent_id, error: "el segundo cargo necesita la hora Desde, con hora y minutos (por ejemplo 07:10); la hora Hasta es opcional" }); continue; }
          if (est2 && hasta != null && hasta <= cambio!) { out.push({ agent_id, error: "la hora Hasta del segundo cargo debe ser posterior a la hora Desde" }); continue; }
          let firma = lider;
          if (pasadoLider) {
            const prev = previas[agent_id];
            const marca = !esNa && AUSENCIAS.has(est);                         // pasa a ausencia, incapacidad o vacaciones
            const vuelve = esNa && !!prev && AUSENCIAS.has(prev.estado);       // vuelve a "trabaja" con su cargo permanente
            if (!prev) { out.push({ agent_id, error: "ese día la persona no tenía asignación: el cambio lo hace Administración" }); continue; }   // el líder no crea días pasados
            // mismo primer cargo que ya tenía el día: el líder puede poner, cambiar o quitar el segundo cargo y sus horas (040)
            const mismoPrimero = !AUSENCIAS.has(prev.estado) && ((esNa && !!prev.es_na) || (!esNa && !prev.es_na && est === prev.estado));
            if (!(mismoPrimero || ((marca || vuelve) && !est2))) { out.push({ agent_id, error: "en días anteriores el líder puede cambiar el Estado y el segundo cargo con sus horas; el cargo del día y el turno los cambia Administración" }); continue; }
            // "Apoyo otra área" en días anteriores solo lo registra Administración (decisión de Daniel, 7-dic-2026): no se mide ni descuenta pago
            // Si el día tiene (o tendría) apoyo como cargo del día o como segundo cargo, el líder no puede poner, cambiar ni quitar el segundo cargo.
            const p2 = previas2[agent_id];
            const igual2 = (p2 ? p2.estado : null) === est2 && (!est2 || (minFila(p2.desde_min, p2.desde_hh) === cambio && minFila(p2.hasta_min, p2.hasta_hh) === hasta));
            if ((est2 === "apoyo" || p2?.estado === "apoyo" || prev.estado === "apoyo") && !igual2) {
              out.push({ agent_id, error: "en días anteriores, lo que toca Apoyo otra área solo lo cambia Administración" }); continue; }
            if (marca && !AUSENCIAS.has(prev.estado)) {   // pasar un día trabajado a ausencia: solo si ese día no hubo gestiones
              let n = 0; try { n = Number(await rpc("var_gestiones_dia", { p_agent_id: agent_id, p_fecha: fecha })) || 0; } catch (_e) { n = -1; }
              if (n !== 0) { out.push({ agent_id, error: n > 0 ? `ese día la persona registró ${n} gestiones: el cambio de Estado lo hace Administración` : "no fue posible verificar las gestiones de ese día; intenta de nuevo" }); continue; }
            }
            turno = prev.turno; firma = prev.lider_uid;                        // el día conserva su turno y su líder
          }
          if (turno !== "M" && turno !== "T") { out.push({ agent_id, error: "turno inválido" }); continue; }
          try { const id = await rpc("var_asignar", { p_fecha: fecha, p_agent_id: agent_id, p_turno: turno, p_estado: est, p_lider: firma, p_actor: uid, p_es_na: esNa, p_estado2: est2, p_cambio_min: cambio, p_hasta_min: hasta }); out.push({ agent_id, id }); }
          catch (e: any) { out.push({ agent_id, error: e.message, conflicto: e.pg === "23505" }); }
        }
        const conflicto = out.some((o) => o.conflicto);
        // Réplica revisada (029): quien guarda confirma las filas replicadas que no cambiaron (no aplica al ajuste puntual de un día anterior)
        if (!pasadoLider) await fetch(`${SURL}/rest/v1/var_asignacion?fecha=eq.${fecha}&vigente=is.true&replicada=is.true`, { method: "PATCH", headers: { ...DBH, Prefer: "return=minimal" }, body: JSON.stringify({ revisada_por: uid, revisada_en: new Date().toISOString() }) }).catch(() => {});
        return json({ ok: !out.some((o) => o.error), resultados: out }, conflicto ? 409 : 200);
      }

      case "orden_contacto": {  // celular/tienda/país de una orden ya traída a Supabase (auditoría y admin)
        if (!permitido("auditoria", "admin")) return negar();
        return json({ ok: true, ...(await rpc("var_orden_contacto", { p_orden: String(body.orden || "").trim() })) });
      }
      case "tipos_error": {     // catálogo del semáforo (auditoría, admin y equipo para el pop-up)
        const rows = await getRows(`var_error_tipo?activo=is.true&select=id,nombre,color,orden&order=orden.asc,nombre.asc`);
        return json({ ok: true, tipos: rows });
      }
      case "tipo_error_set": {  // nuevo tipo de error con su color; si ya existe con ese nombre, devuelve el existente
        if (!permitido("auditoria", "admin")) return negar();
        const nombre = String(body.nombre || "").trim(); const color = String(body.color || "");
        if (nombre.length < 3 || !COLORES.has(color)) return json({ error: "nombre (mínimo 3 letras) y color rojo/amarillo/verde" }, 400);
        const norm = await rpc("var_norm", { s: nombre });
        const ya = await getRows(`var_error_tipo?nombre_norm=eq.${encodeURIComponent(norm)}&select=id,nombre,color`);
        if (ya.length) return json({ ok: true, tipo: ya[0], existia: true });
        const maxo = await getRows(`var_error_tipo?select=orden&order=orden.desc&limit=1`);
        const row = await insert("var_error_tipo", { nombre, nombre_norm: norm, color, orden: (maxo[0]?.orden || 0) + 1, creado_por: uid });
        return json({ ok: true, tipo: { id: row?.[0]?.id, nombre, color }, existia: false });
      }
      case "registrar_error": { // orden con error (auditoría v2): fechas, país, tienda, celular obligatorio, tipo del semáforo
        if (!permitido("auditoria", "admin")) return negar();
        const agent_id = String(body.agent_id || ""); const descripcion = String(body.descripcion || "").trim();
        const orden = String(body.orden || "").trim(); const fa = String(body.fecha_auditoria || ""); const fg = String(body.fecha_gestion || "");
        if (!agent_id || descripcion.length < 3) return json({ error: "faltan agente o descripción" }, 400);
        if (!/^\d{1,15}$/.test(orden)) return json({ error: "número de orden inválido" }, 400);
        if (!FECHA_RE.test(fa) || !FECHA_RE.test(fg)) return json({ error: "faltan el día de auditoría o el día de gestión" }, 400);
        const hoyCol = await rpc("var_hoy_col", {});
        if (fa > hoyCol) return json({ error: "el día de auditoría no puede ser futuro" }, 400);
        if (fg > fa) return json({ error: "el día de gestión no puede ser posterior al de auditoría" }, 400);
        // Tipos de error: uno o varios por orden (input 18, ronda 3). El primero queda como tipo principal.
        const tipoIds: number[] = Array.from(new Set((Array.isArray(body.tipo_ids) ? body.tipo_ids : [body.tipo_id]).map((x: any) => Number(x)).filter((x: number) => Number.isInteger(x) && x > 0))).slice(0, 10) as number[];
        if (!tipoIds.length) return json({ error: "elige al menos un tipo de error" }, 400);
        const tiposOk = await getRows(`var_error_tipo?id=in.(${tipoIds.join(",")})&activo=is.true&select=id`);
        if (tiposOk.length !== tipoIds.length) return json({ error: "tipo de error inválido" }, 400);
        const tipo_id = tipoIds[0];
        // Medio de gestión (input 30): obligatorio y del catálogo activo.
        const medio_id = Number(body.medio_id);
        if (!Number.isInteger(medio_id) || medio_id <= 0) return json({ error: "elige el medio de gestión" }, 400);
        if (!(await getRows(`var_medio_gestion?id=eq.${medio_id}&activo=is.true&select=id`)).length) return json({ error: "medio de gestión inválido" }, 400);
        // Misma orden y mismo agente: se agregan tipos al registro existente (nunca el mismo tipo dos veces). Otro agente en la misma orden = registro aparte.
        const dup = await getRows(`var_auditoria?agent_id=eq.${encodeURIComponent(agent_id)}&orden=eq.${encodeURIComponent(orden)}&anulado_por=is.null&select=id,fecha_auditoria,descripcion,tipo_id,medio_id,tipos:var_auditoria_tipo(tipo:var_error_tipo!var_auditoria_tipo_tipo_id_fkey(id,nombre,color))`);
        if (dup.length) {
          const ex = dup[0]; const yaIds = new Set<number>([...(ex.tipos || []).map((x: any) => x.tipo?.id), ex.tipo_id].filter((x: any) => Number.isInteger(x)));
          const existente = { id: ex.id, fecha_auditoria: ex.fecha_auditoria, tipos: (ex.tipos || []).map((x: any) => x.tipo).filter(Boolean) };
          if (Number(body.agregar_a) !== Number(ex.id)) return json({ error: `esa orden ya tiene error registrado para el mismo agente (registro ${ex.id}, auditado el ${ex.fecha_auditoria}): agrega el tipo nuevo a ese registro`, existente }, 409);
          const nuevos = tipoIds.filter((t) => !yaIds.has(t));
          if (!nuevos.length) return json({ error: "ese tipo de error ya está registrado en esa orden para ese agente", existente }, 409);
          await insert("var_auditoria_tipo", nuevos.map((id) => ({ auditoria_id: ex.id, tipo_id: id })), true);
          const desc = String(ex.descripcion || ""); const add = descripcion && !desc.includes(descripcion) ? `${desc} · ${descripcion}`.slice(0, 2000) : desc;
          const upd: any = { actualizado_en: new Date().toISOString() }; if (ex.medio_id == null) upd.medio_id = medio_id; if (add !== desc) upd.descripcion = add;
          const r = await fetch(`${SURL}/rest/v1/var_auditoria?id=eq.${ex.id}`, { method: "PATCH", headers: { ...DBH, Prefer: "return=minimal" }, body: JSON.stringify(upd) });
          if (!r.ok) throw new Error(`db ${r.status}: ${await r.text()}`);
          return json({ ok: true, id: ex.id, agregado: true, tipo_ids: nuevos });
        }
        // Celular: manda el que ya está en el sistema; si la orden no está, el auditor debe escribirlo.
        const contacto = await rpc("var_orden_contacto", { p_orden: orden });
        let celular: string | null = contacto?.celular || null;
        if (!celular) {   // solo se acepta un celular tecleado si el auditor lo escribió a propósito para ESTA orden (bandera explícita)
          const c = String(body.celular || "").replace(/\D/g, "");
          if (body.celular_manual !== true || c.length < 7 || c.length > 15) return json({ error: "la orden no está en el sistema: escribe el celular del cliente (7 a 15 dígitos)", pedir_celular: true }, 400);
          celular = c;
        }
        const row = await insert("var_auditoria", { agent_id, orden: orden.slice(0, 60), tienda: body.tienda ? String(body.tienda).slice(0, 200) : (contacto?.tienda || null), pais: body.pais ? String(body.pais).slice(0, 60) : (contacto?.pais || null),
          celular, fecha_auditoria: fa, fecha_gestion: fg, tipo_id, medio_id, descripcion: descripcion.slice(0, 2000), registrado_por: uid });
        const nuevoId = row?.[0]?.id;
        if (nuevoId) await insert("var_auditoria_tipo", tipoIds.map((id) => ({ auditoria_id: nuevoId, tipo_id: id })), true);
        return json({ ok: true, id: nuevoId, celular, tipo_ids: tipoIds });
      }
      case "adjunto_subir": {   // evidencia (base64) → bucket privado + fila inmutable
        if (!permitido("auditoria", "admin")) return negar();
        const auditoria_id = Number(body.auditoria_id); const nombre = String(body.nombre || "archivo").slice(0, 120); const mime = String(body.mime || "");
        if (!Number.isInteger(auditoria_id) || auditoria_id <= 0) return json({ error: "registro inválido" }, 400);
        if (!MIME_OK.has(mime)) return json({ error: "solo imágenes (png, jpg, webp, gif) o PDF" }, 400);
        const aud = await getRows(`var_auditoria?id=eq.${auditoria_id}&anulado_por=is.null&select=id,fecha_auditoria`);
        if (!aud.length) return json({ error: "registro no encontrado" }, 404);
        const b64 = String(body.b64 || ""); if (!b64 || b64.length > MAX_BYTES * 1.4) return json({ error: "archivo vacío o mayor de 10 MB" }, 400);
        let bytes: Uint8Array; try { const bin = atob(b64); bytes = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i); } catch (_) { return json({ error: "archivo ilegible" }, 400); }
        if (!bytes.length || bytes.length > MAX_BYTES) return json({ error: "archivo vacío o mayor de 10 MB" }, 400);
        const real = tipoPorBytes(bytes);
        if (real !== mime) return json({ error: "el contenido del archivo no corresponde a una imagen png/jpg/webp/gif ni a un PDF" }, 400);
        const ruta = `${String(aud[0].fecha_auditoria).slice(0, 7)}/${auditoria_id}/${Date.now()}_${rutaSegura(nombre)}`;
        await storagePut(ruta, bytes, mime);
        const row = await insert("var_auditoria_adjunto", { auditoria_id, ruta, nombre, mime, bytes: bytes.length, subido_por: uid });
        return json({ ok: true, id: row?.[0]?.id, nombre, bytes: bytes.length });
      }
      case "adjunto_url": {     // enlace temporal (1 h) para ver una evidencia
        if (!permitido("auditoria", "admin")) return negar();
        const id = Number(body.id); if (!Number.isInteger(id) || id <= 0) return json({ error: "adjunto inválido" }, 400);
        const a = await getRows(`var_auditoria_adjunto?id=eq.${id}&select=id,ruta,nombre,mime,bytes`);
        if (!a.length) return json({ error: "adjunto no encontrado" }, 404);
        return json({ ok: true, id, nombre: a[0].nombre, mime: a[0].mime, bytes: a[0].bytes, url: await storageFirmar(a[0].ruta, 3600) });
      }
      case "errores_dia": {     // lo registrado en un día de auditoría (por defecto hoy): lo que el auditor lleva hecho
        if (!permitido("auditoria", "admin")) return negar();
        const fecha = typeof body.fecha === "string" && FECHA_RE.test(body.fecha) ? body.fecha : await rpc("var_hoy_col", {});
        const rows = await getRows(`var_auditoria?fecha_auditoria=eq.${fecha}&anulado_por=is.null&select=${AUD_SELECT}&order=momento.desc&limit=500`);
        const nombres = await nombresUsuarios();
        return json({ ok: true, fecha, errores: rows.map((e: any) => filaAud(e, nombres)) });
      }
      case "informe": {         // informe consolidado para el área legal: rango por día de auditoría, agentes opcionales, evidencias con enlace temporal
        if (!permitido("auditoria", "admin")) return negar();
        const desde = String(body.desde || ""); const hasta = String(body.hasta || "");
        if (!fechaOk(desde) || !fechaOk(hasta) || desde > hasta) return json({ error: "rango de fechas inválido" }, 400);
        const agentes = Array.isArray(body.agentes) ? body.agentes.map((x: any) => String(x)).filter((x: string) => /^[\w:.\-]{1,80}$/.test(x)).slice(0, 200) : [];
        const filtroAg = agentes.length ? `&agent_id=in.(${agentes.map((x: string) => `"${x}"`).join(",")})` : "";
        const rows = await getRows(`var_auditoria?fecha_auditoria=gte.${desde}&fecha_auditoria=lte.${hasta}&anulado_por=is.null${filtroAg}&select=${AUD_SELECT}&order=fecha_auditoria.asc,momento.asc&limit=2000`);
        const nombres = await nombresUsuarios();
        const filas = rows.map((e: any) => filaAud(e, nombres, true));
        const rutas: string[] = []; for (const f of filas) for (const a of f.adjuntos as any[]) rutas.push(a.ruta);
        const urls = rutas.length ? await storageFirmarVarios(rutas, 3600) : {};
        for (const f of filas) for (const a of f.adjuntos as any[]) { a.url = urls[a.ruta] ?? null; delete a.ruta; }
        return json({ ok: true, desde, hasta, agentes, generado_por: yo.nombre, truncado: rows.length >= 2000, errores: filas });
      }
      case "anular_error": {    // anulación con motivo (auditoría y admin): deja de contar; el registro y sus evidencias se conservan
        if (!permitido("auditoria", "admin")) return negar();
        const id = Number(body.id); const motivo = String(body.motivo || "").trim();
        if (!Number.isInteger(id) || id <= 0 || motivo.length < 3) return json({ error: "faltan el registro o el motivo" }, 400);
        await rpc("var_auditoria_anular", { p_id: id, p_motivo: motivo, p_actor: uid });
        return json({ ok: true });
      }
      case "nov_sin_gestion": {  // reporte Admin: novedades cerradas en Dropi sin gestión humana ni de la IA (D-024 decisión 3)
        if (!permitido("admin")) return negar();
        const desde = String(body.desde || ""); const hasta = String(body.hasta || "");
        if (!fechaOk(desde) || !fechaOk(hasta) || desde > hasta) return json({ error: "rango de fechas inválido" }, 400);
        return json({ ok: true, ...(await rpc("nov_sin_gestion", { p_desde: desde, p_hasta: hasta })) });
      }
      case "persona_correo": {  // correo de una persona del equipo (puente con SGN); líderes y admin
        if (!permitido("equipo", "admin")) return negar();
        const agent_id = String(body.agent_id || ""); const correo = String(body.correo || "").trim().toLowerCase();
        if (!agent_id || (correo && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(correo))) return json({ error: "correo inválido" }, 400);
        const r = await fetch(`${SURL}/rest/v1/var_agente?agent_id=eq.${encodeURIComponent(agent_id)}`, { method: "PATCH", headers: { ...DBH, Prefer: "return=representation" }, body: JSON.stringify({ correo: correo || null }) });
        if (!r.ok) { const tx = await r.text(); console.error("persona_correo:", tx); return json({ error: /duplicate|unique/i.test(tx) ? "ese correo ya está asignado a otra persona" : "no fue posible guardar el correo" }, 400); }
        if (!(await r.json()).length) return json({ error: "persona no encontrada" }, 404);
        const enlazados = await rpc("var_nov_puente", {});
        return json({ ok: true, enlazados });
      }
      case "personas_historico": { // nombres que Refresh trae (o que aparecen en gestiones) y aún no están en el equipo
        if (!permitido("equipo", "admin")) return negar();
        return json({ ok: true, personas: await rpc("var_personas_historico", {}) });
      }
      case "persona_agregar": { // alta de una persona (líderes y admin); el actor queda registrado
        if (!permitido("equipo", "admin")) return negar();
        const nombre = String(body.nombre || "").trim(); const cargo = String(body.cargo_permanente || "verificacion"); const apoyo = body.apoyo === true;
        const desde = typeof body.desde === "string" && FECHA_RE.test(body.desde) ? body.desde : await rpc("var_hoy_col", {});
        if (nombre.length < 3) return json({ error: "escribe el nombre completo" }, 400);
        if (!apoyo && !PERMANENTES.includes(cargo)) return json({ error: "cargo permanente inválido" }, 400);
        const correo = String(body.correo || "").trim().toLowerCase();   // correo de la app de Novedades (input 32): enlaza de una vez
        if (correo && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(correo)) return json({ error: "correo inválido" }, 400);
        const agent_id = await rpc("var_persona_agregar", { p_nombre: nombre, p_cargo: cargo, p_desde: desde, p_apoyo: apoyo, p_actor: uid, p_es_admin: permitido("admin"), p_correo: correo || null });
        return json({ ok: true, agent_id });
      }
      case "nov_sin_enlazar": {  // usuarios de la app de Novedades aún sin persona del equipo (alta de agentes nuevos); líderes y admin
        if (!permitido("equipo", "admin")) return negar();
        return json({ ok: true, personas: await rpc("var_nov_sin_enlazar", {}) });
      }
      case "persona_cruzar": {   // la persona ascendió y ya gestiona en Refresh: se cruza el nombre con el que Refresh la trae (alias); líderes y admin
        if (!permitido("equipo", "admin")) return negar();
        const agent_id = String(body.agent_id || ""); const nombre = String(body.nombre_refresh || "").trim();
        if (!agent_id || nombre.length < 3) return json({ error: "faltan la persona o el nombre de Refresh" }, 400);
        return json({ ok: true, ...(await rpc("var_persona_cruzar", { p_agent_id: agent_id, p_nombre_refresh: nombre, p_actor: uid })) });
      }
      case "persona_salida": {  // salida del equipo: fecha de salida, historial intacto
        if (!permitido("equipo", "admin")) return negar();
        const agent_id = String(body.agent_id || ""); const hasta = String(body.hasta || "");
        if (!agent_id || !FECHA_RE.test(hasta)) return json({ error: "faltan la persona o la fecha de salida" }, 400);
        await rpc("var_persona_salida", { p_agent_id: agent_id, p_hasta: hasta, p_actor: uid });
        return json({ ok: true });
      }

      case "auditadas_set": {   // total de órdenes auditadas por agente-mes (auditoría y admin)
        if (!permitido("auditoria", "admin")) return negar();
        const mes = String(body.mes || ""); const agent_id = String(body.agent_id || ""); const total = Number(body.total);
        if (!MES_RE.test(mes) || !agent_id || !Number.isInteger(total) || total < 0) return json({ error: "datos inválidos" }, 400);
        const id = await rpc("var_auditadas_set", { p_mes: `${mes}-01`, p_agent_id: agent_id, p_total: total, p_actor: uid });
        return json({ ok: true, id });
      }
      case "errores_mes": {     // listado de órdenes con error del mes (auditoría y admin)
        if (!permitido("auditoria", "admin")) return negar();
        const mes = String(body.mes || ""); if (!MES_RE.test(mes)) return json({ error: "mes inválido" }, 400);
        const d1 = new Date(new Date(`${mes}-01T00:00:00Z`).setUTCMonth(new Date(`${mes}-01T00:00:00Z`).getUTCMonth() + 1)).toISOString().slice(0, 10);
        const rows = await getRows(`var_auditoria?anulado_por=is.null&fecha_auditoria=gte.${mes}-01&fecha_auditoria=lt.${d1}&select=${AUD_SELECT}&order=fecha_auditoria.desc,momento.desc&limit=500`);
        const nombres = await nombresUsuarios();
        return json({ ok: true, errores: rows.map((e: any) => filaAud(e, nombres)) });
      }
      case "lideres_semana": {  // turno de cada líder por semana (lectura para todos)
        const desde = typeof body.desde === "string" && FECHA_RE.test(body.desde) ? body.desde : null;
        const rows = await getRows(`var_lider_semana?select=semana,lider_uid,turno,reemplazo_de,lider:var_usuarios!var_lider_semana_lider_uid_fkey(nombre,etiqueta),titular:var_usuarios!var_lider_semana_reemplazo_de_fkey(nombre)${desde ? `&semana=gte.${desde}` : ""}&order=semana.desc,turno.asc&limit=60`);
        const lideres = await getRows(`var_usuarios?activo=is.true&rol=in.(equipo,admin)&select=auth_uid,nombre,etiqueta,rol&order=nombre.asc`);
        return json({ ok: true, semanas: rows.map((r: any) => ({ semana: r.semana, lider_uid: r.lider_uid, turno: r.turno, nombre: r.lider?.nombre || "", etiqueta: r.lider?.etiqueta || "", reemplazo_de: r.reemplazo_de || null, titular: r.titular?.nombre || "" })), lideres: lideres.filter((l: any) => l.rol === "equipo" || l.etiqueta) });
      }
      case "lider_semana_set": {
        if (!permitido("admin")) return negar();
        const semana = String(body.semana || ""); const lider_uid = String(body.lider_uid || ""); const turno = String(body.turno || "");
        if (!FECHA_RE.test(semana) || !/^[0-9a-f-]{36}$/i.test(lider_uid) || (turno !== "M" && turno !== "T")) return json({ error: "datos inválidos" }, 400);
        // Co-cargo (input 31): reemplazo_de = titular al que cubre; firma y registra, pero la variable sigue siendo del titular.
        const reemplazo_de = typeof body.reemplazo_de === "string" && /^[0-9a-f-]{36}$/i.test(body.reemplazo_de) && body.reemplazo_de !== lider_uid ? body.reemplazo_de : null;
        if (reemplazo_de) {
          if (!(await getRows(`var_usuarios?auth_uid=eq.${reemplazo_de}&activo=is.true&rol=in.(equipo,admin)&select=auth_uid`)).length) return json({ error: "titular inválido" }, 400);
          if ((await getRows(`var_lider_semana?semana=eq.${semana}&lider_uid=eq.${reemplazo_de}&reemplazo_de=eq.${lider_uid}&select=lider_uid`)).length) return json({ error: "ese titular ya figura como reemplazo de esta persona en la misma semana" }, 409);
        } else {
          const otro = await getRows(`var_lider_semana?semana=eq.${semana}&turno=eq.${turno}&reemplazo_de=is.null&lider_uid=neq.${lider_uid}&select=lider_uid`);
          if (otro.length) return json({ error: "ese turno ya tiene titular esa semana: márcalo como reemplazo o quita al otro" }, 409);
        }
        await insert("var_lider_semana", { semana, lider_uid, turno, reemplazo_de, creado_por: uid }, true);
        return json({ ok: true });
      }
      case "asignacion_quitar": {   // apoyo que no trabaja ese día (líderes y admin; días anteriores solo admin)
        if (!permitido("equipo", "admin")) return negar();
        const fecha = String(body.fecha || ""); const agent_id = String(body.agent_id || "");
        if (!fechaOk(fecha) || !agent_id) return json({ error: "fecha o persona inválida" }, 400);
        const hoyQ = await rpc("var_hoy_col", {});
        if (fecha < hoyQ && !permitido("admin")) return json({ error: "solo un administrador puede modificar días anteriores" }, 403);
        const estadoQ = await rpc("var_estado_mes", { p_mes: fecha.slice(0, 7) + "-01" });
        if (estadoQ !== "abierto" && !permitido("admin")) return json({ error: `el mes está ${estadoQ}: solo un administrador puede corregirlo` }, 403);
        return json({ ok: true, n: await rpc("var_asignacion_quitar", { p_fecha: fecha, p_agent_id: agent_id, p_actor: uid }) });
      }
      case "lider_ausencias": {   // vacaciones/ausencias de los líderes por rango (lectura: líderes y admin)
        if (!permitido("equipo", "admin")) return negar();
        const desde = fechaOk(body.desde) ? body.desde : null;
        return json({ ok: true, ausencias: await rpc("var_lider_ausencias", { p_desde: desde }) });
      }
      case "lider_ausencia_set": {   // registrar vacaciones/ausencia del líder (solo admin)
        if (!permitido("admin")) return negar();
        const lider_uid = String(body.lider_uid || ""); const desde = String(body.desde || ""); const hasta = String(body.hasta || ""); const tipo = String(body.tipo || "");
        if (!/^[0-9a-f-]{36}$/i.test(lider_uid) || !fechaOk(desde) || !fechaOk(hasta) || !["vacaciones", "ausencia", "incapacidad", "descanso"].includes(tipo)) return json({ error: "datos inválidos" }, 400);
        return json({ ok: true, n: await rpc("var_lider_ausencia_set", { p_lider: lider_uid, p_desde: desde, p_hasta: hasta, p_tipo: tipo, p_actor: uid }) });
      }
      case "lider_ausencia_quitar": {
        if (!permitido("admin")) return negar();
        const lider_uid = String(body.lider_uid || ""); const desde = String(body.desde || ""); const hasta = String(body.hasta || "");
        if (!/^[0-9a-f-]{36}$/i.test(lider_uid) || !fechaOk(desde) || !fechaOk(hasta)) return json({ error: "datos inválidos" }, 400);
        return json({ ok: true, n: await rpc("var_lider_ausencia_quitar", { p_lider: lider_uid, p_desde: desde, p_hasta: hasta }) });
      }
      case "lider_semana_quitar": {   // quitar a un líder de una semana (admin)
        if (!permitido("admin")) return negar();
        const semana = String(body.semana || ""); const lider_uid = String(body.lider_uid || "");
        if (!FECHA_RE.test(semana) || !/^[0-9a-f-]{36}$/i.test(lider_uid)) return json({ error: "datos inválidos" }, 400);
        const r = await fetch(`${SURL}/rest/v1/var_lider_semana?semana=eq.${semana}&lider_uid=eq.${lider_uid}`, { method: "DELETE", headers: { ...DBH, Prefer: "return=minimal" } });
        if (!r.ok) throw new Error(`db ${r.status}: ${await r.text()}`);
        return json({ ok: true });
      }
      case "puntualidad_mes": {   // tardes por agente en el mes (equipo, auditoría y admin)
        const mes = String(body.mes || ""); if (!MES_RE.test(mes)) return json({ error: "mes inválido" }, 400);
        const dias = fechaOk(body.fecha) ? await getRows(`var_puntualidad_dia?fecha=eq.${body.fecha}&select=agent_id,tarde`) : [];
        return json({ ok: true, agentes: await rpc("var_puntualidad_mes", { p_mes: `${mes}-01` }), dia: dias });
      }
      case "puntualidad_set": {   // el líder marca quién llegó tarde; cualquier día del mes en curso (input 31); meses anteriores solo admin
        if (!permitido("equipo", "admin")) return negar();
        const fecha = String(body.fecha || ""); const items = Array.isArray(body.items) ? body.items.slice(0, 200) : [];
        if (!fechaOk(fecha) || !items.length) return json({ error: "fecha o agentes inválidos" }, 400);
        const hoyCol = await rpc("var_hoy_col", {});
        if (fecha > hoyCol) return json({ error: "la fecha no puede ser futura" }, 400);
        if (fecha.slice(0, 7) !== hoyCol.slice(0, 7) && !permitido("admin")) return json({ error: "solo un administrador puede modificar meses anteriores" }, 403);
        const estadoMes = await rpc("var_estado_mes", { p_mes: fecha.slice(0, 7) + "-01" });
        if (estadoMes !== "abierto" && !permitido("admin")) return json({ error: `el mes está ${estadoMes}: solo un administrador puede corregirlo` }, 403);
        // Solo agentes con asignación trabajada ese día (vacaciones/ausencia/incapacidad y no asignados no se miden, revisión 025).
        const asg = await getRows(`var_asignacion?vigente=is.true&fecha=eq.${fecha}&select=agent_id,estado`);
        const trabajo = new Set(asg.filter((a: any) => !["ausencia", "incapacidad", "vacaciones"].includes(a.estado)).map((a: any) => a.agent_id));
        const rows = items.filter((it: any) => it && typeof it.agent_id === "string" && trabajo.has(it.agent_id)).map((it: any) => ({ fecha, agent_id: it.agent_id, tarde: it.tarde === true, registrado_por: uid }));
        if (rows.length) await insert("var_puntualidad_dia", rows, true);
        const omitidos = items.length - rows.length;
        return json({ ok: true, n: rows.length, omitidos });
      }
      case "medios": {   // catálogo de medios de gestión (todos los roles con sesión)
        const rows = await getRows(`var_medio_gestion?activo=is.true&select=id,nombre,orden&order=orden.asc,nombre.asc`);
        return json({ ok: true, medios: rows });
      }
      case "medio_set": {   // nuevo medio de gestión (auditoría y admin); si existe, devuelve el existente
        if (!permitido("auditoria", "admin")) return negar();
        const nombre = String(body.nombre || "").trim();
        if (nombre.length < 2 || nombre.length > 60) return json({ error: "nombre de 2 a 60 letras" }, 400);
        const norm = await rpc("var_norm", { s: nombre });
        const ya = await getRows(`var_medio_gestion?nombre_norm=eq.${encodeURIComponent(norm)}&select=id,nombre`);
        if (ya.length) return json({ ok: true, medio: ya[0], existia: true });
        const maxo = await getRows(`var_medio_gestion?select=orden&order=orden.desc&limit=1`);
        const row = await insert("var_medio_gestion", { nombre, nombre_norm: norm, orden: (maxo[0]?.orden || 0) + 1, creado_por: uid });
        return json({ ok: true, medio: { id: row?.[0]?.id, nombre }, existia: false });
      }
      case "aud_tablero": {   // tablero de auditoría con filtros (auditoría y admin)
        if (!permitido("auditoria", "admin")) return negar();
        const mes = String(body.mes || ""); if (!MES_RE.test(mes)) return json({ error: "mes inválido" }, 400);
        const f = filtrosAud(body);
        return json({ ok: true, ...(await rpc("var_auditoria_tablero", { p_mes: `${mes}-01`, ...f })) });
      }
      case "aud_detalle": {   // órdenes con error de un agente con los mismos filtros (auditoría y admin)
        if (!permitido("auditoria", "admin")) return negar();
        const mes = String(body.mes || ""); const agent_id = String(body.agent_id || "");
        if (!MES_RE.test(mes) || !agent_id) return json({ error: "mes o agente inválido" }, 400);
        const f = filtrosAud(body);
        return json({ ok: true, errores: await rpc("var_auditoria_detalle", { p_mes: `${mes}-01`, p_agent_id: agent_id, p_pais: f.p_pais, p_color: f.p_color, p_tienda: f.p_tienda, p_medio_id: f.p_medio_id }) });
      }

      // ---------------- solo admin ----------------
      case "dinero": {          // monto estimado del mes por agente y líder — SOLO admin
        if (!permitido("admin")) return negar();
        const mes = String(body.mes || ""); if (!MES_RE.test(mes)) return json({ error: "mes inválido" }, 400);
        const desdeP = fechaOk(body.desde) && String(body.desde).slice(0, 7) === mes ? body.desde : null;   // rango dentro del mes (030)
        const hastaP = fechaOk(body.hasta) && String(body.hasta).slice(0, 7) === mes ? body.hasta : null;
        // El cálculo de un mes completo puede pasarse del tiempo máximo cuando la base está fría: se reintenta (038 sube además su tope a 30 s).
        let calc: any = null;
        for (let i = 0; ; i++) {
          try { calc = await rpc("var_calcular_mes", { p_mes: `${mes}-01`, p_desde: desdeP, p_hasta: hastaP }); break; }
          catch (e: any) { if (e?.pg === "57014" && i < 2) continue; throw e; }
        }
        let reemplazos: any[] = []; try { reemplazos = await rpc("var_reemplazos_mes", { p_mes: `${mes}-01` }); } catch (e) { console.error("reemplazos:", (e as Error)?.message); }
        return json({ ok: true, ...calc, reemplazos });   // rendimiento del reemplazo: informativo, no entra al pago (D-036)
      }
      case "usuarios": {
        if (!permitido("admin")) return negar();
        const [auth, rows] = await Promise.all([rpc("var_auth_usuarios", {}), getRows(`var_usuarios?select=auth_uid,email,nombre,rol,activo,fecha_ingreso,puede_configurar,etiqueta&order=nombre.asc`)]);
        return json({ ok: true, auth, usuarios: rows });
      }
      case "usuario_set": {
        if (!permitido("admin")) return negar();
        const auth_uid = String(body.auth_uid || ""); const rol = String(body.rol || "");
        if (!/^[0-9a-f-]{36}$/i.test(auth_uid) || !["admin", "auditoria", "equipo"].includes(rol)) return json({ error: "datos inválidos" }, 400);
        const row = { auth_uid, email: String(body.email || "").toLowerCase(), nombre: String(body.nombre || "").trim() || String(body.email || ""), rol, activo: body.activo !== false,
          fecha_ingreso: body.fecha_ingreso && FECHA_RE.test(body.fecha_ingreso) ? body.fecha_ingreso : null, puede_configurar: body.puede_configurar === true, etiqueta: body.etiqueta ? String(body.etiqueta).slice(0, 40) : null, creado_por: uid };
        await insert("var_usuarios", row, true);
        // Cierre de sesión real al desactivar (diseño §3.3): bloqueo en Auth; al reactivar se levanta.
        await fetch(`${SURL}/auth/v1/admin/users/${auth_uid}`, { method: "PUT", headers: DBH, body: JSON.stringify({ ban_duration: row.activo ? "none" : "876600h" }) });
        return json({ ok: true });
      }
      case "agentes": {
        if (!permitido("admin")) return negar();
        const [roster, mapa, alias] = await Promise.all([
          getRows(`var_agente?select=agent_id,nombre,activo,desde,hasta,cargo_permanente,es_apoyo&order=nombre.asc`),
          getRows(`agent_map?select=id,name&order=name.asc&limit=2000`),
          getRows(`var_agente_alias?select=id,agent_id,nombre_norm,desde,hasta&order=agent_id.asc,desde.asc`),
        ]);
        const en = new Set(roster.map((r: any) => r.agent_id));
        const candidatos = mapa.filter((m: any) => !en.has(m.id) && m.name);
        return json({ ok: true, roster, candidatos, alias });
      }
      case "agente_set": {
        if (!permitido("admin")) return negar();
        const agent_id = String(body.agent_id || ""); const nombre = String(body.nombre || "").trim();
        if (!agent_id || !nombre) return json({ error: "faltan id o nombre" }, 400);
        const cp = PERMANENTES.includes(String(body.cargo_permanente)) ? String(body.cargo_permanente) : "verificacion";
        await insert("var_agente", { agent_id, nombre, activo: body.activo !== false, cargo_permanente: cp, desde: body.desde && FECHA_RE.test(body.desde) ? body.desde : null, hasta: body.hasta && FECHA_RE.test(body.hasta) ? body.hasta : null, creado_por: uid }, true);
        const norm = await rpc("var_norm", { s: nombre });
        const ya = await getRows(`var_agente_alias?agent_id=eq.${encodeURIComponent(agent_id)}&nombre_norm=eq.${encodeURIComponent(norm)}&select=id`);
        if (!ya.length) await insert("var_agente_alias", { agent_id, nombre_norm: norm, creado_por: uid });
        return json({ ok: true });
      }
      case "alias_set": {
        if (!permitido("admin")) return negar();
        const agent_id = String(body.agent_id || ""); const nombre = String(body.nombre || "").trim();
        if (!agent_id || !nombre) return json({ error: "faltan id o nombre" }, 400);
        const norm = await rpc("var_norm", { s: nombre });
        await insert("var_agente_alias", { agent_id, nombre_norm: norm, desde: body.desde && FECHA_RE.test(body.desde) ? body.desde : "2026-07-24", creado_por: uid });
        return json({ ok: true, nombre_norm: norm });
      }
      case "manual_set": {      // multiplicador de auditoría digitado por Administración (reglamento K2) — SOLO admin
        if (!permitido("admin")) return negar();
        const mes = String(body.mes || ""); if (!MES_RE.test(mes)) return json({ error: "mes inválido" }, 400);
        const tipo = String(body.tipo || ""); const id = String(body.id || "");
        if ((tipo !== "agente" && tipo !== "lider") || !id || id.length > 80) return json({ error: "persona inválida" }, 400);
        if (!("valor" in body)) return json({ error: "falta el valor (vacío = dejarlo pendiente)" }, 400);
        let valor: number | null = null;
        if (body.valor !== null && String(body.valor).trim() !== "") {
          const txt = String(body.valor).trim();
          if (!/^\d{1,3}([.,]\d)?$/.test(txt)) return json({ error: "escribe un número de 0 a 150, con máximo un decimal" }, 400);
          valor = Number(txt.replace(",", "."));
          if (!Number.isFinite(valor) || valor < 0 || valor > 150) return json({ error: "el multiplicador va de 0 a 150 %" }, 400);
        }
        const mid = await rpc("var_manual_set", { p_mes: `${mes}-01`, p_sujeto_tipo: tipo, p_sujeto_id: id, p_clave: "multiplicador", p_valor: valor, p_actor: uid });
        return json({ ok: true, id: mid, valor });
      }
      case "config_get": {
        if (!permitido("admin")) return negar();
        const mes = String(body.mes || ""); if (!MES_RE.test(mes)) return json({ error: "mes inválido" }, 400);
        return json({ ok: true, config: await rpc("var_config_vigente", { p_mes: `${mes}-01` }) });
      }
      case "config_set": {
        if (!permitido("admin") || !yo.puede_configurar) return json({ error: "solo quien tiene permiso de configuración" }, 403);
        const mes = String(body.mes || ""); if (!MES_RE.test(mes)) return json({ error: "mes inválido" }, 400);
        if (!body.config || typeof body.config !== "object") return json({ error: "config inválida" }, 400);
        const c = { ...body.config }; for (const k of Object.keys(c)) if (k.startsWith("_")) delete c[k];
        const version = await rpc("var_config_guardar", { p_mes: `${mes}-01`, p_config: c, p_motivo: body.motivo ? String(body.motivo) : null, p_actor: uid });
        return json({ ok: true, version });
      }
      default:
        return json({ error: "acción desconocida" }, 400);
    }
  } catch (e: any) {
    const pg = e?.pg || "";
    const status = pg === "23505" ? 409 : /^P00/.test(pg) || pg === "23514" || pg === "23503" ? 400 : 500;
    console.error("variables:", action, e?.message);
    return json({ error: e?.message || "error interno" }, status);
  } finally {
    if (!SOLO_LECTURA.has(action)) matrizMem.clear();   // tras escribir, el siguiente Resumen se calcula de nuevo
  }
});
