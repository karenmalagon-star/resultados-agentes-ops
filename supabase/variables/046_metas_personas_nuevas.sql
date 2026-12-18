-- ============================================================================
-- 046 · Metas distintas para las personas nuevas (primeros 30 días)
-- Pedido de Daniel (input 41, 17-dic-2026): «Habilitar una opción que permita colocar una meta
-- diferente a las personas nuevas en su primer mes de trabajo.» Decisiones del 18-dic-2026:
-- «Sus primeros 30 días, todas las métricas»; el multiplicador de auditoría usa la meta de nuevos
-- si la persona fue nueva al menos la mitad de sus días del mes («ok»).
--
-- Cómo funciona:
--   · Configuración del mes guarda un cuadro opcional `nuevos`:
--       { "dias": 30, "compuerta_ritmo": n, "auditoria_meta_pct": n,
--         "cargos": { "verificacion": {"efectividad": n, "cancelacion": n}, "v_historica": {…},
--                     "novedades": {"solucion": n, "gestion_acida": n, "gestiones_hora": n} } }
--     Cada casilla vacía = la misma meta de siempre. Sin cuadro, nada cambia.
--   · Persona nueva = desde su fecha de ingreso (var_agente.desde) y durante 30 días calendario.
--     Las personas sin fecha de ingreso registrada (las antiguas) no son nuevas.
--   · Cada día se mide contra la meta que le tocaba ese día. Si los 30 días se acaban a mitad de
--     mes, la meta del mes de esa persona queda entre las dos, según cuánto gestionó en cada tramo:
--       Efectividad:  gestiones de cada tramo        Cancelación: órdenes efectivas de cada tramo
--       Gestiones por hora (compuerta): horas de cada tramo
--       Novedades: Solución por órdenes, Gestión Ácida por gestiones válidas, Gestiones por hora por horas
--     Ejemplo: 400 gestiones como nueva (meta 60 %) y 600 después (meta 75 %) → meta del mes 69 %:
--     se le piden 240 + 450 = 690 órdenes efectivas de 1.000.
--   · Auditoría: una sola meta por persona y mes. Usa la de nuevos si al menos la mitad de sus
--     días trabajados del mes fueron como persona nueva.
--   · Líderes y consolidados por turno NO cambian: siguen midiendo a todo el equipo contra la
--     meta normal (decisión pendiente de Daniel si también deben usar la meta de nuevos).
--   · El Pago no cambia de fórmula: usa los cumplimientos que ya salen del Resumen y de Novedades.
--
-- Se aplica en tres pasos (a: Resumen · b: Novedades · c: Pago y Configuración). Cada paso
-- comprueba que, sin cuadro de nuevos, todo queda idéntico; si algo no cuadra, se deshace.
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

-- ---------------------------------------------------------------------------
-- paso a · var_resumen_mes
-- ---------------------------------------------------------------------------
-- el Resumen sin los datos nuevos (para comprobar que lo demás queda idéntico)
create or replace function pg_temp.sin_nv_res(r jsonb) returns jsonb language sql as $$
  select jsonb_set(r - 'nuevos', '{agentes}', coalesce((select jsonb_agg((a - 'nuevo') || jsonb_build_object(
        'dia', case when jsonb_typeof(a->'dia') = 'object' then (a->'dia') - 'nuevo' - 'metas_p' else a->'dia' end,
        'dia_bloques', case when jsonb_typeof(a->'dia_bloques') = 'array' then (select jsonb_agg(b - 'nuevo' - 'metas_p' order by o) from jsonb_array_elements(a->'dia_bloques') with ordinality t(b, o)) else a->'dia_bloques' end,
        'cargos', coalesce((select jsonb_agg(c - 'dias_nuevo' - 'metas_p' order by o) from jsonb_array_elements(a->'cargos') with ordinality t(c, o)), '[]'::jsonb)) order by oa)
    from jsonb_array_elements(r->'agentes') with ordinality ta(a, oa)), '[]'::jsonb));
$$;
do $do$
declare d text; hoy date := public.var_hoy_col(); m0 date := (date_trunc('month', hoy) - interval '1 month')::date; m1 date := date_trunc('month', hoy)::date;
        dia_b date; a0 jsonb; a1 jsonb; b0 jsonb; b1 jsonb;
begin
  if position('nv_cfg' in pg_temp.def('var_resumen_mes')) > 0 then raise notice '046a ya estaba aplicada: no se hace nada'; return; end if;
  if exists (select 1 from var_config_mes c where c.mes >= m0 and c.config ? 'nuevos') then raise exception '046a: ya hay un cuadro de nuevos guardado; la comprobación de "todo idéntico" no aplicaría'; end if;
  select max(fecha) into dia_b from var_asignacion where vigente and bloque = 2 and fecha < hoy and fecha >= m1;
  a0 := public.var_resumen_mes(m0);
  b0 := public.var_resumen_mes(m1, coalesce(dia_b, hoy - 1), null, hoy - 1);
  d := pg_temp.def('var_resumen_mes');
  -- configuración de nuevos
  d := pg_temp.sub(d, $a$v_semana date := (dia - ((extract(isodow from dia)::int) - 1))::date;$a$, $b$v_semana date := (dia - ((extract(isodow from dia)::int) - 1))::date;
  nv_cfg jsonb := case when jsonb_typeof(cfg->'nuevos') = 'object' then cfg->'nuevos' else '{}'::jsonb end;   -- 046: metas de personas nuevas
  nv_dias int := coalesce((nv_cfg->>'dias')::numeric::int, 30);
  comp_n numeric := coalesce((nv_cfg->>'compuerta_ritmo')::numeric, comp);
  aud_meta_n numeric := coalesce(nullif(nv_cfg->>'auditoria_meta_pct', '')::numeric, aud_meta);
  hay_nv boolean := (nv_cfg->>'compuerta_ritmo') is not null or (nv_cfg->>'auditoria_meta_pct') is not null
                    or exists (select 1 from jsonb_each(case when jsonb_typeof(nv_cfg->'cargos') = 'object' then nv_cfg->'cargos' else '{}'::jsonb end) c,
                                             jsonb_each(case when jsonb_typeof(c.value) = 'object' then c.value else '{}'::jsonb end) m where jsonb_typeof(m.value) = 'number');$b$);
  -- quién es persona nueva en el mes (nvs) y cuántos de sus días trabajados lo fue (nva: para la meta de auditoría)
  d := pg_temp.sub(d, $a$ev as (select e.ev_date, e.type, e.halfhour, e.agent as nombre, a.agent_id from events_history e$a$,
    $b$nvs as (select g.agent_id, g.desde, (g.desde + nv_dias - 1) hasta from var_agente g where hay_nv and g.desde is not null and g.desde <= fin_mes and g.desde + nv_dias - 1 >= p_mes),
  nva as (select s.agent_id, count(distinct s.fecha)::int dias, (count(distinct s.fecha) filter (where s.fecha between q.desde and q.hasta))::int dias_nv
          from var_asignacion s join nvs q on q.agent_id = s.agent_id
          where s.vigente and s.fecha between p_mes and fin_mes and s.estado not in ('ausencia','incapacidad','vacaciones') and extract(isodow from s.fecha) <> 7 group by 1),
  ev as (select e.ev_date, e.type, e.halfhour, e.agent as nombre, a.agent_id from events_history e$b$);
  d := pg_temp.sub(d, $a$coalesce((cfg->'cargos'->k->>'medible')::boolean, false) medible$a$,
    $b$coalesce((cfg->'cargos'->k->>'medible')::boolean, false) medible,
      (nv_cfg->'cargos'->k->>'efectividad')::numeric meta_ef_nv, (nv_cfg->'cargos'->k->>'cancelacion')::numeric meta_ca_nv$b$);
  -- cada fila (persona, día, tramo) sabe si ese día la persona era nueva
  d := pg_temp.sub(d, $a$(extract(isodow from coalesce(d.fecha, s.fecha)) = 7) as domingo$a$, $b$(extract(isodow from coalesce(d.fecha, s.fecha)) = 7) as domingo, (q.agent_id is not null) as nv$b$, 2);
  d := pg_temp.sub(d, $a$from dd d full join asg s on s.fecha = d.fecha and s.agent_id = d.agent_id and s.bloque = d.bloque),$a$,
    $b$from dd d full join asg s on s.fecha = d.fecha and s.agent_id = d.agent_id and s.bloque = d.bloque
         left join nvs q on q.agent_id = coalesce(d.agent_id, s.agent_id) and coalesce(d.fecha, s.fecha) between q.desde and q.hasta),$b$);
  d := pg_temp.sub(d, $a$from dd_d d full join asg_d s on s.fecha = d.fecha and s.agent_id = d.agent_id and s.bloque = d.bloque),$a$,
    $b$from dd_d d full join asg_d s on s.fecha = d.fecha and s.agent_id = d.agent_id and s.bloque = d.bloque
         left join nvs q on q.agent_id = coalesce(d.agent_id, s.agent_id) and coalesce(d.fecha, s.fecha) between q.desde and q.hasta),$b$);
  -- mes por persona y cargo: cuánto gestionó como nueva (para mezclar las metas)
  d := pg_temp.sub(d, $a$end)::numeric horas_r from ad where estado is not null group by 1, 2),$a$,
    $b$end)::numeric horas_r,
      coalesce(sum(frac) filter (where not domingo and nv), 0) dias_nv, coalesce(sum(gest) filter (where nv), 0)::int gest_nv, coalesce(sum(conf + canc) filter (where nv), 0)::int efec_nv,
      (case when sum(case when fecha = hoy then 0 else horas end) > 0 then coalesce(sum(case when fecha = hoy then 0 else horas end) filter (where nv), 0) else coalesce(sum(case when fecha = hoy and not domingo then var_horas_vivas_b(fecha, turno, primera_hh, ahora, cfg, hasta_hh, vuelve_hh) end) filter (where nv), 0) end)::numeric horas_r_nv
    from ad where estado is not null group by 1, 2),$b$);
  d := pg_temp.sub(d, $a$agcx as (select a.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.w_pu, m.medible, t.tardes,$a$, $b$agcx as (select a.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.w_pu, m.medible, m.comp_p, t.tardes,$b$);
  d := pg_temp.sub(d, $a$from agc a left join metas m on m.cargo = a.cargo left join tar t on t.agent_id = a.agent_id),$a$,
    $b$from agc a left join metas m0 on m0.cargo = a.cargo
      left join lateral (select m0.w_ef, m0.w_ca, m0.w_pu, m0.medible,   -- 046: meta del mes de la persona = mezcla de la normal y la de nuevos según lo gestionado en cada tramo
          case when a.gest_nv > 0 and m0.meta_ef_nv is not null then round(m0.meta_ef + (m0.meta_ef_nv - m0.meta_ef) * a.gest_nv / a.gest, 4) else m0.meta_ef end meta_ef,
          case when a.efec_nv > 0 and m0.meta_ca_nv is not null then round(m0.meta_ca + (m0.meta_ca_nv - m0.meta_ca) * a.efec_nv / (a.conf + a.canc), 4) else m0.meta_ca end meta_ca,
          case when a.horas_r_nv > 0 and comp_n <> comp then round(comp + (comp_n - comp) * a.horas_r_nv / a.horas_r, 4) else comp end comp_p) m on true
      left join tar t on t.agent_id = a.agent_id),$b$);
  d := pg_temp.sub(d, $a$(ritmo is not null and ritmo >= comp) as compuerta$a$, $b$(ritmo is not null and ritmo >= comp_p) as compuerta$b$, 2);
  d := pg_temp.sub(d, $a$when ritmo >= comp then var_escalera(ef_cumpl) else 0 end * w_ef$a$, $b$when ritmo >= comp_p then var_escalera(ef_cumpl) else 0 end * w_ef$b$, 2);
  -- día: la meta de ese día
  d := pg_temp.sub(d, $a$dx as (select a.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.w_pu, m.medible, t.tardes,$a$, $b$dx as (select a.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.w_pu, m.medible, m.comp_p, t.tardes,$b$);
  d := pg_temp.sub(d, $a$from ad_d a left join metas m on m.cargo = a.estado left join tar t on t.agent_id = a.agent_id),$a$,
    $b$from ad_d a left join metas m0 on m0.cargo = a.estado
      left join lateral (select m0.w_ef, m0.w_ca, m0.w_pu, m0.medible,
          case when a.nv then coalesce(m0.meta_ef_nv, m0.meta_ef) else m0.meta_ef end meta_ef, case when a.nv then coalesce(m0.meta_ca_nv, m0.meta_ca) else m0.meta_ca end meta_ca,
          case when a.nv then comp_n else comp end comp_p) m on true
      left join tar t on t.agent_id = a.agent_id),$b$);
  -- respuesta
  d := pg_temp.sub(d, $a$'compuerta', x.compuerta, 'general', x.general, 'medible', x.medible)$a$,
    $b$'compuerta', x.compuerta, 'general', x.general, 'medible', x.medible, 'nuevo', x.nv, 'metas_p', case when x.nv and x.medible then jsonb_build_object('efectividad', x.meta_ef, 'cancelacion', x.meta_ca, 'compuerta_ritmo', x.comp_p) end)$b$, 2);
  d := pg_temp.sub(d, $a$'ritmo', x.ritmo, 'compuerta', x.compuerta, 'general', x.general) order by x.cargo)$a$,
    $b$'ritmo', x.ritmo, 'compuerta', x.compuerta, 'general', x.general, 'dias_nuevo', x.dias_nv,
            'metas_p', case when (x.dias_nv > 0 or x.gest_nv > 0) and x.medible then jsonb_build_object('efectividad', round(x.meta_ef, 2), 'cancelacion', round(x.meta_ca, 2), 'compuerta_ritmo', round(x.comp_p, 2)) end) order by x.cargo)$b$);
  d := pg_temp.sub(d, $a$'cargo_hoy', h.estado, 'turno_hoy', h.turno, 'asignado_hasta', h.fecha,$a$,
    $b$'cargo_hoy', h.estado, 'turno_hoy', h.turno, 'asignado_hasta', h.fecha,
        'nuevo', (select jsonb_build_object('desde', q.desde, 'hasta', q.hasta, 'dias_mes', coalesce(v.dias, 0), 'dias_nuevo', coalesce(v.dias_nv, 0), 'auditoria', coalesce(v.dias > 0 and v.dias_nv * 2 >= v.dias, false))
                    from nvs q left join nva v on v.agent_id = q.agent_id where q.agent_id = g.agent_id),$b$);
  d := pg_temp.sub(d, $a$'cumpl', case when t.total > 0 and aud_meta is not null then (round(coalesce(e.errores,0) * 100::numeric / t.total, 1) <= aud_meta) end)$a$,
    $b$'cumpl', case when t.total > 0 and am.meta is not null then (round(coalesce(e.errores,0) * 100::numeric / t.total, 1) <= am.meta) end)$b$);
  d := pg_temp.sub(d, $a$from audt t left join aude e on e.agent_id = t.agent_id where t.agent_id = g.agent_id),$a$,
    $b$from audt t left join aude e on e.agent_id = t.agent_id
                  cross join lateral (select case when exists (select 1 from nva v where v.agent_id = g.agent_id and v.dias > 0 and v.dias_nv * 2 >= v.dias) then aud_meta_n else aud_meta end meta) am
                where t.agent_id = g.agent_id),$b$);
  d := pg_temp.sub(d, $a$'compuerta_ritmo', comp, 'auditoria_meta_pct', aud_meta, 'dias_habiles', var_dias_habiles(p_mes),$a$,
    $b$'compuerta_ritmo', comp, 'auditoria_meta_pct', aud_meta, 'dias_habiles', var_dias_habiles(p_mes),
    'nuevos', case when hay_nv then jsonb_build_object('dias', nv_dias, 'compuerta_ritmo', comp_n, 'auditoria_meta_pct', aud_meta_n, 'cargos', coalesce(nv_cfg->'cargos', '{}'::jsonb)) end,$b$);
  execute d;
  a1 := public.var_resumen_mes(m0);
  b1 := public.var_resumen_mes(m1, coalesce(dia_b, hoy - 1), null, hoy - 1);
  if pg_temp.sin_nv_res(a1) is distinct from a0 then raise exception '046a: el Resumen de % cambió sin haber cuadro de nuevos', m0; end if;
  if pg_temp.sin_nv_res(b1) is distinct from b0 then raise exception '046a: el Resumen de % cambió sin haber cuadro de nuevos', m1; end if;
  if a1->'nuevos' is distinct from 'null'::jsonb or exists (select 1 from jsonb_array_elements(b1->'agentes') a where a->'nuevo' is distinct from 'null'::jsonb) then raise exception '046a: aparecen personas nuevas sin haber cuadro de nuevos'; end if;
  raise notice '046a verificada: Resumen de % y de % idénticos sin cuadro de nuevos', m0, m1;
end $do$;

-- ---------------------------------------------------------------------------
-- paso b · var_novedades_mes
-- ---------------------------------------------------------------------------
create or replace function pg_temp.sin_nv_nov(n jsonb) returns jsonb language sql as $$
  select jsonb_set(n - 'metas_nuevos', '{agentes}', coalesce((select jsonb_agg(case when jsonb_typeof(a->'mes') = 'object' then jsonb_set(a, '{mes}', (a->'mes') - 'dias_nuevo' - 'metas_p') else a end order by oa)
    from jsonb_array_elements(n->'agentes') with ordinality ta(a, oa)), '[]'::jsonb));
$$;
do $do$
declare d text; hoy date := public.var_hoy_col(); m0 date := (date_trunc('month', hoy) - interval '1 month')::date; m1 date := date_trunc('month', hoy)::date;
        a0 jsonb; a1 jsonb; b0 jsonb; b1 jsonb;
begin
  if position('nv_cfg' in pg_temp.def('var_novedades_mes')) > 0 then raise notice '046b ya estaba aplicada: no se hace nada'; return; end if;
  if exists (select 1 from var_config_mes c where c.mes >= m0 and c.config ? 'nuevos') then raise exception '046b: ya hay un cuadro de nuevos guardado; la comprobación de "todo idéntico" no aplicaría'; end if;
  a0 := public.var_novedades_mes(m0);
  b0 := public.var_novedades_mes(m1, hoy - 1, null, hoy - 1);
  d := pg_temp.def('var_novedades_mes');
  d := pg_temp.sub(d, $a$w_pu  numeric := coalesce((select (v->>'peso')::numeric from jsonb_array_elements(vars) v where v->>'clave' = 'puntualidad'), 15);$a$,
    $b$w_pu  numeric := coalesce((select (v->>'peso')::numeric from jsonb_array_elements(vars) v where v->>'clave' = 'puntualidad'), 15);
  nv_cfg jsonb := case when jsonb_typeof(cfg->'nuevos') = 'object' then cfg->'nuevos' else '{}'::jsonb end;   -- 046: metas de personas nuevas
  nv_dias int := coalesce((nv_cfg->>'dias')::numeric::int, 30);
  m_sol_n numeric := (nv_cfg->'cargos'->'novedades'->>'solucion')::numeric;
  m_aci_n numeric := (nv_cfg->'cargos'->'novedades'->>'gestion_acida')::numeric;
  m_gh_n  numeric := (nv_cfg->'cargos'->'novedades'->>'gestiones_hora')::numeric;
  hay_nv boolean := m_sol_n is not null or m_aci_n is not null or m_gh_n is not null;$b$);
  d := pg_temp.sub(d, $a$ad as (select x.*, not exists (select 1 from var_lider_dia ld where ld.lider_uid = x.lider_uid and ld.fecha = x.fecha) lider_ok$a$,
    $b$nvs as (select g.agent_id, g.desde, (g.desde + nv_dias - 1) hasta from var_agente g where hay_nv and g.desde is not null and g.desde <= r_fin and g.desde + nv_dias - 1 >= r_ini),
  ad as (select x.*, not exists (select 1 from var_lider_dia ld where ld.lider_uid = x.lider_uid and ld.fecha = x.fecha) lider_ok$b$);
  -- día: marca de persona nueva (solo cuando lo es)
  d := pg_temp.sub(d, $a$'gest_h', case when horas > 0 then round(intentos / horas, 1) end) as j from ddx),$a$,
    $b$'gest_h', case when horas > 0 then round(intentos / horas, 1) end)
                  || case when exists (select 1 from nvs q where q.agent_id = ddx.agent_id and ddx.fecha between q.desde and q.hasta) then jsonb_build_object('nuevo', true) else '{}'::jsonb end as j from ddx),$b$);
  -- mes por persona: cuánto gestionó como nueva (para mezclar las metas)
  d := pg_temp.sub(d, $a$from ddx where fecha between d_ini and d_fin group by 1),$a$,
    $b$, coalesce(sum(frac) filter (where nv), 0) dias_nv,
                coalesce(sum(ordenes), 0)::int w_ord, coalesce(sum(ordenes) filter (where nv), 0)::int w_ord_nv,
                coalesce(sum(intentos_validos), 0)::int w_iv, coalesce(sum(intentos_validos) filter (where nv), 0)::int w_iv_nv,
                coalesce(sum(case when fecha = hoy then 0 else coalesce(horas, 0) end) filter (where nv), 0)::numeric horas_nv
         from (select ddx.*, exists (select 1 from nvs q where q.agent_id = ddx.agent_id and ddx.fecha between q.desde and q.hasta) nv from ddx) ddx where fecha between d_ini and d_fin group by 1),$b$);
  d := pg_temp.sub(d, $a$case when horas_cerradas > 0 then round(intentos_cerrados / horas_cerradas, 1) end as gh_real$a$,
    $b$case when horas_cerradas > 0 then round(intentos_cerrados / horas_cerradas, 1) end as gh_real,
                 case when w_ord_nv > 0 and m_sol_n is not null then round(m_sol + (m_sol_n - m_sol) * w_ord_nv / w_ord, 4) else m_sol end as m_sol_p,   -- 046: meta del mes de la persona
                 case when w_iv_nv > 0 and m_aci_n is not null then round(m_aci + (m_aci_n - m_aci) * w_iv_nv / w_iv, 4) else m_aci end as m_aci_p,
                 case when horas_nv > 0 and m_gh_n is not null then round(m_gh + (m_gh_n - m_gh) * horas_nv / horas_cerradas, 4) else m_gh end as m_gh_p$b$);
  d := pg_temp.sub(d, $a$case when sol_real is not null and m_sol > 0 then least(150.0, round(sol_real * 100 / m_sol, 1)) end as sol_cumpl$a$,
    $b$case when sol_real is not null and m_sol_p > 0 then least(150.0, round(sol_real * 100 / m_sol_p, 1)) end as sol_cumpl$b$);
  d := pg_temp.sub(d, $a$case when aci_real is null then null when aci_real = 0 then 150.0 when m_aci > 0 then least(150.0, round(m_aci * 100 / aci_real, 1)) end as aci_cumpl$a$,
    $b$case when aci_real is null then null when aci_real = 0 then 150.0 when m_aci_p > 0 then least(150.0, round(m_aci_p * 100 / aci_real, 1)) end as aci_cumpl$b$);
  d := pg_temp.sub(d, $a$case when gh_real is null then null when gh_real >= m_gh then 100.0 else 0.0 end as gh_cumpl$a$,
    $b$case when gh_real is null then null when gh_real >= m_gh_p then 100.0 else 0.0 end as gh_cumpl$b$);
  d := pg_temp.sub(d, $a$'solucion_real', c.sol_real, 'solucion_cumpl', c.sol_cumpl, 'acida_real', c.aci_real, 'acida_cumpl', c.aci_cumpl, 'gest_h', c.gh_real, 'gest_h_cumpl', c.gh_cumpl,$a$,
    $b$'solucion_real', c.sol_real, 'solucion_cumpl', c.sol_cumpl, 'acida_real', c.aci_real, 'acida_cumpl', c.aci_cumpl, 'gest_h', c.gh_real, 'gest_h_cumpl', c.gh_cumpl,
                  'dias_nuevo', c.dias_nv, 'metas_p', case when c.dias_nv > 0 then jsonb_build_object('solucion', round(c.m_sol_p, 2), 'gestion_acida', round(c.m_aci_p, 2), 'gestiones_hora', round(c.m_gh_p, 2)) end,$b$);
  d := pg_temp.sub(d, $a$'metas', jsonb_build_object('solucion', m_sol, 'gestion_acida', m_aci, 'gestiones_hora', m_gh),$a$,
    $b$'metas', jsonb_build_object('solucion', m_sol, 'gestion_acida', m_aci, 'gestiones_hora', m_gh),
    'metas_nuevos', case when hay_nv then jsonb_build_object('solucion', coalesce(m_sol_n, m_sol), 'gestion_acida', coalesce(m_aci_n, m_aci), 'gestiones_hora', coalesce(m_gh_n, m_gh)) end,$b$);
  execute d;
  a1 := public.var_novedades_mes(m0);
  b1 := public.var_novedades_mes(m1, hoy - 1, null, hoy - 1);
  if pg_temp.sin_nv_nov(a1) is distinct from a0 then raise exception '046b: Novedades de % cambió sin haber cuadro de nuevos', m0; end if;
  if pg_temp.sin_nv_nov(b1) is distinct from b0 then raise exception '046b: Novedades de % cambió sin haber cuadro de nuevos', m1; end if;
  raise notice '046b verificada: Novedades de % y de % idénticos sin cuadro de nuevos', m0, m1;
end $do$;

-- ---------------------------------------------------------------------------
-- paso c · var_calcular_mes (meta de auditoría de la persona nueva; datos para la página) y var_config_guardar
-- ---------------------------------------------------------------------------
create or replace function pg_temp.sin_nv_calc(j jsonb) returns jsonb language sql as $$
  select jsonb_set(j - 'nuevos', '{agentes}', coalesce((select jsonb_agg((a - 'nuevo' - 'auditoria_meta_pct') || jsonb_build_object(
        'cargos', coalesce((select jsonb_agg(c - 'dias_nuevo' - 'metas_p' order by o) from jsonb_array_elements(a->'cargos') with ordinality t(c, o)), '[]'::jsonb)) order by oa)
    from jsonb_array_elements(j->'agentes') with ordinality ta(a, oa)), '[]'::jsonb));
$$;
do $do$
declare d text; hoy date := public.var_hoy_col(); m0 date := (date_trunc('month', hoy) - interval '1 month')::date; m1 date := date_trunc('month', hoy)::date;
        a0 jsonb; a1 jsonb; b0 jsonb; b1 jsonb;
begin
  if position('aud_meta_p' in pg_temp.def('var_calcular_mes')) > 0 then raise notice '046c ya estaba aplicada: no se hace nada'; return; end if;
  if position('pag_todos' in pg_temp.def('var_calcular_mes')) = 0 then raise exception '046c: primero va la 045'; end if;
  if position('nv_cfg' in pg_temp.def('var_resumen_mes')) = 0 or position('nv_cfg' in pg_temp.def('var_novedades_mes')) = 0 then raise exception '046c: primero van los pasos a y b'; end if;
  if exists (select 1 from var_config_mes c where c.mes >= m0 and c.config ? 'nuevos') then raise exception '046c: ya hay un cuadro de nuevos guardado; la comprobación de "todo idéntico" no aplicaría'; end if;
  a0 := public.var_calcular_mes(m0); b0 := public.var_calcular_mes(m1, null, hoy - 1);
  d := pg_temp.def('var_calcular_mes');
  d := pg_temp.sub(d, $a$aud_meta numeric := nullif(cfg->>'auditoria_meta_pct', '')::numeric;$a$,
    $b$aud_meta numeric := nullif(cfg->>'auditoria_meta_pct', '')::numeric; aud_meta_n numeric := nullif(cfg->'nuevos'->>'auditoria_meta_pct', '')::numeric; aud_meta_p numeric;$b$);
  d := pg_temp.sub(d, $a$aud_pct := (ag->'auditoria'->>'pct')::numeric;$a$,
    $b$aud_pct := (ag->'auditoria'->>'pct')::numeric;
    aud_meta_p := case when coalesce((ag->'nuevo'->>'auditoria')::boolean, false) and aud_meta_n is not null then aud_meta_n else aud_meta end;   -- 046: persona nueva al menos la mitad de sus días del mes$b$);
  d := pg_temp.sub(d, $a$mult_falta := case when aud_meta is null then$a$, $b$mult_falta := case when aud_meta_p is null then$b$);
  d := pg_temp.sub(d, $a$if mult is null and aud_meta is not null and aud_pct is not null then$a$, $b$if mult is null and aud_meta_p is not null and aud_pct is not null then$b$);
  d := pg_temp.sub(d, $a$when aud_pct <= aud_meta then am_cumple when aud_pct <= 2 * aud_meta then am_doble$a$, $b$when aud_pct <= aud_meta_p then am_cumple when aud_pct <= 2 * aud_meta_p then am_doble$b$);
  d := pg_temp.sub(d, $a$'cargos', cargos, 'apoyo_dias', ap_dias, 'auditoria', ag->'auditoria',$a$, $b$'cargos', cargos, 'apoyo_dias', ap_dias, 'auditoria', ag->'auditoria', 'nuevo', ag->'nuevo', 'auditoria_meta_pct', aud_meta_p,$b$);
  d := pg_temp.sub(d, $a$'efectividad_cumpl', c->'efectividad_cumpl', 'factor_efectividad', f_ef, 'compuerta', c->'compuerta',$a$,
    $b$'efectividad_cumpl', c->'efectividad_cumpl', 'factor_efectividad', f_ef, 'compuerta', c->'compuerta', 'dias_nuevo', c->'dias_nuevo', 'metas_p', c->'metas_p',$b$);
  d := pg_temp.sub(d, $a$'solucion_real', nm->'solucion_real', 'solucion_cumpl', nm->'solucion_cumpl', 'factor_solucion', fn_sol,$a$,
    $b$'solucion_real', nm->'solucion_real', 'solucion_cumpl', nm->'solucion_cumpl', 'factor_solucion', fn_sol, 'dias_nuevo', nm->'dias_nuevo', 'metas_p', nm->'metas_p',$b$);
  d := pg_temp.sub(d, $a$'novedades_error', nov_err, 'regla_pago', 'sin_descuento_dias',$a$, $b$'novedades_error', nov_err, 'regla_pago', 'sin_descuento_dias', 'nuevos', r->'nuevos',$b$);
  execute d;
  a1 := public.var_calcular_mes(m0); b1 := public.var_calcular_mes(m1, null, hoy - 1);
  if pg_temp.sin_nv_calc(a1) is distinct from a0 then raise exception '046c: el Pago de % cambió sin haber cuadro de nuevos', m0; end if;
  if pg_temp.sin_nv_calc(b1) is distinct from b0 then raise exception '046c: el Pago de % cambió sin haber cuadro de nuevos', m1; end if;
  -- Configuración: valida el cuadro de nuevos al guardar
  d := pg_temp.def('var_config_guardar');
  d := pg_temp.sub(d, $a$select coalesce(max(version),0) + 1 into nueva from var_config_mes where mes = p_mes;$a$,
    $b$if p_config ? 'nuevos' and jsonb_typeof(p_config->'nuevos') <> 'null' then   -- 046: metas de personas nuevas (casilla vacía = la meta normal)
    if jsonb_typeof(p_config->'nuevos') <> 'object' then raise exception 'Metas de personas nuevas: formato inválido' using errcode = 'P0013'; end if;
    if exists (select 1 from jsonb_each(p_config->'nuevos') t where t.key not in ('dias','compuerta_ritmo','auditoria_meta_pct','cargos')
                  or (t.key in ('dias','compuerta_ritmo','auditoria_meta_pct') and jsonb_typeof(t.value) not in ('null','number'))
                  or (t.key = 'cargos' and jsonb_typeof(t.value) not in ('null','object'))) then
      raise exception 'Metas de personas nuevas: formato inválido' using errcode = 'P0013'; end if;
    if jsonb_typeof(p_config->'nuevos'->'dias') = 'number' and ((p_config->'nuevos'->>'dias')::numeric < 1 or (p_config->'nuevos'->>'dias')::numeric > 90 or (p_config->'nuevos'->>'dias')::numeric <> trunc((p_config->'nuevos'->>'dias')::numeric)) then
      raise exception 'Metas de personas nuevas: los días deben ser un número entero entre 1 y 90' using errcode = 'P0013'; end if;
    if jsonb_typeof(p_config->'nuevos'->'compuerta_ritmo') = 'number' and (p_config->'nuevos'->>'compuerta_ritmo')::numeric <= 0 then
      raise exception 'Metas de personas nuevas: las gestiones por hora mínimas deben ser un número mayor que 0' using errcode = 'P0013'; end if;
    if jsonb_typeof(p_config->'nuevos'->'auditoria_meta_pct') = 'number' and ((p_config->'nuevos'->>'auditoria_meta_pct')::numeric <= 0 or (p_config->'nuevos'->>'auditoria_meta_pct')::numeric > 100) then
      raise exception 'Metas de personas nuevas: la meta del %% de error de auditoría debe ser mayor que 0 y hasta 100' using errcode = 'P0013'; end if;
    if jsonb_typeof(p_config->'nuevos'->'cargos') = 'object' then
      if exists (select 1 from jsonb_each(p_config->'nuevos'->'cargos') c where c.key not in ('verificacion','v_historica','novedades') or jsonb_typeof(c.value) <> 'object') then
        raise exception 'Metas de personas nuevas: cargo inválido' using errcode = 'P0013'; end if;
      if exists (select 1 from jsonb_each(p_config->'nuevos'->'cargos') c, jsonb_each(c.value) m
                  where m.key <> all (case when c.key = 'novedades' then array['solucion','gestion_acida','gestiones_hora'] else array['efectividad','cancelacion'] end)
                     or jsonb_typeof(m.value) not in ('null','number')
                     or (jsonb_typeof(m.value) = 'number' and ((m.value #>> '{}')::numeric <= 0 or (m.key <> 'gestiones_hora' and (m.value #>> '{}')::numeric > 100)))) then
        raise exception 'Metas de personas nuevas: cada meta debe ser un número mayor que 0 (los porcentajes, hasta 100) o quedar vacía' using errcode = 'P0013'; end if;
    end if;
  end if;
  select coalesce(max(version),0) + 1 into nueva from var_config_mes where mes = p_mes;$b$);
  execute d;
  raise notice '046c verificada: Pago de % y de % idénticos sin cuadro de nuevos; Configuración valida el cuadro', m0, m1;
end $do$;
