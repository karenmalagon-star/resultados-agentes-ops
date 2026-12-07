-- ============================================================================
-- Módulo de Variables · 038 · Gestiones por hora sin el día en curso, multiplicador automático y tiempo del Pago (input 40, 7-dic-2026)
--  A) Gestiones por hora del acumulado: el día en curso sumaba las horas del día COMPLETO con las gestiones a medias, y bajaba
--     el promedio (ej.: 35,9 con hoy contra 40,2 hasta ayer). Ahora el promedio del período va con días cerrados: hoy no entra
--     ni en gestiones ni en horas (igual que ya hacía Novedades). El día en curso se sigue viendo en la tabla de hoy. Aplica a
--     agentes, consolidado por turno, consolidado por líder (Resumen y Pago) y reemplazos. Los meses pasados no cambian.
--     Si el período todavía no tiene ningún día cerrado (primer día del mes, o un rango que es solo hoy) se usa el ritmo en vivo
--     de hoy (gestiones ÷ horas transcurridas desde la primera gestión), para que la Efectividad no quede "sin medir".
--  B) Multiplicador de auditoría automático (decisión de Daniel: "hagámoslo como el ejemplo"). Si Administración no digitó un
--     valor, sale del % de error de auditoría del agente contra la meta del mes:
--        sin errores → 120 % · hasta la meta → 100 % · hasta el doble de la meta → 80 % · más del doble → 50 %
--     Los cuatro porcentajes se pueden cambiar en Configuración (auditoria_multiplicador). Sin meta o sin órdenes auditadas
--     sigue "pendiente (se estima 100 %)". Lo digitado por Administración manda. El del líder se sigue digitando.
--  C) var_calcular_mes puede tardar hasta 30 s: con el tope general de 8 s el Pago de un mes completo fallaba la mayoría de las
--     veces (37 de 52 llamadas el 7-dic) y la página se quedaba mostrando el mes anterior.
--  Se verifica sola: el mes anterior no cambia (ni Resumen ni Pago) y el consolidado por líder sigue igual en Resumen y Pago.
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
-- Resumen y Pago del mes anterior; del Pago se quitan los textos de pendientes y la clave nueva del origen del multiplicador.
create or replace function pg_temp.huella(m date) returns text language sql as $$
  select md5(public.var_resumen_mes(m)::text) || ' ' || md5(public.var_reemplazos_mes(m)::text) || ' ' ||
         md5((select jsonb_build_object('t', c->'totales',
                'l', (select jsonb_agg((l - 'pendientes' - 'multiplicador_origen') order by l->>'lider_uid') from jsonb_array_elements(c->'lideres') l),
                'a', (select jsonb_agg((a - 'pendientes' - 'multiplicador_origen') order by a->>'agent_id') from jsonb_array_elements(c->'agentes') a))
              from (select public.var_calcular_mes(m) c) q)::text);
$$;

do $do$
declare d text; m0 date := date_trunc('month', public.var_hoy_col())::date; m_ant date := (date_trunc('month', public.var_hoy_col()) - interval '1 month')::date; antes text; despues text; dif text;
begin
  antes := pg_temp.huella(m_ant);

  -- ── A) Gestiones por hora con días cerrados ─────────────────────────────────────────────────────────────────────────────
  d := pg_temp.def('var_resumen_mes');
  d := pg_temp.sub(d,
    $a$sum(case when domingo then 0 else gest end)::int gest_ritmo, sum(horas)::numeric horas from ad where estado is not null group by 1, 2),$a$,
    $b$(case when sum(case when fecha = hoy then 0 else horas end) > 0 then sum(case when domingo or fecha = hoy then 0 else gest end) else coalesce(sum(case when fecha = hoy and not domingo and var_horas_vivas(fecha, turno, primera_hh, least(ahora, fecha + hasta_hh * interval '30 minutes'), cfg) is not null then gest end), 0) end)::int gest_ritmo, sum(horas)::numeric horas, (case when sum(case when fecha = hoy then 0 else horas end) > 0 then sum(case when fecha = hoy then 0 else horas end) else coalesce(sum(case when fecha = hoy and not domingo then var_horas_vivas(fecha, turno, primera_hh, least(ahora, fecha + hasta_hh * interval '30 minutes'), cfg) end), 0) end)::numeric horas_r from ad where estado is not null group by 1, 2),$b$);
  d := pg_temp.sub(d,
    $a$      case when a.horas > 0 then round(a.gest_ritmo::numeric / a.horas, 1) end as ritmo$a$,
    $b$      case when a.horas_r > 0 then round(a.gest_ritmo::numeric / a.horas_r, 1) end as ritmo$b$);
  d := pg_temp.sub(d,
    $a$sum(case when domingo then 0 else gest end)::int gest_ritmo, sum(horas)::numeric horas from ad where turno is not null and$a$,
    $b$(case when sum(case when fecha = hoy then 0 else horas end) > 0 then sum(case when domingo or fecha = hoy then 0 else gest end) else coalesce(sum(case when fecha = hoy and not domingo and var_horas_vivas(fecha, turno, primera_hh, least(ahora, fecha + hasta_hh * interval '30 minutes'), cfg) is not null then gest end), 0) end)::int gest_ritmo, (case when sum(case when fecha = hoy then 0 else horas end) > 0 then sum(case when fecha = hoy then 0 else horas end) else coalesce(sum(case when fecha = hoy and not domingo then var_horas_vivas(fecha, turno, primera_hh, least(ahora, fecha + hasta_hh * interval '30 minutes'), cfg) end), 0) end)::numeric horas from ad where turno is not null and$b$);
  d := pg_temp.sub(d,
    $a$sum(case when x.domingo then 0 else x.gest end)::int gest_ritmo, sum(x.horas)::numeric horas$a$,
    $b$(case when sum(case when x.fecha = hoy then 0 else x.horas end) > 0 then sum(case when x.domingo or x.fecha = hoy then 0 else x.gest end) else coalesce(sum(case when x.fecha = hoy and not x.domingo and var_horas_vivas(x.fecha, x.turno, x.primera_hh, least(ahora, x.fecha + x.hasta_hh * interval '30 minutes'), cfg) is not null then x.gest end), 0) end)::int gest_ritmo, (case when sum(case when x.fecha = hoy then 0 else x.horas end) > 0 then sum(case when x.fecha = hoy then 0 else x.horas end) else coalesce(sum(case when x.fecha = hoy and not x.domingo then var_horas_vivas(x.fecha, x.turno, x.primera_hh, least(ahora, x.fecha + x.hasta_hh * interval '30 minutes'), cfg) end), 0) end)::numeric horas$b$);
  d := pg_temp.sub(d, $a$a.estado cargo, a.fecha, a.gest, a.conf, a.canc, a.horas, a.domingo$a$, $b$a.estado cargo, a.fecha, a.gest, a.conf, a.canc, a.horas, a.domingo, a.turno, a.primera_hh, a.hasta_hh$b$);
  execute d;

  d := pg_temp.def('var_lideres_mes');
  d := pg_temp.sub(d,
    $a$sum(case when domingo then 0 else gest end)::int gest_ritmo, sum(horas)::numeric horas from ad group by 1, 2),$a$,
    $b$(case when sum(case when fecha = hoy then 0 else horas end) > 0 then sum(case when domingo or fecha = hoy then 0 else gest end) else coalesce(sum(case when fecha = hoy and not domingo and var_horas_vivas(fecha, turno, primera_hh, least(var_ahora_col(), fecha + hasta_hh * interval '30 minutes'), cfg) is not null then gest end), 0) end)::int gest_ritmo, (case when sum(case when fecha = hoy then 0 else horas end) > 0 then sum(case when fecha = hoy then 0 else horas end) else coalesce(sum(case when fecha = hoy and not domingo then var_horas_vivas(fecha, turno, primera_hh, least(var_ahora_col(), fecha + hasta_hh * interval '30 minutes'), cfg) end), 0) end)::numeric horas from ad group by 1, 2),$b$);
  -- el Pago del líder necesita la primera gestión, el turno y el fin del tramo para el ritmo en vivo del primer día
  d := pg_temp.sub(d, $a$count(*) filter (where e.type = 1)::int canc from ev e left join var_asignacion b$a$, $b$count(*) filter (where e.type = 1)::int canc, min(e.halfhour)::int primera_hh from ev e left join var_asignacion b$b$);
  d := pg_temp.sub(d, $a$  asg as (select x.* from (select a.fecha, a.agent_id, a.turno, a.estado, a.bloque, a.frac,$a$, $b$  asg as (select x.* from (select a.fecha, a.agent_id, a.turno, a.estado, a.bloque, a.frac, a.hasta_hh,$b$);
  d := pg_temp.sub(d, $a$  ad as (select s.lider_uid, s.estado cargo, s.fecha, coalesce(d.gest,0) gest, coalesce(d.conf,0) conf, coalesce(d.canc,0) canc,$a$, $b$  ad as (select s.lider_uid, s.estado cargo, s.fecha, coalesce(d.gest,0) gest, coalesce(d.conf,0) conf, coalesce(d.canc,0) canc, s.turno, d.primera_hh, s.hasta_hh,$b$);
  execute d;

  d := pg_temp.def('var_reemplazos_mes');
  d := pg_temp.sub(d,
    $a$sum(case when domingo then 0 else gest end)::int gest_ritmo, sum(horas)::numeric horas from ad group by 1, 2, 3),$a$,
    $b$sum(case when domingo or fecha = hoy then 0 else gest end)::int gest_ritmo, sum(case when fecha = hoy then 0 else horas end)::numeric horas from ad group by 1, 2, 3),$b$);
  execute d;

  -- ── B) Multiplicador automático por auditoría (agentes) ─────────────────────────────────────────────────────────────────
  d := pg_temp.def('var_calcular_mes');
  d := pg_temp.sub(d,
    $a$  suma_o numeric; suma_n numeric; b_o numeric; b_n numeric;$a$,
    $b$  suma_o numeric; suma_n numeric; b_o numeric; b_n numeric;
  aud_meta numeric := nullif(cfg->>'auditoria_meta_pct', '')::numeric; aud_pct numeric; mult_org text; mult_falta text;
  am_cero numeric := coalesce((cfg->'auditoria_multiplicador'->>'cero')::numeric, 120);      -- sin errores
  am_cumple numeric := coalesce((cfg->'auditoria_multiplicador'->>'cumple')::numeric, 100);  -- hasta la meta
  am_doble numeric := coalesce((cfg->'auditoria_multiplicador'->>'doble')::numeric, 80);     -- hasta el doble de la meta
  am_resto numeric := coalesce((cfg->'auditoria_multiplicador'->>'resto')::numeric, 50);     -- más del doble$b$);
  d := pg_temp.sub(d,
    $a$    select m.valor into mult from var_manual m where m.mes = p_mes and m.sujeto_tipo = 'agente' and m.sujeto_id = ag->>'agent_id' and m.cargo is null and m.clave = 'multiplicador' and m.vigente;$a$,
    $b$    select m.valor into mult from var_manual m where m.mes = p_mes and m.sujeto_tipo = 'agente' and m.sujeto_id = ag->>'agent_id' and m.cargo is null and m.clave = 'multiplicador' and m.vigente;
    mult_org := case when mult is null then 'pendiente' else 'digitado' end;
    aud_pct := (ag->'auditoria'->>'pct')::numeric;
    mult_falta := case when aud_meta is null then 'falta la meta del % de error en Configuración del mes' when aud_pct is null then 'la persona no tiene órdenes auditadas registradas' else '' end;
    if mult is null and aud_meta is not null and aud_pct is not null then   -- automático: % de error de la persona contra la meta
      mult := least(150, greatest(0, case when coalesce((ag->'auditoria'->>'errores')::int, 0) = 0 then am_cero when aud_pct <= aud_meta then am_cumple when aud_pct <= 2 * aud_meta then am_doble else am_resto end));
      mult_org := 'auditoria';
    end if;$b$);
  d := pg_temp.sub(d,
    $a$    select m.valor into mult from var_manual m where m.mes = p_mes and m.sujeto_tipo = 'lider' and m.sujeto_id = li->>'lider_uid' and m.cargo is null and m.clave = 'multiplicador' and m.vigente;$a$,
    $b$    select m.valor into mult from var_manual m where m.mes = p_mes and m.sujeto_tipo = 'lider' and m.sujeto_id = li->>'lider_uid' and m.cargo is null and m.clave = 'multiplicador' and m.vigente;
    mult_org := case when mult is null then 'pendiente' else 'digitado' end; mult_falta := 'el del líder lo digita Administración en Pago del mes';$b$);
  d := pg_temp.sub(d,
    $a$    if mult is null then mult_txt := 'pendiente (se estima 100 %)'; pend := pend || '"multiplicador de auditoría sin digitar (se estima 100 %)"'::jsonb; mult := 100; else mult_txt := mult::text || ' %'; end if;$a$,
    $b$    if mult is null then mult_txt := 'pendiente (se estima 100 %)'; pend := pend || to_jsonb('multiplicador de auditoría pendiente (se estima 100 %): ' || mult_falta); mult := 100; else mult_txt := mult::text || ' %'; end if;$b$, 2);
  d := pg_temp.sub(d, $a$'multiplicador', mult, 'multiplicador_txt', mult_txt,$a$, $b$'multiplicador', mult, 'multiplicador_txt', mult_txt, 'multiplicador_origen', mult_org,$b$, 2);
  d := pg_temp.sub(d,
    $a$    'novedades_error', nov_err, 'auditoria_meta_pct', r->'auditoria_meta_pct',$a$,
    $b$    'novedades_error', nov_err, 'auditoria_meta_pct', r->'auditoria_meta_pct', 'auditoria_multiplicador', jsonb_build_object('cero', am_cero, 'cumple', am_cumple, 'doble', am_doble, 'resto', am_resto),$b$);
  execute d;

  -- ── Verificación 1: el mes anterior no cambia (mientras su meta de auditoría siga sin definir, el multiplicador tampoco) ─
  despues := pg_temp.huella(m_ant);
  if despues is distinct from antes then raise exception 'El mes % cambió con la migración (antes % · después %): se deshace todo', to_char(m_ant, 'YYYY-MM'), antes, despues; end if;

  -- ── Verificación 2: el consolidado por líder del Resumen sigue idéntico al del Pago en el mes en curso ──────────────────
  select string_agg(coalesce(p.uid, r.uid) || ': pago ' || coalesce(p.t::text, 'sin fila') || ' vs resumen ' || coalesce(r.t::text, 'sin fila'), ' | ') into dif
  from (select x->>'lider_uid' uid, jsonb_build_object('g', x->'gest', 'e', x->'efectividad_cumpl', 'c', x->'cancelacion_cumpl', 'r', x->'ritmo', 'k', x->'compuerta') t
          from jsonb_array_elements(public.var_lideres_mes(m0)) x where x->>'gest' is not null) p
  full join (select x->>'lider_uid' uid, jsonb_build_object('g', x->'gest', 'e', x->'efectividad_cumpl', 'c', x->'cancelacion_cumpl', 'r', x->'ritmo', 'k', x->'compuerta') t
          from jsonb_array_elements(public.var_resumen_mes(m0)->'lideres_mes') x) r on r.uid = p.uid
  where p.t is distinct from r.t;
  if dif is not null then raise exception 'El consolidado por líder no coincide en el mes en curso (%): se deshace todo', dif; end if;

  -- Prueba de humo del Pago del mes en curso y de un rango
  perform public.var_calcular_mes(m0);
  perform public.var_calcular_mes(m0, m0, public.var_hoy_col());
end $do$;

-- La configuración valida la meta de auditoría y la tabla de multiplicadores (un valor no numérico tumbaría el Pago del mes).
do $do$
declare d text;
begin
  d := pg_temp.def('var_config_guardar');
  d := pg_temp.sub(d,
    $a$  if coalesce((p_config->>'compuerta_ritmo')::numeric, 0) <= 0 then raise exception 'La compuerta de ritmo debe ser > 0' using errcode = 'P0013'; end if;$a$,
    $b$  if coalesce((p_config->>'compuerta_ritmo')::numeric, 0) <= 0 then raise exception 'La compuerta de ritmo debe ser > 0' using errcode = 'P0013'; end if;
  if p_config ? 'auditoria_meta_pct' and jsonb_typeof(p_config->'auditoria_meta_pct') <> 'null'
     and (jsonb_typeof(p_config->'auditoria_meta_pct') <> 'number' or (p_config->>'auditoria_meta_pct')::numeric <= 0 or (p_config->>'auditoria_meta_pct')::numeric > 100) then
    raise exception 'La meta del %% de error de auditoría debe ser un número mayor que 0 y hasta 100' using errcode = 'P0013';
  end if;
  if p_config ? 'auditoria_multiplicador' then
    if jsonb_typeof(p_config->'auditoria_multiplicador') <> 'object' or exists (
         select 1 from jsonb_each(p_config->'auditoria_multiplicador') t
          where t.key not in ('cero','cumple','doble','resto') or jsonb_typeof(t.value) <> 'number' or (t.value #>> '{}')::numeric < 0 or (t.value #>> '{}')::numeric > 150) then
      raise exception 'Cada multiplicador de auditoría debe ser un número entre 0 y 150' using errcode = 'P0013';
    end if;
  end if;$b$);
  execute d;
end $do$;

-- C) El Pago del mes puede tardar más que el tope general de 8 s de las consultas por API.
alter function public.var_calcular_mes(date, date, date) set statement_timeout = '30s';
