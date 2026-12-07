-- ============================================================================
-- Módulo de Variables · 036 · Multiplicador digitado, líderes en el Resumen y auditoría en el Pago (input 40, 7-dic-2026)
--  A) var_manual_set: Administración digita el multiplicador de auditoría (0 a 150 %, un decimal) por agente y por líder,
--     como dice el reglamento (K2). Hasta hoy la tabla var_manual existía pero no había forma de escribir en ella: por eso
--     todos los multiplicadores salían "pendiente (se estima 100 %)". Valor vacío = volver a pendiente. Queda historial.
--  B) var_resumen_mes devuelve 'lideres_mes': el consolidado de cada líder con la MISMA regla del Pago del mes (los agentes
--     que firmó; el reemplazo cuenta para el titular; los días de ausencia del líder no cuentan). Antes el Acumulado del mes
--     mostraba el consolidado del turno y se lo atribuía al líder de esta semana, y por eso no cuadraba con Pago del mes.
--     La migración se verifica sola: si 'lideres_mes' no coincide con var_lideres_mes en los últimos tres meses, se deshace.
--  C) var_calcular_mes devuelve además la auditoría de cada agente (auditadas, errores, % de error, cumple) y la meta del mes,
--     para verla junto al multiplicador al digitarlo.
-- ============================================================================
alter table public.var_manual add column if not exists anulado_por uuid, add column if not exists anulado_en timestamptz;   -- quién dejó sin vigencia el valor y cuándo

create or replace function public.var_manual_set(p_mes date, p_sujeto_tipo text, p_sujeto_id text, p_clave text, p_valor numeric, p_actor uuid)
returns bigint language plpgsql set search_path = public, pg_temp as $fn$
declare prev record; hay boolean; nid bigint; ult bigint; v numeric := p_valor;
begin
  if extract(day from p_mes) <> 1 then raise exception 'El mes debe ser el día 1' using errcode = 'P0010'; end if;
  if p_mes > var_hoy_col() then raise exception 'No se puede digitar un mes futuro' using errcode = 'P0002'; end if;
  if p_clave <> 'multiplicador' then raise exception 'Solo se digita el multiplicador de auditoría' using errcode = 'P0051'; end if;
  if var_estado_mes(p_mes)::text = 'liquidado' then raise exception 'El mes % está liquidado: no se puede modificar', to_char(p_mes, 'YYYY-MM') using errcode = 'P0001'; end if;
  if p_sujeto_tipo = 'agente' then
    if not exists (select 1 from var_agente a where a.agent_id = p_sujeto_id) then raise exception 'Agente desconocido' using errcode = 'P0003'; end if;
  elsif p_sujeto_tipo = 'lider' then
    if not exists (select 1 from var_usuarios u where u.auth_uid::text = p_sujeto_id) then raise exception 'Líder desconocido' using errcode = 'P0004'; end if;
  else
    raise exception 'Tipo inválido' using errcode = 'P0051';
  end if;
  if v is not null then
    v := round(v, 1);
    if v < 0 or v > 150 then raise exception 'El multiplicador va de 0 a 150 %%' using errcode = 'P0052'; end if;
  end if;
  select id, valor into prev from var_manual where mes = p_mes and sujeto_tipo = p_sujeto_tipo and sujeto_id = p_sujeto_id and cargo is null and clave = p_clave and vigente;
  hay := found;
  if hay and v is not distinct from prev.valor then return prev.id; end if;
  if not hay and v is null then return null; end if;
  if hay then update var_manual set vigente = false, anulado_por = p_actor, anulado_en = now() where id = prev.id; end if;
  if v is null then return null; end if;   -- vacío: vuelve a "pendiente (se estima 100 %)"; el valor anterior queda en el historial con quién lo quitó
  select max(id) into ult from var_manual where mes = p_mes and sujeto_tipo = p_sujeto_tipo and sujeto_id = p_sujeto_id and cargo is null and clave = p_clave;   -- enlaza con el último valor aunque ya no esté vigente
  insert into var_manual (mes, sujeto_tipo, sujeto_id, cargo, clave, valor, vigente, reemplaza_id, creado_por)
    values (p_mes, p_sujeto_tipo, p_sujeto_id, null, p_clave, v, true, ult, p_actor) returning id into nid;
  return nid;
end $fn$;
revoke all on function public.var_manual_set(date, text, text, text, numeric, uuid) from public, anon, authenticated;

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
-- Huella de lo que NO debe cambiar en var_resumen_mes ni en var_calcular_mes (se quitan las claves nuevas).
create or replace function pg_temp.huella(m date, con_pago boolean) returns text language sql as $$
  select md5((public.var_resumen_mes(m, case when m = date_trunc('month', public.var_hoy_col())::date then greatest(public.var_hoy_col() - 1, m) end, null, least(public.var_hoy_col() - 1, (m + interval '1 month' - interval '1 day')::date)) - 'lideres_mes' - 'asignaciones_hoy')::text) || ' ' ||
         case when con_pago then
           md5((select jsonb_build_object('t', c->'totales', 'l', c->'lideres',
                  'a', (select jsonb_agg((a - 'auditoria' - 'errores') order by a->>'agent_id') from jsonb_array_elements(c->'agentes') a))
                from (select public.var_calcular_mes(m) c) q)::text) else '-' end;
$$;

do $do$
declare d text; m0 date := date_trunc('month', public.var_hoy_col())::date; m date; antes text[] := '{}'; despues text[] := '{}'; dif text;
begin
  antes := array[pg_temp.huella(m0, false), pg_temp.huella((m0 - interval '1 month')::date, true)];   -- mes en curso (hasta ayer) y mes anterior con su pago

  -- ── var_resumen_mes: consolidado por líder con la regla del Pago ───────────────────────────────────────────────────────
  d := pg_temp.def('var_resumen_mes');
  if position('lmes as (' in d) > 0 then raise exception 'La 036 ya está aplicada'; end if;
  d := pg_temp.sub(d,
    $a$  lid as (select distinct on (ls.turno) ls.turno, u.nombre, u.etiqueta from var_lider_semana ls$a$,
    $b$  adl as (select coalesce((select ls.reemplazo_de from var_lider_semana ls where ls.lider_uid = a.lider_uid and ls.reemplazo_de is not null
                               and ls.semana = (a.fecha - (extract(isodow from a.fecha)::int - 1))::date limit 1), a.lider_uid) lider_uid,
                 a.estado cargo, a.fecha, a.gest, a.conf, a.canc, a.horas, a.domingo
          from ad a where a.lider_uid is not null and coalesce((cfg->'cargos'->a.estado->>'medible')::boolean, false)),
  lml as (select x.lider_uid, x.cargo, sum(x.gest)::int gest, sum(x.conf)::int conf, sum(x.canc)::int canc, sum(case when x.domingo then 0 else x.gest end)::int gest_ritmo, sum(x.horas)::numeric horas
          from adl x where not exists (select 1 from var_lider_dia ld where ld.lider_uid = x.lider_uid and ld.fecha = x.fecha) group by 1, 2),
  lmx as (select l.*, m.w_ef, m.w_ca,
      case when l.gest > 0 and m.meta_ef > 0 then least(150.0, (l.conf + l.canc) * 10000::numeric / (l.gest * m.meta_ef)) end as ef_cumpl,
      case when l.conf + l.canc = 0 then null when l.canc = 0 then 150.0 when m.meta_ca > 0 then least(150.0, m.meta_ca * (l.conf + l.canc)::numeric / l.canc) end as ca_cumpl
    from lml l left join metas m on m.cargo = l.cargo),
  lmes as (select lider_uid, sum(gest)::int gest, sum(conf)::int conf, sum(canc)::int canc,
      case when sum(gest) > 0 then round(sum(conf + canc) * 100::numeric / sum(gest), 1) end ef_real,
      case when sum(conf + canc) > 0 then round(sum(canc) * 100::numeric / sum(conf + canc), 1) end ca_real,
      round(sum(gest * ef_cumpl) filter (where ef_cumpl is not null) / nullif(sum(gest) filter (where ef_cumpl is not null), 0), 1) ef_cumpl,
      round(sum(gest * ca_cumpl) filter (where ca_cumpl is not null) / nullif(sum(gest) filter (where ca_cumpl is not null), 0), 1) ca_cumpl,
      case when sum(horas) > 0 then round(sum(gest_ritmo)::numeric / sum(horas), 1) end ritmo,
      max(w_ef) w_ef, max(w_ca) w_ca
    from lmx group by lider_uid),
  lid as (select distinct on (ls.turno) ls.turno, u.nombre, u.etiqueta from var_lider_semana ls$b$);
  d := pg_temp.sub(d,
    $a$    'consolidado', coalesce((select$a$,
    $b$    'lideres_mes', coalesce((select jsonb_agg(jsonb_build_object('lider_uid', u.auth_uid, 'nombre', u.nombre, 'etiqueta', u.etiqueta, 'gest', l.gest, 'conf', l.conf, 'canc', l.canc,
        'efectividad_real', l.ef_real, 'efectividad_cumpl', l.ef_cumpl, 'cancelacion_real', l.ca_real, 'cancelacion_cumpl', l.ca_cumpl, 'ritmo', l.ritmo,
        'compuerta', case when l.ritmo is null then null else l.ritmo >= comp end,
        'general_operacion', case when (l.ef_cumpl is not null and l.ritmo is not null) or l.ca_cumpl is not null then
            round(100 * (coalesce(case when l.ritmo is null then null when l.ritmo >= comp then var_escalera(l.ef_cumpl) else 0 end * lw.e, 0) + coalesce(var_escalera(l.ca_cumpl) * lw.c, 0))
                  / nullif(coalesce(case when l.ef_cumpl is not null and l.ritmo is not null then lw.e end, 0) + coalesce(case when l.ca_cumpl is not null then lw.c end, 0), 0), 4) end) order by u.nombre)
      from lmes l join var_usuarios u on u.auth_uid = l.lider_uid
      cross join (select coalesce((select m.w_ef from metas m where m.cargo = 'verificacion'), 50) e, coalesce((select m.w_ca from metas m where m.cargo = 'verificacion'), 35) c) lw
      where u.rol <> 'admin'
        and ((u.activo and (u.rol = 'equipo' or u.etiqueta is not null)) or exists (select 1 from adl x where x.lider_uid = u.auth_uid and var_es_habil(x.fecha)))
        and not (exists (select 1 from var_lider_semana ls where ls.lider_uid = u.auth_uid and ls.reemplazo_de is not null and ls.semana >= (p_mes - interval '6 day')::date and ls.semana < (p_mes + interval '1 month')::date)
                 and not exists (select 1 from var_lider_semana ls where ls.lider_uid = u.auth_uid and ls.reemplazo_de is null and ls.semana >= (p_mes - interval '6 day')::date and ls.semana < (p_mes + interval '1 month')::date))), '[]'::jsonb),
    'consolidado', coalesce((select$b$);
  execute d;

  -- ── var_calcular_mes: auditoría del agente y meta del mes, para digitar el multiplicador con el dato a la vista ─────────
  d := pg_temp.def('var_calcular_mes');
  d := pg_temp.sub(d, $a$'cargos', cargos, 'novedades_dias', nov_dias,$a$, $b$'cargos', cargos, 'auditoria', ag->'auditoria', 'errores', ag->'errores', 'novedades_dias', nov_dias,$b$);
  d := pg_temp.sub(d, $a$    'novedades_error', nov_err, 'sin_alias', r->'sin_alias',$a$, $b$    'novedades_error', nov_err, 'auditoria_meta_pct', r->'auditoria_meta_pct', 'sin_alias', r->'sin_alias',$b$);
  execute d;

  -- ── Verificación 1: nada de lo que ya existía cambia ────────────────────────────────────────────────────────────────────
  despues := array[pg_temp.huella(m0, false), pg_temp.huella((m0 - interval '1 month')::date, true)];
  if despues is distinct from antes then raise exception 'Resumen o Pago cambiaron con la migración (antes % · después %): se deshace todo', antes, despues; end if;

  -- ── Verificación 2: el consolidado por líder del Resumen es idéntico al del Pago ────────────────────────────────────────
  for i in 0..2 loop
    m := (m0 - make_interval(months => i))::date;
    select string_agg(coalesce(p.uid, r.uid) || ': pago ' || coalesce(p.t::text, 'sin fila') || ' vs resumen ' || coalesce(r.t::text, 'sin fila'), ' | ') into dif
    from (select x->>'lider_uid' uid, jsonb_build_object('g', x->'gest', 'e', x->'efectividad_cumpl', 'c', x->'cancelacion_cumpl', 'r', x->'ritmo', 'k', x->'compuerta') t
            from jsonb_array_elements(public.var_lideres_mes(m)) x where x->>'gest' is not null) p
    full join (select x->>'lider_uid' uid, jsonb_build_object('g', x->'gest', 'e', x->'efectividad_cumpl', 'c', x->'cancelacion_cumpl', 'r', x->'ritmo', 'k', x->'compuerta') t
            from jsonb_array_elements(public.var_resumen_mes(m)->'lideres_mes') x) r on r.uid = p.uid
    where p.t is distinct from r.t;
    if dif is not null then raise exception 'El consolidado por líder no coincide en % (%): se deshace todo', to_char(m, 'YYYY-MM'), dif; end if;
  end loop;
end $do$;
