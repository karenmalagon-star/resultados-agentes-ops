-- ============================================================================
-- 044 · Segundo cargo con la hora exacta de inicio y de fin
-- Pedido de Daniel (input 41, 17-dic-2026): «permitir registrar en el "Segundo cargo" la
-- hora exacta de inicio y de finalización. Actualmente deja seleccionar horas establecidas.»
-- Regla elegida por Daniel el 18-dic-2026 («Opción B»):
--   · Se registra y se muestra la hora exacta que escribe el líder (por ejemplo 7:10 a 8:40).
--   · Las horas de cada cargo y el reparto de las gestiones se siguen calculando con medias
--     horas, usando la media hora más cercana a la hora escrita (7:10 → 7:00; 7:16 → 7:30;
--     8:40 → 8:30; justo a los 15 o a los 45 minutos, hacia atrás). Refresh solo guarda cada
--     gestión con precisión de media hora, así que horas y gestiones cubren el mismo tiempo.
--   · Se mantiene la regla de siempre: al menos una hora efectiva en cada cargo (contada con
--     esas medias horas; el descanso no cuenta).
--   · «Hasta» vacío = el segundo cargo va hasta el final del turno.
--
-- Cómo queda guardado:
--   · Columnas nuevas en minutos desde la medianoche: desde_min, hasta_min (fila del segundo
--     cargo) y hasta_min, vuelve_min (fila del primer cargo: cuándo sale y cuándo vuelve).
--     Solo sirven para registrar y mostrar.
--   · desde_hh / hasta_hh / vuelve_hh (medias horas) y frac siguen siendo los que usa todo el
--     cálculo; se derivan de los minutos. Ninguna fórmula del Resumen, Novedades, líderes ni
--     Pago cambia.
--   · Registros anteriores: minutos vacíos = sus medias horas de siempre. No cambia ninguno.
--   · La réplica de las 5:00 a. m. sigue copiando por medias horas (el líder la revisa).
-- ============================================================================

-- ---------- paso a: columnas, regla de consistencia y var_asignar ----------
alter table public.var_asignacion
  add column if not exists desde_min smallint,
  add column if not exists hasta_min smallint,
  add column if not exists vuelve_min smallint;

alter table public.var_asignacion drop constraint if exists var_asignacion_min_ck;
alter table public.var_asignacion add constraint var_asignacion_min_ck check (
  (desde_min is null or (bloque = 2 and desde_min between 0 and 1439 and desde_hh = (desde_min + 14) / 30))
  and (hasta_min is null or (hasta_min between 0 and 1440 and hasta_hh = (hasta_min + 14) / 30))
  and (vuelve_min is null or (bloque = 1 and hasta_min is not null and vuelve_min between 1 and 1440 and vuelve_min > hasta_min and vuelve_hh = (vuelve_min + 14) / 30))
  and (desde_min is null or hasta_min is null or hasta_min > desde_min)
);

-- var_asignar: mismas reglas; ahora recibe los minutos exactos (p_cambio_min, p_hasta_min).
-- Las llamadas anteriores, con medias horas (p_cambio_hh, p_hasta_hh), siguen funcionando igual.
drop function if exists public.var_asignar(date, text, char, text, uuid, uuid, boolean, text, int, int);
create or replace function public.var_asignar(p_fecha date, p_agent_id text, p_turno char, p_estado text, p_lider uuid, p_actor uuid,
  p_es_na boolean default false, p_estado2 text default null, p_cambio_hh int default null, p_hasta_hh int default null,
  p_cambio_min int default null, p_hasta_min int default null) returns bigint
language plpgsql set search_path = public, pg_temp as $fn$
declare prev record; prev2 record; hay1 boolean; hay2 boolean; nid bigint; est text := p_estado; lid uuid := p_lider; f2 numeric := null; d2 int := null; h2 int := null;
        m1 int := null; m2 int := null;
begin
  if p_fecha > var_hoy_col() then raise exception 'No se puede asignar una fecha futura (%)', p_fecha using errcode = 'P0002'; end if;
  if not exists (select 1 from var_agente a where a.agent_id = p_agent_id and a.activo) then raise exception 'El agente % no está en el roster activo', p_agent_id using errcode = 'P0003'; end if;
  if not exists (select 1 from var_usuarios u where u.auth_uid = p_lider and u.activo) then raise exception 'Líder inválido' using errcode = 'P0004'; end if;
  if p_es_na then select cargo_permanente into est from var_agente where agent_id = p_agent_id; end if;
  if p_estado2 is not null then
    if est in ('ausencia','incapacidad','vacaciones') or p_estado2 in ('ausencia','incapacidad','vacaciones') then
      raise exception 'Un día de ausencia, incapacidad o vacaciones no admite segundo cargo' using errcode = 'P0041'; end if;
    if p_estado2 = est then raise exception 'El segundo cargo debe ser distinto del primero' using errcode = 'P0042'; end if;
    m1 := coalesce(p_cambio_min, p_cambio_hh * 30); m2 := coalesce(p_hasta_min, p_hasta_hh * 30);   -- hora exacta en minutos (044); medias horas en llamadas anteriores
    if m1 is null then raise exception 'El segundo cargo necesita la hora "Desde"' using errcode = 'P0043'; end if;
    if m1 < 0 or m1 > 1439 or m2 is not null and (m2 < 1 or m2 > 1440) then raise exception 'Hora inválida en el segundo cargo' using errcode = 'P0043'; end if;
    if m2 is not null and m2 <= m1 then raise exception 'La hora "Hasta" del segundo cargo debe ser posterior a la hora "Desde"' using errcode = 'P0043'; end if;
    -- las horas y las gestiones de cada cargo se cuentan con la media hora más cercana a la hora escrita
    d2 := (m1 + 14) / 30; h2 := (m2 + 14) / 30;
    f2 := var_bloque_frac2(p_fecha, p_turno, d2, h2);
    if f2 is null then raise exception 'Las horas del segundo cargo deben quedar dentro de la jornada y dejar al menos una hora efectiva en cada cargo (se cuenta con la media hora más cercana; el descanso no cuenta)' using errcode = 'P0043'; end if;
  end if;
  select id, turno, estado, lider_uid, es_na, hasta_hh, vuelve_hh, hasta_min, vuelve_min into prev from var_asignacion where fecha = p_fecha and agent_id = p_agent_id and vigente and bloque = 1;
  hay1 := found;
  select id, turno, estado, lider_uid, desde_hh, hasta_hh, desde_min, hasta_min into prev2 from var_asignacion where fecha = p_fecha and agent_id = p_agent_id and vigente and bloque = 2;
  hay2 := found;
  if hay1 and p_lider = p_actor and exists (select 1 from var_usuarios u where u.auth_uid = p_actor and u.rol = 'admin') then lid := prev.lider_uid; end if;
  if hay1 and prev.turno = p_turno and prev.estado = est and prev.lider_uid = lid and prev.es_na = p_es_na
     and coalesce(prev.hasta_min, prev.hasta_hh * 30) is not distinct from m1 and coalesce(prev.vuelve_min, prev.vuelve_hh * 30) is not distinct from m2 and hay2 = (p_estado2 is not null)
     and (not hay2 or (prev2.estado = p_estado2 and prev2.turno = p_turno and prev2.lider_uid = lid and coalesce(prev2.desde_min, prev2.desde_hh * 30) = m1 and coalesce(prev2.hasta_min, prev2.hasta_hh * 30) is not distinct from m2)) then
    return prev.id;
  end if;
  update var_asignacion set vigente = false where fecha = p_fecha and agent_id = p_agent_id and vigente;
  insert into var_asignacion (fecha, agent_id, turno, estado, lider_uid, vigente, reemplaza_id, creado_por, es_na, bloque, hasta_hh, vuelve_hh, hasta_min, vuelve_min, frac)
    values (p_fecha, p_agent_id, p_turno, est, lid, true, prev.id, p_actor, p_es_na, 1, d2, h2, m1, m2, 1 - coalesce(f2, 0)) returning id into nid;
  if p_estado2 is not null then
    insert into var_asignacion (fecha, agent_id, turno, estado, lider_uid, vigente, reemplaza_id, creado_por, es_na, bloque, desde_hh, hasta_hh, desde_min, hasta_min, frac)
      values (p_fecha, p_agent_id, p_turno, p_estado2, lid, true, prev2.id, p_actor, false, 2, d2, h2, m1, m2, f2);
  end if;
  return nid;
end $fn$;
revoke all on function public.var_asignar(date, text, char, text, uuid, uuid, boolean, text, int, int, int, int) from public, anon, authenticated;
grant execute on function public.var_asignar(date, text, char, text, uuid, uuid, boolean, text, int, int, int, int) to service_role;

-- comprobación: la regla de la media hora más cercana
do $do$
begin
  if (430 + 14) / 30 <> 14 or (436 + 14) / 30 <> 15 or (435 + 14) / 30 <> 14 or (520 + 14) / 30 <> 17 or (526 + 14) / 30 <> 18 then raise exception '044: regla de la media hora'; end if;
end $do$;

-- ============================================================================
-- 044 · paso b (se aplica aparte, después del paso a): la tabla del día del Resumen
-- muestra la hora exacta del segundo cargo. var_resumen_mes solo agrega tres datos
-- (desde_min, hasta_min, vuelve_min) a cada tramo de `dia_bloques`; ningún cálculo cambia.
-- ============================================================================
create or replace function pg_temp.sub(p_def text, p_old text, p_new text, p_n int default 1) returns text language plpgsql as $$
begin
  if (length(p_def) - length(replace(p_def, p_old, ''))) / length(p_old) <> p_n then
    raise exception 'fragmento no encontrado % vez/veces: %', p_n, left(p_old, 90);
  end if;
  return replace(p_def, p_old, p_new);
end $$;
create or replace function pg_temp.def(p_nombre text) returns text language sql as $$
  select pg_get_functiondef(p.oid) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = p_nombre;
$$;
-- el Resumen sin los tres datos nuevos (para comprobar que lo demás queda idéntico)
create or replace function pg_temp.sin_min(r jsonb) returns jsonb language sql as $$
  select jsonb_set(r, '{agentes}', coalesce((select jsonb_agg(case when jsonb_typeof(a->'dia_bloques') = 'array'
      then jsonb_set(a, '{dia_bloques}', (select jsonb_agg(b - 'desde_min' - 'hasta_min' - 'vuelve_min') from jsonb_array_elements(a->'dia_bloques') b)) else a end)
    from jsonb_array_elements(r->'agentes') a), '[]'::jsonb));
$$;
do $do$
declare d text; hoy date := public.var_hoy_col(); m0 date := (date_trunc('month', hoy) - interval '1 month')::date; m1 date := date_trunc('month', hoy)::date;
        dia_b date; a0 jsonb; a1 jsonb; b0 jsonb; b1 jsonb; n int;
begin
  if position('desde_min' in pg_temp.def('var_resumen_mes')) > 0 then raise notice '044b ya estaba aplicada: no se hace nada'; return; end if;
  -- un día cerrado con segundo cargo (el más reciente), para que la comparación incluya tramos
  select max(fecha) into dia_b from var_asignacion where vigente and bloque = 2 and fecha < hoy and fecha >= m0;
  a0 := public.var_resumen_mes(m0, case when dia_b < m1 then dia_b end, null, null);
  b0 := public.var_resumen_mes(m1, case when dia_b >= m1 then dia_b else hoy - 1 end, null, hoy - 1);
  d := pg_temp.def('var_resumen_mes');
  d := pg_temp.sub(d, $a$asg_d as (select fecha, agent_id, turno, estado, bloque, frac, desde_hh, hasta_hh, vuelve_hh from var_asignacion where vigente and fecha = dia),$a$,
                      $b$asg_d as (select fecha, agent_id, turno, estado, bloque, frac, desde_hh, hasta_hh, vuelve_hh, desde_min, hasta_min, vuelve_min from var_asignacion where vigente and fecha = dia),$b$);
  d := pg_temp.sub(d, $a$coalesce(d.bloque, s.bloque) bloque, s.desde_hh, s.hasta_hh, s.vuelve_hh,$a$, $b$coalesce(d.bloque, s.bloque) bloque, s.desde_hh, s.hasta_hh, s.vuelve_hh, s.desde_min, s.hasta_min, s.vuelve_min,$b$);
  d := pg_temp.sub(d, $a$'desde_hh', x.desde_hh, 'hasta_hh', x.hasta_hh, 'vuelve_hh', x.vuelve_hh,$a$, $b$'desde_hh', x.desde_hh, 'hasta_hh', x.hasta_hh, 'vuelve_hh', x.vuelve_hh, 'desde_min', x.desde_min, 'hasta_min', x.hasta_min, 'vuelve_min', x.vuelve_min,$b$);
  execute d;
  a1 := public.var_resumen_mes(m0, case when dia_b < m1 then dia_b end, null, null);
  b1 := public.var_resumen_mes(m1, case when dia_b >= m1 then dia_b else hoy - 1 end, null, hoy - 1);
  if pg_temp.sin_min(a1) is distinct from a0 then raise exception '044b: el Resumen de % cambió en algo más que los minutos', m0; end if;
  if pg_temp.sin_min(b1) is distinct from b0 then raise exception '044b: el Resumen de % cambió en algo más que los minutos', m1; end if;
  select count(*) into n from jsonb_array_elements(a1->'agentes' || (b1->'agentes')) a, jsonb_array_elements(case when jsonb_typeof(a->'dia_bloques') = 'array' then a->'dia_bloques' else '[]'::jsonb end) b where b ? 'desde_min';
  if dia_b is not null and n = 0 then raise exception '044b: ningún tramo trae los datos nuevos (día de prueba %)', dia_b; end if;
  raise notice '044b verificada: Resumen idéntico salvo los minutos; % tramos con el dato nuevo (día %)', n, dia_b;
end $do$;
