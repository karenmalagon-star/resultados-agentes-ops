// archivar-snapshots: pasa al almacenamiento de archivos las copias de Refresh (tabla `snapshot`) de más de dos meses.
// Pedido de Daniel (18-dic-2026): archivar lo viejo sin perderlo; con Refresh cada 10 minutos, en la base quedan los
// últimos dos meses («mantén 2 meses»).
//
//  · Corte: el mismo día de hace dos meses, hora de Colombia (el 18 de diciembre: 18 de octubre). Todo lo anterior se archiva.
//  · Un archivo por día en el bucket privado `snapshot-archivo`: AAAA/MM/AAAA-MM-DD.ndjson.gz
//    (una línea por copia: {"id":…,"created_at":…,"data":…}, comprimido con gzip).
//  · Cada archivo se vuelve a descargar y se compara (sha256 del contenido descomprimido) antes de dar el día por archivado.
//  · Borrar de la base es un paso aparte: solo si app_config `snapshot_archivo_borrar` = 'si', y solo las filas del día
//    cuyo archivo quedó verificado. Sin esa clave, la función solo copia y verifica (no borra nada).
//  · Avance sin borrar: app_config `snapshot_archivo_hasta` = último día archivado.
//  · Corre por cron de madrugada; ?dias=N limita los días por corrida (por defecto 3, máximo 10).
// Para restaurar un día: descargar el archivo, descomprimirlo e insertar cada línea en `snapshot`.
import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const SURL = Deno.env.get("SUPABASE_URL")!;
const SR = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const DBH = { apikey: SR, Authorization: `Bearer ${SR}`, "Content-Type": "application/json" } as Record<string, string>;
const BUCKET = "snapshot-archivo";
const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json" } });

async function cfg(key: string): Promise<string> {
  for (let i = 0; i < 2; i++) {
    try {
      const r = await fetch(`${SURL}/rest/v1/app_config?key=eq.${encodeURIComponent(key)}&select=value`, { headers: DBH });
      const j = await r.json();
      if (Array.isArray(j)) return (j[0] && j[0].value) || "";
    } catch (_) { /* reintenta */ }
    await new Promise((res) => setTimeout(res, 400));
  }
  throw new Error("no se pudo leer la configuración");
}
async function setCfg(key: string, value: string) {
  const r = await fetch(`${SURL}/rest/v1/app_config`, { method: "POST", headers: { ...DBH, Prefer: "resolution=merge-duplicates,return=minimal" }, body: JSON.stringify({ key, value }) });
  if (!r.ok) throw new Error(`config ${r.status}`);
}
async function sha256(b: Uint8Array): Promise<string> {
  const h = new Uint8Array(await crypto.subtle.digest("SHA-256", b));
  return Array.from(h).map((x) => x.toString(16).padStart(2, "0")).join("");
}
async function pasar(b: Uint8Array, t: CompressionStream | DecompressionStream): Promise<Uint8Array> {
  return new Uint8Array(await new Response(new Blob([b]).stream().pipeThrough(t)).arrayBuffer());
}
const diaISO = (d: Date) => d.toISOString().slice(0, 10);
// 00:00 de Colombia (UTC-5, sin horario de verano) de un día AAAA-MM-DD, como instante UTC
const inicioCol = (dia: string) => new Date(`${dia}T05:00:00Z`);
const masUnDia = (dia: string) => diaISO(new Date(Date.parse(`${dia}T00:00:00Z`) + 86400000));
const ruta = (dia: string) => `${dia.slice(0, 4)}/${dia.slice(5, 7)}/${dia}.ndjson.gz`;

async function bajar(dia: string): Promise<Uint8Array | null> {
  const r = await fetch(`${SURL}/storage/v1/object/${BUCKET}/${ruta(dia)}`, { headers: { apikey: SR, Authorization: `Bearer ${SR}` } });
  if (r.status === 404 || r.status === 400) { await r.body?.cancel(); return null; }
  if (!r.ok) throw new Error(`storage get ${r.status}`);
  return new Uint8Array(await r.arrayBuffer());
}
async function subir(dia: string, gz: Uint8Array): Promise<void> {
  const r = await fetch(`${SURL}/storage/v1/object/${BUCKET}/${ruta(dia)}`, { method: "POST", headers: { apikey: SR, Authorization: `Bearer ${SR}`, "Content-Type": "application/gzip", "x-upsert": "true" }, body: new Blob([gz], { type: "application/gzip" }) });
  if (!r.ok) throw new Error(`storage put ${r.status}: ${(await r.text()).slice(0, 200)}`);
  await r.body?.cancel();
}
// ¿El archivo guardado contiene exactamente este contenido?
async function archivoCoincide(dia: string, huella: string): Promise<boolean> {
  const gz = await bajar(dia);
  if (!gz) return false;
  try { return (await sha256(await pasar(gz, new DecompressionStream("gzip")))) === huella; } catch (_) { return false; }
}

Deno.serve(async (req: Request) => {
  const wk = req.headers.get("x-write-key") || "";
  let stored = "";
  try { stored = await cfg("write_key"); } catch (_) { return json({ error: "config no disponible" }, 503); }
  if (!stored || wk !== stored) return json({ error: "unauthorized" }, 401);

  const url = new URL(req.url);
  const maxDias = Math.min(10, Math.max(1, Math.trunc(Number(url.searchParams.get("dias") || "3")) || 3));
  try {
    const borrar = (await cfg("snapshot_archivo_borrar")) === "si";
    const hasta = await cfg("snapshot_archivo_hasta");
    // Corte: el mismo día de hace dos meses, en hora de Colombia (si ese mes no tiene ese día, su último día).
    const ahoraCol = new Date(Date.now() - 5 * 3600 * 1000);
    const finMesCorte = new Date(Date.UTC(ahoraCol.getUTCFullYear(), ahoraCol.getUTCMonth() - 1, 0)).getUTCDate();   // días del mes de hace dos meses
    const corteDia = diaISO(new Date(Date.UTC(ahoraCol.getUTCFullYear(), ahoraCol.getUTCMonth() - 2, Math.min(ahoraCol.getUTCDate(), finMesCorte))));
    const corte = inicioCol(corteDia);

    const hechos: unknown[] = [];
    // Sin borrar se avanza desde el último día archivado; borrando, desde la fila más vieja que quede.
    let desde = (!borrar && /^\d{4}-\d{2}-\d{2}$/.test(hasta)) ? inicioCol(masUnDia(hasta)) : new Date(0);
    for (let n = 0; n < maxDias; n++) {
      const pr = await fetch(`${SURL}/rest/v1/snapshot?select=created_at&created_at=gte.${desde.toISOString()}&created_at=lt.${corte.toISOString()}&order=created_at.asc&limit=1`, { headers: DBH });
      if (!pr.ok) throw new Error(`db ${pr.status}`);
      const primera = await pr.json();
      if (!primera.length) break;   // nada más por archivar
      const dia = diaISO(new Date(Date.parse(primera[0].created_at) - 5 * 3600 * 1000));
      const d0 = inicioCol(dia), d1 = inicioCol(masUnDia(dia));
      const fr = await fetch(`${SURL}/rest/v1/snapshot?select=id,created_at,data&created_at=gte.${d0.toISOString()}&created_at=lt.${d1.toISOString()}&order=created_at.asc,id.asc`, { headers: DBH });
      if (!fr.ok) throw new Error(`db ${fr.status}`);
      const filas: { id: number; created_at: string; data: unknown }[] = await fr.json();
      const texto = new TextEncoder().encode(filas.map((f) => JSON.stringify({ id: f.id, created_at: f.created_at, data: f.data })).join("\n") + "\n");
      const huella = await sha256(texto);
      let subido = false;
      if (!(await archivoCoincide(dia, huella))) {
        await subir(dia, await pasar(texto, new CompressionStream("gzip")));
        subido = true;
        if (!(await archivoCoincide(dia, huella))) throw new Error(`el archivo del ${dia} no coincide tras subirlo; no se borra nada`);
      }
      let borradas = 0;
      if (borrar) {
        const ids = filas.map((f) => f.id);
        const dr = await fetch(`${SURL}/rest/v1/snapshot?id=in.(${ids.join(",")})&created_at=lt.${corte.toISOString()}&select=id`, { method: "DELETE", headers: { ...DBH, Prefer: "return=representation" } });
        if (!dr.ok) throw new Error(`db delete ${dr.status}`);
        borradas = (await dr.json()).length;
      } else {
        await setCfg("snapshot_archivo_hasta", dia);
      }
      hechos.push({ dia, copias: filas.length, bytes: texto.length, archivo: ruta(dia), subido, borradas });
      desde = d1;
    }
    return json({ ok: true, corte: corteDia, borrar, dias: hechos });
  } catch (e) {
    console.error("archivar-snapshots:", (e as Error)?.message);
    return json({ error: (e as Error)?.message || "error" }, 500);
  }
});
