-- ============================================================================
-- Módulo de Variables · 040 · Segundo cargo con "Desde" y "Hasta", y Apoyo otra área sin descuento (input 40, 7-dic-2026)
--  A) El segundo cargo del día ya no va "desde una hora hasta el final": lleva hora de inicio y de fin, y el resto de la jornada
--     (antes y después) es del primer cargo. Caso real: una hora de Verificación de 7:00 a 8:30 p. m. en un día de Novedades.
--       · bloque 2: desde_hh y hasta_hh (hasta nulo = hasta el final, como los registros anteriores)
--       · bloque 1: hasta_hh = inicio del segundo cargo y vuelve_hh = hora en que retoma el primero (nulo = no retoma)
--     Las gestiones de Refresh y de la app de Novedades se atribuyen al segundo cargo solo dentro de ese intervalo.
--     Horas en vivo del primer cargo: lo trabajado antes del segundo cargo más lo trabajado después.
--     La réplica automática copia el segundo cargo solo cuando va pegado al inicio o al final de la jornada (un patrón de todos
--     los días, como "Histórico hasta las 9 y Novedades el resto"); un tramo puntual en medio (una hora de Verificación a las
--     7 p. m.) no se copia al día siguiente: ese día queda con el cargo del día y el líder lo ajusta si se repite.
--  B) "Apoyo otra área" no afecta el pago (decisión de Daniel): los días o tramos de apoyo no entran a ningún indicador (ya era
--     así) y además cuentan para el prorrateo: se reparten entre los cargos pagados de la persona en proporción a sus días.
--     Quien trabajó 20 días en Verificación y 5 en apoyo cobra 25 de 25 con los resultados de sus 20 días. No aplica a las
--     personas marcadas como "apoyo de otra área" (vienen de otra área y no tienen variable aquí).
--  Se verifica sola: Resumen, líderes, reemplazos y Novedades del mes anterior y del mes en curso (hasta ayer) quedan idénticos;
--  en el Pago, quien no tiene días de apoyo queda idéntico y quien sí los tiene suma exactamente esos días.
-- ============================================================================
alter table public.var_asignacion add column if not exists vuelve_hh smallint;
alter table public.var_asignacion drop constraint if exists var_asignacion_bloque_ck;
alter table public.var_asignacion add constraint var_asignacion_bloque_ck check (
  bloque in (1, 2) and frac > 0 and frac <= 1
  and (bloque = 1 or (desde_hh is not null and frac < 1 and vuelve_hh is null and (hasta_hh is null or hasta_hh > desde_hh)))
  and (bloque = 2 or desde_hh is null)
  and (hasta_hh is null or frac < 1)
  and (vuelve_hh is null or (bloque = 1 and hasta_hh is not null and vuelve_hh > hasta_hh)));

-- Parte de las horas efectivas del día que ocupa el segundo cargo, de p_desde a p_hasta (nulo = hasta el final de la jornada).
-- Nulo si el intervalo no deja al menos una hora efectiva para cada cargo.
create or replace function public.var_bloque_frac2(d date, turno char, p_desde int, p_hasta int) returns numeric
language plpgsql stable set search_path = public, pg_temp as $fn$
declare v record; tot numeric; x1 int; x2 int; e1 numeric; e2 numeric;
begin
  select * into v from var_bloque_ventana(d, turno);
  if v.ini_hh is null or p_desde is null then return null; end if;
  if p_hasta is not null and p_hasta <= p_desde then return null; end if;
  tot := (v.fin_hh - v.ini_hh) - 1;                                                    -- medias horas efectivas del día (sin el descanso)
  x1 := least(greatest(p_desde, v.ini_hh), v.fin_hh);
  x2 := least(greatest(coalesce(p_hasta, v.fin_hh), v.ini_hh), v.fin_hh);
  e1 := (x1 - v.ini_hh) - case when x1 > v.brk_hh then 1 else 0 end;
  e2 := (x2 - v.ini_hh) - case when x2 > v.brk_hh then 1 else 0 end;
  if e2 - e1 < 2 or tot - (e2 - e1) < 2 then return null; end if;
  return round((e2 - e1) / tot, 4);
end $fn$;
revoke all on function public.var_bloque_frac2(date, char, int, int) from public, anon, authenticated;

-- Horas en vivo de un tramo: sin segundo cargo es var_horas_vivas; el segundo cargo se corta en su hora de fin; el primer cargo
-- suma lo trabajado antes del segundo cargo y lo trabajado después de retomarlo.
create or replace function public.var_horas_vivas_b(d date, turno char, primera_hh int, ahora timestamp, cfg jsonb, p_hasta int, p_vuelve int) returns numeric
language plpgsql stable set search_path = public, pg_temp as $fn$
declare dow int := extract(isodow from d); fest boolean; tope timestamp; brk timestamp; ini timestamp; a timestamp; b timestamp; h numeric := 0;
begin
  if p_hasta is null then return var_horas_vivas(d, turno, primera_hh, ahora, cfg); end if;
  if p_vuelve is null then return var_horas_vivas(d, turno, primera_hh, least(ahora, d + p_hasta * interval '30 minutes'), cfg); end if;
  if primera_hh is null or dow = 7 then return null; end if;
  fest := var_es_festivo(d);
  if turno = 'M' then
    tope := d + case when dow <= 4 then time '14:00' else time '13:00' end; brk := d + time '10:00';
  else
    tope := d + case when dow <= 4 then time '21:00' when dow = 5 then time '20:00' else time '19:00' end;
    brk := d + case when dow <= 5 and not fest then time '18:00' else time '17:00' end;
  end if;
  ini := d + primera_hh * interval '30 minutes';
  for i in 1..2 loop
    if i = 1 then a := ini; b := least(ahora, tope, d + p_hasta * interval '30 minutes');
    else a := greatest(ini, d + p_vuelve * interval '30 minutes'); b := least(ahora, tope); end if;
    if b > a then
      h := h + extract(epoch from (b - a)) / 3600 - greatest(0, extract(epoch from (least(b, brk + interval '30 minutes') - greatest(a, brk))) / 60) / 60;
    end if;
  end loop;
  if h < 1 then return null; end if;
  return h;
end $fn$;
revoke all on function public.var_horas_vivas_b(date, char, int, timestamp, jsonb, int, int) from public, anon, authenticated;

-- Asignar: el segundo cargo lleva desde (p_cambio_hh) y hasta (p_hasta_hh; nulo = hasta el final de la jornada).
drop function if exists public.var_asignar(date, text, char, text, uuid, uuid, boolean, text, int);
create or replace function public.var_asignar(p_fecha date, p_agent_id text, p_turno char, p_estado text, p_lider uuid, p_actor uuid,
                                              p_es_na boolean default false, p_estado2 text default null, p_cambio_hh int default null, p_hasta_hh int default null)
returns bigint language plpgsql set search_path = public, pg_temp as $fn$
declare prev record; prev2 record; hay1 boolean; hay2 boolean; nid bigint; est text := p_estado; lid uuid := p_lider; f2 numeric := null; d2 int := null; h2 int := null;
begin
  if p_fecha > var_hoy_col() then raise exception 'No se puede asignar una fecha futura (%)', p_fecha using errcode = 'P0002'; end if;
  if not exists (select 1 from var_agente a where a.agent_id = p_agent_id and a.activo) then raise exception 'El agente % no está en el roster activo', p_agent_id using errcode = 'P0003'; end if;
  if not exists (select 1 from var_usuarios u where u.auth_uid = p_lider and u.activo) then raise exception 'Líder inválido' using errcode = 'P0004'; end if;
  if p_es_na then select cargo_permanente into est from var_agente where agent_id = p_agent_id; end if;
  if p_estado2 is not null then
    if est in ('ausencia','incapacidad','vacaciones') or p_estado2 in ('ausencia','incapacidad','vacaciones') then
      raise exception 'Un día de ausencia, incapacidad o vacaciones no admite segundo cargo' using errcode = 'P0041'; end if;
    if p_estado2 = est then raise exception 'El segundo cargo debe ser distinto del primero' using errcode = 'P0042'; end if;
    if p_hasta_hh is not null and p_hasta_hh <= p_cambio_hh then raise exception 'La hora "Hasta" del segundo cargo debe ser posterior a la hora "Desde"' using errcode = 'P0043'; end if;
    f2 := var_bloque_frac2(p_fecha, p_turno, p_cambio_hh, p_hasta_hh);
    if f2 is null then raise exception 'Las horas del segundo cargo deben quedar dentro de la jornada y dejar al menos una hora efectiva en cada cargo (el descanso no cuenta)' using errcode = 'P0043'; end if;
    d2 := p_cambio_hh; h2 := p_hasta_hh;
  end if;
  select id, turno, estado, lider_uid, es_na, hasta_hh, vuelve_hh into prev from var_asignacion where fecha = p_fecha and agent_id = p_agent_id and vigente and bloque = 1;
  hay1 := found;
  select id, turno, estado, lider_uid, desde_hh, hasta_hh into prev2 from var_asignacion where fecha = p_fecha and agent_id = p_agent_id and vigente and bloque = 2;
  hay2 := found;
  if hay1 and p_lider = p_actor and exists (select 1 from var_usuarios u where u.auth_uid = p_actor and u.rol = 'admin') then lid := prev.lider_uid; end if;
  if hay1 and prev.turno = p_turno and prev.estado = est and prev.lider_uid = lid and prev.es_na = p_es_na
     and prev.hasta_hh is not distinct from d2 and prev.vuelve_hh is not distinct from h2 and hay2 = (p_estado2 is not null)
     and (not hay2 or (prev2.estado = p_estado2 and prev2.turno = p_turno and prev2.lider_uid = lid and prev2.desde_hh = d2 and prev2.hasta_hh is not distinct from h2)) then
    return prev.id;
  end if;
  update var_asignacion set vigente = false where fecha = p_fecha and agent_id = p_agent_id and vigente;
  insert into var_asignacion (fecha, agent_id, turno, estado, lider_uid, vigente, reemplaza_id, creado_por, es_na, bloque, hasta_hh, vuelve_hh, frac)
    values (p_fecha, p_agent_id, p_turno, est, lid, true, prev.id, p_actor, p_es_na, 1, d2, h2, 1 - coalesce(f2, 0)) returning id into nid;
  if p_estado2 is not null then
    insert into var_asignacion (fecha, agent_id, turno, estado, lider_uid, vigente, reemplaza_id, creado_por, es_na, bloque, desde_hh, hasta_hh, frac)
      values (p_fecha, p_agent_id, p_turno, p_estado2, lid, true, prev2.id, p_actor, false, 2, d2, h2, f2);
  end if;
  return nid;
end $fn$;
revoke all on function public.var_asignar(date, text, char, text, uuid, uuid, boolean, text, int, int) from public, anon, authenticated;

-- Réplica automática: copia el segundo cargo con sus horas y recalcula su fracción para el día nuevo.
create or replace function public.var_replicar_asignacion(p_fecha date) returns jsonb
language plpgsql set search_path = public, pg_temp as $fn$
declare origen date; n int := 0; lunes date := (p_fecha - (extract(isodow from p_fecha)::int - 1))::date;
begin
  if extract(isodow from p_fecha) not between 2 and 6 then return jsonb_build_object('fecha', p_fecha, 'replicadas', 0, 'motivo', 'solo de martes a sábado'); end if;
  if exists (select 1 from var_asignacion where fecha = p_fecha and vigente) then return jsonb_build_object('fecha', p_fecha, 'replicadas', 0, 'motivo', 'ya hay asignación'); end if;
  select max(s.fecha) into origen from var_asignacion s join var_agente g on g.agent_id = s.agent_id
   where s.vigente and s.fecha < p_fecha and s.fecha >= lunes and not g.es_apoyo and s.estado not in ('ausencia','incapacidad');
  if origen is null then return jsonb_build_object('fecha', p_fecha, 'replicadas', 0, 'motivo', 'sin asignación copiable en esta semana: el líder debe asignar a mano'); end if;
  insert into var_asignacion (fecha, agent_id, turno, estado, lider_uid, vigente, creado_por, es_na, replicada, bloque, desde_hh, hasta_hh, vuelve_hh, frac)
  select p_fecha, x.agent_id, x.turno, x.estado, x.lider, true, x.lider, x.es_na, true,
         case when x.f2 is null then 1 else x.bloque end,
         case when x.f2 is not null and x.bloque = 2 then x.d2 end,
         case when x.f2 is not null then case when x.bloque = 2 then x.h2 else x.d2 end end,
         case when x.f2 is not null and x.bloque = 1 then x.h2 end,
         case when x.f2 is null then 1 when x.bloque = 2 then x.f2 else 1 - x.f2 end
  from (
    select s.agent_id, s.turno, q.estado, s.es_na, s.bloque, q.d2, q.h2, q.f2,
           coalesce(
             (select ls.lider_uid from var_lider_semana ls join var_usuarios u on u.auth_uid = ls.lider_uid and u.activo
               where ls.semana = lunes and ls.turno = s.turno
               order by exists (select 1 from var_lider_dia ld where ld.lider_uid = ls.lider_uid and ld.fecha = p_fecha) asc, (ls.reemplazo_de is null) desc, ls.lider_uid limit 1),
             (select u.auth_uid from var_usuarios u where u.auth_uid = s.lider_uid and u.activo
               and not exists (select 1 from var_lider_dia ld where ld.lider_uid = u.auth_uid and ld.fecha = p_fecha))) lider
    from var_asignacion s join var_agente g on g.agent_id = s.agent_id
    cross join lateral (select case when s.es_na then g.cargo_permanente else s.estado end estado,
                               (s.bloque = 2 or s.hasta_hh is not null) partido,                                   -- el día tenía segundo cargo
                               case when s.bloque = 2 then s.desde_hh else s.hasta_hh end d2, case when s.bloque = 2 then s.hasta_hh else s.vuelve_hh end h2,
                               -- tramo puntual en medio de la jornada del día de origen: no se replica
                               coalesce((select (case when s.bloque = 2 then s.hasta_hh else s.vuelve_hh end) < v.fin_hh and (case when s.bloque = 2 then s.desde_hh else s.hasta_hh end) > v.ini_hh
                                           from var_bloque_ventana(origen, s.turno) v), false) medio,
                               -- el otro tramo quedaría con el mismo cargo (N/A cuyo cargo permanente cambió): se juntan en uno solo
                               exists (select 1 from var_asignacion o where o.vigente and o.fecha = origen and o.agent_id = s.agent_id and o.bloque <> s.bloque
                                         and (case when o.es_na then g.cargo_permanente else o.estado end) = (case when s.es_na then g.cargo_permanente else s.estado end)) dup) q0
    cross join lateral (select q0.estado, q0.partido, q0.d2, q0.h2, q0.dup, q0.medio, case when q0.partido and not q0.dup and not q0.medio then var_bloque_frac2(p_fecha, s.turno, q0.d2, q0.h2) end f2) q
    where s.vigente and s.fecha = origen and g.activo and (g.hasta is null or g.hasta >= p_fecha) and not g.es_apoyo and s.estado not in ('ausencia','incapacidad')
      and (not q.partido                                   -- día de un solo cargo
           or q.f2 is not null                             -- el segundo cargo cabe en la jornada del día nuevo
           or (q.dup and s.bloque = 1)                     -- los dos tramos quedarían con el mismo cargo: uno solo
           or (q.medio and not q.dup and s.bloque = 1)     -- tramo puntual en medio de la jornada: solo se copia el cargo del día
           or (not q.dup and not q.medio and ((s.bloque = 1 and s.frac >= 0.5) or (s.bloque = 2 and s.frac > 0.5))))   -- no cabe: queda el cargo que ocupaba la mayor parte
  ) x where x.lider is not null;
  get diagnostics n = row_count;
  return jsonb_build_object('fecha', p_fecha, 'origen', origen, 'replicadas', n);
end $fn$;
revoke all on function public.var_replicar_asignacion(date) from public, anon, authenticated;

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
-- Lo que no debe cambiar: Resumen, reemplazos y Novedades (mes anterior completo; mes en curso hasta ayer) y líderes del mes anterior.
create or replace function pg_temp.huella(m date) returns text language sql as $$
  select md5(jsonb_strip_nulls(public.var_resumen_mes(m, case when q.actual then q.h end, null, q.h) - 'asignaciones_hoy')::text)   -- sin nulos: la clave nueva vuelve_hh llega nula
      || ' ' || md5(public.var_novedades_mes(m, case when q.actual then q.h end, null, q.h)::text)
      || ' ' || case when q.actual then '-' else md5(public.var_lideres_mes(m)::text) || ' ' || md5(public.var_reemplazos_mes(m)::text) end
  from (select m = date_trunc('month', public.var_hoy_col())::date actual,
               least(public.var_hoy_col() - 1, (m + interval '1 month' - interval '1 day')::date) h) q;
$$;
-- Pago: líderes completos y, por agente, su objeto sin las claves nuevas de apoyo.
create or replace function pg_temp.pago(m date) returns jsonb language sql as $$
  select jsonb_build_object('l', c->'lideres',
    'a', (select jsonb_object_agg(a->>'agent_id', (a - 'apoyo_dias' - 'pendientes') || jsonb_build_object('cargos',
            (select coalesce(jsonb_agg(x - 'dias_apoyo' - 'dias_pago'), '[]'::jsonb) from jsonb_array_elements(a->'cargos') x))) from jsonb_array_elements(c->'agentes') a),
    'ap', (select coalesce(jsonb_object_agg(a->>'agent_id', a->'apoyo_dias'), '{}'::jsonb) from jsonb_array_elements(c->'agentes') a where coalesce((a->>'apoyo_dias')::numeric, 0) > 0),
    'inv', (select coalesce(string_agg(a->>'nombre', ', '), '') from jsonb_array_elements(c->'agentes') a
             where coalesce((a->>'apoyo_dias')::numeric, 0) > 0 and jsonb_array_length(a->'cargos') > 0
               and abs((select sum((x->>'dias_pago')::numeric) from jsonb_array_elements(a->'cargos') x)
                       - (select sum((x->>'dias')::numeric) from jsonb_array_elements(a->'cargos') x) - (a->>'apoyo_dias')::numeric) > 0.001))
  from (select public.var_calcular_mes(m, null, case when m = date_trunc('month', public.var_hoy_col())::date then public.var_hoy_col() - 1 end) c) q;
$$;

do $do$
declare d text; m0 date := date_trunc('month', public.var_hoy_col())::date; m_ant date := (date_trunc('month', public.var_hoy_col()) - interval '1 month')::date; m date;
  antes text[]; despues text[]; p_antes jsonb[]; p jsonb; dif text; i int := 0;
  k_old text := $b$(case when b.desde_hh is not null and e.halfhour >= b.desde_hh then 2 else 1 end)::smallint bloque$b$;
  k_new text := $b$(case when b.desde_hh is not null and e.halfhour >= b.desde_hh and (b.hasta_hh is null or e.halfhour < b.hasta_hh) then 2 else 1 end)::smallint bloque$b$;
  k_hh text := $b$extract(hour from ge.created_at at time zone 'America/Bogota')::int * 2 + (extract(minute from ge.created_at at time zone 'America/Bogota')::int / 30)$b$;
begin
  antes := array[pg_temp.huella(m_ant), pg_temp.huella(m0)];
  p_antes := array[pg_temp.pago(m_ant), pg_temp.pago(m0)];

  -- ── var_resumen_mes ─────────────────────────────────────────────────────────────────────────────────────────────────────
  d := pg_temp.def('var_resumen_mes');
  d := pg_temp.sub(d, $a$  b2 as (select fecha, agent_id, desde_hh from var_asignacion where vigente and bloque = 2 and fecha between d_ini and d_fin),$a$,
                      $b$  b2 as (select fecha, agent_id, desde_hh, hasta_hh from var_asignacion where vigente and bloque = 2 and fecha between d_ini and d_fin),$b$);
  d := pg_temp.sub(d, k_old, k_new, 2);
  d := pg_temp.sub(d, $a$es_na, bloque, frac, hasta_hh from var_asignacion where vigente and fecha between d_ini and d_fin),$a$, $b$es_na, bloque, frac, hasta_hh, vuelve_hh from var_asignacion where vigente and fecha between d_ini and d_fin),$b$);
  d := pg_temp.sub(d, $a$coalesce(s.frac, 1) frac, s.hasta_hh,$a$, $b$coalesce(s.frac, 1) frac, s.hasta_hh, s.vuelve_hh,$b$);
  d := pg_temp.sub(d, $a$bloque, frac, desde_hh, hasta_hh from var_asignacion where vigente and fecha = dia),$a$, $b$bloque, frac, desde_hh, hasta_hh, vuelve_hh from var_asignacion where vigente and fecha = dia),$b$);
  d := pg_temp.sub(d, $a$coalesce(d.bloque, s.bloque) bloque, s.desde_hh, s.hasta_hh,$a$, $b$coalesce(d.bloque, s.bloque) bloque, s.desde_hh, s.hasta_hh, s.vuelve_hh,$b$);
  d := pg_temp.sub(d, $a$a.domingo, a.turno, a.primera_hh, a.hasta_hh$a$, $b$a.domingo, a.turno, a.primera_hh, a.hasta_hh, a.vuelve_hh$b$);
  d := pg_temp.sub(d, $a$var_ritmo_vivo(a.fecha, a.turno, a.primera_hh, a.gest, least(ahora, a.fecha + a.hasta_hh * interval '30 minutes'), cfg)$a$,
                      $b$(case when a.gest > 0 then round(a.gest::numeric / var_horas_vivas_b(a.fecha, a.turno, a.primera_hh, ahora, cfg, a.hasta_hh, a.vuelve_hh), 1) end)$b$);
  d := pg_temp.sub(d, $a$var_horas_vivas(a.fecha, a.turno, a.primera_hh, least(ahora, a.fecha + a.hasta_hh * interval '30 minutes'), cfg)$a$,
                      $b$var_horas_vivas_b(a.fecha, a.turno, a.primera_hh, ahora, cfg, a.hasta_hh, a.vuelve_hh)$b$);
  d := pg_temp.sub(d, $a$var_horas_vivas(fecha, turno, primera_hh, least(ahora, fecha + hasta_hh * interval '30 minutes'), cfg)$a$,
                      $b$var_horas_vivas_b(fecha, turno, primera_hh, ahora, cfg, hasta_hh, vuelve_hh)$b$, 4);
  d := pg_temp.sub(d, $a$var_horas_vivas(x.fecha, x.turno, x.primera_hh, least(ahora, x.fecha + x.hasta_hh * interval '30 minutes'), cfg)$a$,
                      $b$var_horas_vivas_b(x.fecha, x.turno, x.primera_hh, ahora, cfg, x.hasta_hh, x.vuelve_hh)$b$, 2);
  d := pg_temp.sub(d, $a$'bloque', x.bloque, 'desde_hh', x.desde_hh, 'hasta_hh', x.hasta_hh,$a$, $b$'bloque', x.bloque, 'desde_hh', x.desde_hh, 'hasta_hh', x.hasta_hh, 'vuelve_hh', x.vuelve_hh,$b$);
  execute d;

  -- ── var_lideres_mes y var_reemplazos_mes ────────────────────────────────────────────────────────────────────────────────
  d := pg_temp.def('var_lideres_mes');
  d := pg_temp.sub(d, k_old, k_new);
  d := pg_temp.sub(d, $a$a.bloque, a.frac, a.hasta_hh,$a$, $b$a.bloque, a.frac, a.hasta_hh, a.vuelve_hh,$b$);
  d := pg_temp.sub(d, $a$s.turno, d.primera_hh, s.hasta_hh,$a$, $b$s.turno, d.primera_hh, s.hasta_hh, s.vuelve_hh,$b$);
  d := pg_temp.sub(d, $a$var_horas_vivas(fecha, turno, primera_hh, least(var_ahora_col(), fecha + hasta_hh * interval '30 minutes'), cfg)$a$,
                      $b$var_horas_vivas_b(fecha, turno, primera_hh, var_ahora_col(), cfg, hasta_hh, vuelve_hh)$b$, 2);
  execute d;
  d := pg_temp.def('var_reemplazos_mes');
  d := pg_temp.sub(d, k_old, k_new);
  execute d;

  -- ── var_novedades_mes ───────────────────────────────────────────────────────────────────────────────────────────────────
  d := pg_temp.def('var_novedades_mes');
  d := pg_temp.sub(d, $a$p.id as perfil, s.frac, s.desde_hh, s.hasta_hh,$a$, $b$p.id as perfil, s.frac, s.desde_hh, s.hasta_hh, s.vuelve_hh,$b$);
  d := pg_temp.sub(d, $a$ad.frac, ad.hasta_hh, ad.lider_uid, ad.lider_ok, ge.id,$a$, $b$ad.frac, ad.hasta_hh, ad.vuelve_hh, ad.lider_uid, ad.lider_ok, ge.id,$b$);
  d := pg_temp.sub(d, $a$  dd as (select fecha, agent_id, turno, frac, hasta_hh, lider_uid, lider_ok,$a$, $b$  dd as (select fecha, agent_id, turno, frac, hasta_hh, vuelve_hh, lider_uid, lider_ok,$b$);
  d := pg_temp.sub(d, $a$         from gy group by 1, 2, 3, 4, 5, 6, 7),$a$, $b$         from gy group by 1, 2, 3, 4, 5, 6, 7, 8),$b$);
  d := pg_temp.sub(d, k_hh || $a$ < ad.hasta_hh)$a$, k_hh || $b$ < ad.hasta_hh or (ad.vuelve_hh is not null and $b$ || k_hh || $b$ >= ad.vuelve_hh))$b$);
  d := pg_temp.sub(d, $a$var_horas_vivas(dd.fecha, dd.turno, dd.primera_hh, least(ahora, dd.fecha + dd.hasta_hh * interval '30 minutes'), cfg)$a$,
                      $b$var_horas_vivas_b(dd.fecha, dd.turno, dd.primera_hh, ahora, cfg, dd.hasta_hh, dd.vuelve_hh)$b$);
  execute d;

  -- ── var_calcular_mes: los días de Apoyo otra área cuentan para el prorrateo ─────────────────────────────────────────────
  d := pg_temp.def('var_calcular_mes');
  d := pg_temp.sub(d, $a$aud_pct numeric; mult_org text; mult_falta text;$a$, $b$aud_pct numeric; mult_org text; mult_falta text; ap_dias numeric; pag_dias numeric; dias_p numeric; es_ap boolean;$b$);
  d := pg_temp.sub(d,
    $a$    for c in select * from jsonb_array_elements(ag->'cargos') loop$a$,
    $b$    -- Apoyo otra área: sus días se reparten entre los cargos pagados de la persona, en proporción a los días de cada uno
    es_ap := null;
    select g.es_apoyo into es_ap from var_agente g where g.agent_id = ag->>'agent_id';
    select coalesce(sum((x->>'dias')::numeric) filter (where x->>'cargo' = 'apoyo'), 0),
           coalesce(sum((x->>'dias')::numeric) filter (where x->>'cargo' = 'novedades' or coalesce((x->>'medible')::boolean, false)), 0)
      into ap_dias, pag_dias from jsonb_array_elements(ag->'cargos') x;
    if coalesce(es_ap, false) then ap_dias := 0; end if;   -- personas de apoyo de otra área: no tienen variable aquí
    for c in select * from jsonb_array_elements(ag->'cargos') loop$b$);
  d := pg_temp.sub(d,
    $a$      subtotal := valor * ((c->>'dias')::numeric / dh) * suma;$a$,
    $b$      dias_p := (c->>'dias')::numeric + case when pag_dias > 0 then ap_dias * (c->>'dias')::numeric / pag_dias else 0 end;
      subtotal := valor * (dias_p / dh) * suma;$b$);
  d := pg_temp.sub(d, $a$'valor', valor, 'dias', (c->>'dias')::numeric, 'dias_habiles', dh,$a$,
                      $b$'valor', valor, 'dias', (c->>'dias')::numeric, 'dias_apoyo', round(dias_p - (c->>'dias')::numeric, 4), 'dias_pago', round(dias_p, 4), 'dias_habiles', dh,$b$);
  d := pg_temp.sub(d,
    $a$        subtotal := v_nov * (nov_dias / dh) * suma;$a$,
    $b$        dias_p := nov_dias + case when pag_dias > 0 then ap_dias * nov_dias / pag_dias else 0 end;
        subtotal := v_nov * (dias_p / dh) * suma;$b$);
  d := pg_temp.sub(d, $a$'valor', v_nov, 'dias', nov_dias, 'dias_habiles', dh,$a$,
                      $b$'valor', v_nov, 'dias', nov_dias, 'dias_apoyo', round(dias_p - nov_dias, 4), 'dias_pago', round(dias_p, 4), 'dias_habiles', dh,$b$);
  d := pg_temp.sub(d,
    $a$    if medibles = 0 and nov_dias = 0 then pend := pend || '"sin días en cargo medible este mes"'::jsonb; end if;$a$,
    $b$    if medibles = 0 and nov_dias = 0 then pend := pend || '"sin días en cargo medible este mes"'::jsonb; end if;
    if ap_dias > 0 and pag_dias > 0 then pend := pend || to_jsonb(format('%s día(s) en Apoyo otra área: cuentan para el pago con los resultados de sus otros días', round(ap_dias, 2))); end if;
    if ap_dias > 0 and pag_dias = 0 then pend := pend || '"solo tiene días en Apoyo otra área: no hay resultados de un cargo con indicadores para pagarlos"'::jsonb; end if;$b$);
  d := pg_temp.sub(d, $a$'cargos', cargos, 'auditoria', ag->'auditoria',$a$, $b$'cargos', cargos, 'apoyo_dias', ap_dias, 'auditoria', ag->'auditoria',$b$);
  execute d;

  -- ── Verificación 1: Resumen, Novedades, líderes y reemplazos no cambian ─────────────────────────────────────────────────
  despues := array[pg_temp.huella(m_ant), pg_temp.huella(m0)];
  if despues is distinct from antes then raise exception 'Resumen, Novedades o líderes cambiaron con la migración (antes % · después %): se deshace todo', antes, despues; end if;

  -- ── Verificación 2: en el Pago, quien no tiene días de apoyo queda idéntico; quien los tiene suma exactamente esos días ──
  foreach m in array array[m_ant, m0] loop
    i := i + 1; p := pg_temp.pago(m);
    if m = m_ant and p->'l' is distinct from p_antes[i]->'l' then raise exception 'El pago de los líderes cambió en %: se deshace todo', to_char(m, 'YYYY-MM'); end if;
    select string_agg(k.key, ', ') into dif from jsonb_each(p->'a') k where not (p->'ap' ? k.key) and k.value is distinct from p_antes[i]->'a'->k.key;
    if dif is not null then raise exception 'Cambió el pago de agentes SIN días de apoyo en % (%): se deshace todo', to_char(m, 'YYYY-MM'), dif; end if;
    if p->>'inv' <> '' then raise exception 'Los días de apoyo no cuadran en % (%): se deshace todo', to_char(m, 'YYYY-MM'), p->>'inv'; end if;
  end loop;
end $do$;
