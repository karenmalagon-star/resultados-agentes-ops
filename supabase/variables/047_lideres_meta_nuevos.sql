-- ============================================================================
-- 047 · Los líderes también se miden con la meta de personas nuevas
-- Decisión de Daniel (18-dic-2026): «Los líderes también con la meta de nuevos».
-- Hasta la 046, las filas de los líderes (consolidado por turno, consolidado del líder y su
-- pago) medían a todo el equipo contra la meta normal, aunque tuvieran personas nuevas.
-- Desde ahora, los días de una persona nueva cuentan para su líder contra la meta de nuevos,
-- con la misma regla de la 046: cada día contra la meta de ese día; en el acumulado, la meta es
-- la mezcla según lo gestionado en cada tramo (Efectividad por gestiones, Cancelación por
-- órdenes efectivas, compuerta de ritmo por horas; en Novedades: Solución por órdenes,
-- Gestión Ácida por intentos válidos, Gestiones por hora por horas).
--   · Sin cuadro de nuevos en Configuración del mes, nada cambia.
--   · La auditoría del líder no cambia (su multiplicador lo digita Administración).
--   · Paso a: var_resumen_mes (consolidado por turno del mes y del día, y consolidado por líder).
--   · Paso b: var_lideres_mes (lo que usa el Pago del líder) y var_novedades_mes (por líder).
-- La compuerta del grupo se redondea a un decimal, igual que el ritmo con el que se compara.
-- Cada paso comprueba que, sin cuadro de nuevos, todo queda idéntico; si no, se deshace.
-- Pendiente menor: var_reemplazos_mes (tabla informativa «Reemplazos», fuera del pago) sigue con la meta normal.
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
-- el Resumen sin el dato nuevo de las filas de líder (para comprobar que lo demás queda idéntico)
create or replace function pg_temp.sin_ld_res(r jsonb) returns jsonb language sql as $$
  select r || jsonb_build_object(
    'consolidado', coalesce((select jsonb_object_agg(k, v - 'compuerta_ritmo') from jsonb_each(r->'consolidado') t(k, v)), '{}'::jsonb),
    'consolidado_dia', coalesce((select jsonb_object_agg(k, v - 'compuerta_ritmo') from jsonb_each(r->'consolidado_dia') t(k, v)), '{}'::jsonb),
    'lideres_mes', coalesce((select jsonb_agg(v - 'compuerta_ritmo' order by o) from jsonb_array_elements(r->'lideres_mes') with ordinality t(v, o)), '[]'::jsonb));
$$;
do $do$
declare d text; hoy date := public.var_hoy_col(); m0 date := (date_trunc('month', hoy) - interval '1 month')::date; m1 date := date_trunc('month', hoy)::date;
        a0 jsonb; a1 jsonb; b0 jsonb; b1 jsonb;
begin
  if position('horas_nv' in pg_temp.def('var_resumen_mes')) > 0 then raise notice '047a ya estaba aplicada: no se hace nada'; return; end if;
  if position('nv_cfg' in pg_temp.def('var_resumen_mes')) = 0 then raise exception '047a: primero va la 046'; end if;
  if exists (select 1 from var_config_mes c where c.mes >= m0 and c.config ? 'nuevos') then raise exception '047a: ya hay un cuadro de nuevos guardado; la comprobación de "todo idéntico" no aplicaría'; end if;
  a0 := public.var_resumen_mes(m0);
  b0 := public.var_resumen_mes(m1, hoy - 1, null, hoy - 1);
  d := pg_temp.def('var_resumen_mes');
  -- lo gestionado como persona nueva, por turno y cargo (mes)
  d := pg_temp.sub(d, $a$end)::numeric horas from ad where turno is not null and coalesce((cfg->'cargos'->estado->>'medible')::boolean, false) group by 1, 2),$a$,
    $b$end)::numeric horas,
      coalesce(sum(gest) filter (where nv), 0)::int gest_nv, coalesce(sum(conf + canc) filter (where nv), 0)::int efec_nv,
      (case when sum(case when fecha = hoy then 0 else horas end) > 0 then coalesce(sum(case when fecha = hoy then 0 else horas end) filter (where nv), 0) else coalesce(sum(case when fecha = hoy and not domingo then var_horas_vivas_b(fecha, turno, primera_hh, ahora, cfg, hasta_hh, vuelve_hh) end) filter (where nv), 0) end)::numeric horas_nv
    from ad where turno is not null and coalesce((cfg->'cargos'->estado->>'medible')::boolean, false) group by 1, 2),$b$);
  d := pg_temp.sub(d, $a$con_cx as (select c.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca,$a$, $b$con_cx as (select c.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.comp_p,$b$);
  d := pg_temp.sub(d, $a$from con_c c left join metas m on m.cargo = c.cargo),$a$,
    $b$from con_c c left join metas m0 on m0.cargo = c.cargo
      left join lateral (select m0.w_ef, m0.w_ca,   -- 047: la meta del grupo mezcla la normal y la de nuevos según lo gestionado por personas nuevas
          case when c.gest_nv > 0 and m0.meta_ef_nv is not null then round(m0.meta_ef + (m0.meta_ef_nv - m0.meta_ef) * c.gest_nv / c.gest, 4) else m0.meta_ef end meta_ef,
          case when c.efec_nv > 0 and m0.meta_ca_nv is not null then round(m0.meta_ca + (m0.meta_ca_nv - m0.meta_ca) * c.efec_nv / (c.conf + c.canc), 4) else m0.meta_ca end meta_ca,
          case when c.horas_nv > 0 and comp_n <> comp then round(comp + (comp_n - comp) * c.horas_nv / c.horas, 4) else comp end comp_p) m on true),$b$);
  -- día
  d := pg_temp.sub(d, $a$con_d_a as (select a.turno, a.estado as cargo, a.gest, a.conf, a.canc,$a$, $b$con_d_a as (select a.turno, a.estado as cargo, a.gest, a.conf, a.canc, a.nv,$b$);
  d := pg_temp.sub(d, $a$sum(horas_r)::numeric horas from con_d_a group by 1, 2),$a$,
    $b$sum(horas_r)::numeric horas, coalesce(sum(gest) filter (where nv), 0)::int gest_nv, coalesce(sum(conf + canc) filter (where nv), 0)::int efec_nv, coalesce(sum(horas_r) filter (where nv), 0)::numeric horas_nv from con_d_a group by 1, 2),$b$);
  d := pg_temp.sub(d, $a$con_d_cx as (select c.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca,$a$, $b$con_d_cx as (select c.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.comp_p,$b$);
  d := pg_temp.sub(d, $a$from con_d_c c left join metas m on m.cargo = c.cargo),$a$,
    $b$from con_d_c c left join metas m0 on m0.cargo = c.cargo
      left join lateral (select m0.w_ef, m0.w_ca,
          case when c.gest_nv > 0 and m0.meta_ef_nv is not null then round(m0.meta_ef + (m0.meta_ef_nv - m0.meta_ef) * c.gest_nv / c.gest, 4) else m0.meta_ef end meta_ef,
          case when c.efec_nv > 0 and m0.meta_ca_nv is not null then round(m0.meta_ca + (m0.meta_ca_nv - m0.meta_ca) * c.efec_nv / (c.conf + c.canc), 4) else m0.meta_ca end meta_ca,
          case when c.horas_nv > 0 and comp_n <> comp then round(comp + (comp_n - comp) * c.horas_nv / c.horas, 4) else comp end comp_p) m on true),$b$);
  -- por líder
  d := pg_temp.sub(d, $a$a.estado cargo, a.fecha, a.gest, a.conf, a.canc, a.horas, a.domingo, a.turno, a.primera_hh, a.hasta_hh, a.vuelve_hh$a$,
    $b$a.estado cargo, a.fecha, a.gest, a.conf, a.canc, a.horas, a.domingo, a.turno, a.primera_hh, a.hasta_hh, a.vuelve_hh, a.nv$b$);
  d := pg_temp.sub(d, $a$from adl x where not exists (select 1 from var_lider_dia ld where ld.lider_uid = x.lider_uid and ld.fecha = x.fecha) group by 1, 2),$a$,
    $b$, coalesce(sum(x.gest) filter (where x.nv), 0)::int gest_nv, coalesce(sum(x.conf + x.canc) filter (where x.nv), 0)::int efec_nv,
            (case when sum(case when x.fecha = hoy then 0 else x.horas end) > 0 then coalesce(sum(case when x.fecha = hoy then 0 else x.horas end) filter (where x.nv), 0) else coalesce(sum(case when x.fecha = hoy and not x.domingo then var_horas_vivas_b(x.fecha, x.turno, x.primera_hh, ahora, cfg, x.hasta_hh, x.vuelve_hh) end) filter (where x.nv), 0) end)::numeric horas_nv
          from adl x where not exists (select 1 from var_lider_dia ld where ld.lider_uid = x.lider_uid and ld.fecha = x.fecha) group by 1, 2),$b$);
  d := pg_temp.sub(d, $a$lmx as (select l.*, m.w_ef, m.w_ca,$a$, $b$lmx as (select l.*, m.w_ef, m.w_ca, m.comp_p,$b$);
  d := pg_temp.sub(d, $a$from lml l left join metas m on m.cargo = l.cargo),$a$,
    $b$from lml l left join metas m0 on m0.cargo = l.cargo
      left join lateral (select m0.w_ef, m0.w_ca,
          case when l.gest_nv > 0 and m0.meta_ef_nv is not null then round(m0.meta_ef + (m0.meta_ef_nv - m0.meta_ef) * l.gest_nv / l.gest, 4) else m0.meta_ef end meta_ef,
          case when l.efec_nv > 0 and m0.meta_ca_nv is not null then round(m0.meta_ca + (m0.meta_ca_nv - m0.meta_ca) * l.efec_nv / (l.conf + l.canc), 4) else m0.meta_ca end meta_ca,
          case when l.horas_nv > 0 and comp_n <> comp then round(comp + (comp_n - comp) * l.horas_nv / l.horas, 4) else comp end comp_p) m on true),$b$);
  -- compuerta del grupo: la normal y la de nuevos según las horas de cada cargo
  d := pg_temp.sub(d, $a$max(w_ef) w_ef, max(w_ca) w_ca$a$,
    $b$max(w_ef) w_ef, max(w_ca) w_ca,
      case when bool_or(comp_p <> comp) and sum(horas) > 0 then round(sum(horas * comp_p) / sum(horas), 1) else comp end comp_p$b$, 3);
  -- respuesta
  d := pg_temp.sub(d, $a$'ritmo', c.ritmo, 'compuerta', case when c.ritmo is null then null else c.ritmo >= comp end,$a$,
    $b$'ritmo', c.ritmo, 'compuerta', case when c.ritmo is null then null else c.ritmo >= c.comp_p end, 'compuerta_ritmo', c.comp_p,$b$, 2);
  d := pg_temp.sub(d, $a$when c.ritmo >= comp then var_escalera(c.ef_cumpl)$a$, $b$when c.ritmo >= c.comp_p then var_escalera(c.ef_cumpl)$b$, 2);
  d := pg_temp.sub(d, $a$'compuerta', case when l.ritmo is null then null else l.ritmo >= comp end,$a$,
    $b$'compuerta', case when l.ritmo is null then null else l.ritmo >= l.comp_p end, 'compuerta_ritmo', l.comp_p,$b$);
  d := pg_temp.sub(d, $a$when l.ritmo >= comp then var_escalera(l.ef_cumpl)$a$, $b$when l.ritmo >= l.comp_p then var_escalera(l.ef_cumpl)$b$);
  execute d;
  a1 := public.var_resumen_mes(m0);
  b1 := public.var_resumen_mes(m1, hoy - 1, null, hoy - 1);
  if pg_temp.sin_ld_res(a1) is distinct from a0 then raise exception '047a: el Resumen de % cambió sin haber cuadro de nuevos', m0; end if;
  if pg_temp.sin_ld_res(b1) is distinct from b0 then raise exception '047a: el Resumen de % cambió sin haber cuadro de nuevos', m1; end if;
  if exists (select 1 from jsonb_each(a1->'consolidado') t where (t.value->>'compuerta_ritmo')::numeric is distinct from (a1->>'compuerta_ritmo')::numeric)
     or exists (select 1 from jsonb_array_elements(a1->'lideres_mes') t where (t.value->>'compuerta_ritmo')::numeric is distinct from (a1->>'compuerta_ritmo')::numeric) then raise exception '047a: sin cuadro de nuevos la compuerta de los grupos debe ser la normal'; end if;
  raise notice '047a verificada: Resumen de % y de % idénticos sin cuadro de nuevos', m0, m1;
end $do$;

-- ---------------------------------------------------------------------------
-- paso b · var_lideres_mes (Pago del líder) y var_novedades_mes (por líder)
-- ---------------------------------------------------------------------------
create or replace function pg_temp.sin_ld_lid(l jsonb) returns jsonb language sql as $$
  select coalesce((select jsonb_agg(v - 'compuerta_ritmo' order by o) from jsonb_array_elements(l) with ordinality t(v, o)), '[]'::jsonb);
$$;
do $do$
declare d text; hoy date := public.var_hoy_col(); m0 date := (date_trunc('month', hoy) - interval '1 month')::date; m1 date := date_trunc('month', hoy)::date;
        a0 jsonb; a1 jsonb; b0 jsonb; b1 jsonb; n0 jsonb; n1 jsonb; p0 jsonb; p1 jsonb;
begin
  if position('nv_cfg' in pg_temp.def('var_lideres_mes')) > 0 then raise notice '047b ya estaba aplicada: no se hace nada'; return; end if;
  if position('m_sol_p' in pg_temp.def('var_novedades_mes')) = 0 then raise exception '047b: primero va la 046'; end if;
  if exists (select 1 from var_config_mes c where c.mes >= m0 and c.config ? 'nuevos') then raise exception '047b: ya hay un cuadro de nuevos guardado; la comprobación de "todo idéntico" no aplicaría'; end if;
  a0 := public.var_lideres_mes(m0); b0 := public.var_lideres_mes(m1);
  n0 := public.var_novedades_mes(m0); p0 := public.var_novedades_mes(m1, hoy - 1, null, hoy - 1);
  -- var_lideres_mes
  d := pg_temp.def('var_lideres_mes');
  d := pg_temp.sub(d, $a$comp numeric := coalesce((cfg->>'compuerta_ritmo')::numeric, 38); res jsonb;$a$,
    $b$comp numeric := coalesce((cfg->>'compuerta_ritmo')::numeric, 38); res jsonb;
        nv_cfg jsonb := case when jsonb_typeof(cfg->'nuevos') = 'object' then cfg->'nuevos' else '{}'::jsonb end;   -- 047: metas de personas nuevas también para el líder
        nv_dias int := coalesce((nv_cfg->>'dias')::numeric::int, 30);
        comp_n numeric := coalesce((nv_cfg->>'compuerta_ritmo')::numeric, comp);
        hay_nv boolean := (nv_cfg->>'compuerta_ritmo') is not null
                          or exists (select 1 from jsonb_each(case when jsonb_typeof(nv_cfg->'cargos') = 'object' then nv_cfg->'cargos' else '{}'::jsonb end) c,
                                                   jsonb_each(case when jsonb_typeof(c.value) = 'object' then c.value else '{}'::jsonb end) m where jsonb_typeof(m.value) = 'number');$b$);
  d := pg_temp.sub(d, $a$ev as (select e.ev_date, e.type, e.halfhour, a.agent_id from events_history e$a$,
    $b$nvs as (select g.agent_id, g.desde, (g.desde + nv_dias - 1) hasta from var_agente g where hay_nv and g.desde is not null and g.desde <= d_fin and g.desde + nv_dias - 1 >= p_mes),
  ev as (select e.ev_date, e.type, e.halfhour, a.agent_id from events_history e$b$);
  d := pg_temp.sub(d, $a$(extract(isodow from s.fecha) = 7) domingo$a$,
    $b$(extract(isodow from s.fecha) = 7) domingo, exists (select 1 from nvs q where q.agent_id = s.agent_id and s.fecha between q.desde and q.hasta) nv$b$);
  d := pg_temp.sub(d, $a$where v->>'clave' = 'cancelacion') meta_ca$a$,
    $b$where v->>'clave' = 'cancelacion') meta_ca,
      (nv_cfg->'cargos'->k->>'efectividad')::numeric meta_ef_nv, (nv_cfg->'cargos'->k->>'cancelacion')::numeric meta_ca_nv$b$);
  d := pg_temp.sub(d, $a$end)::numeric horas from ad group by 1, 2),$a$,
    $b$end)::numeric horas,
      coalesce(sum(gest) filter (where nv), 0)::int gest_nv, coalesce(sum(conf + canc) filter (where nv), 0)::int efec_nv,
      (case when sum(case when fecha = hoy then 0 else horas end) > 0 then coalesce(sum(case when fecha = hoy then 0 else horas end) filter (where nv), 0) else coalesce(sum(case when fecha = hoy and not domingo then var_horas_vivas_b(fecha, turno, primera_hh, var_ahora_col(), cfg, hasta_hh, vuelve_hh) end) filter (where nv), 0) end)::numeric horas_nv
    from ad group by 1, 2),$b$);
  d := pg_temp.sub(d, $a$lcx as (select l.*,$a$, $b$lcx as (select l.*, m.comp_p,$b$);
  d := pg_temp.sub(d, $a$from lc l left join metas m on m.cargo = l.cargo),$a$,
    $b$from lc l left join metas m0 on m0.cargo = l.cargo
      left join lateral (select
          case when l.gest_nv > 0 and m0.meta_ef_nv is not null then round(m0.meta_ef + (m0.meta_ef_nv - m0.meta_ef) * l.gest_nv / l.gest, 4) else m0.meta_ef end meta_ef,
          case when l.efec_nv > 0 and m0.meta_ca_nv is not null then round(m0.meta_ca + (m0.meta_ca_nv - m0.meta_ca) * l.efec_nv / (l.conf + l.canc), 4) else m0.meta_ca end meta_ca,
          case when l.horas_nv > 0 and comp_n <> comp then round(comp + (comp_n - comp) * l.horas_nv / l.horas, 4) else comp end comp_p) m on true),$b$);
  d := pg_temp.sub(d, $a$case when sum(horas) > 0 then round(sum(gest_ritmo)::numeric / sum(horas), 1) end ritmo$a$,
    $b$case when sum(horas) > 0 then round(sum(gest_ritmo)::numeric / sum(horas), 1) end ritmo,
      case when bool_or(comp_p <> comp) and sum(horas) > 0 then round(sum(horas * comp_p) / sum(horas), 1) else comp end comp_p$b$);
  d := pg_temp.sub(d, $a$'compuerta', case when l.ritmo is null then null else l.ritmo >= comp end)$a$,
    $b$'compuerta', case when l.ritmo is null then null else l.ritmo >= coalesce(l.comp_p, comp) end, 'compuerta_ritmo', coalesce(l.comp_p, comp))$b$);
  execute d;
  a1 := public.var_lideres_mes(m0); b1 := public.var_lideres_mes(m1);
  if pg_temp.sin_ld_lid(a1) is distinct from a0 then raise exception '047b: los líderes de % cambiaron sin haber cuadro de nuevos', m0; end if;
  if pg_temp.sin_ld_lid(b1) is distinct from b0 then raise exception '047b: los líderes de % cambiaron sin haber cuadro de nuevos (si entraron datos entre las dos lecturas, reintentar)', m1; end if;
  -- var_novedades_mes: por líder
  d := pg_temp.def('var_novedades_mes');
  d := pg_temp.sub(d, $a$from ddx where lider_ok and fecha between d_ini and d_fin group by 1),$a$,
    $b$, coalesce(sum(ordenes), 0)::int w_ord, coalesce(sum(ordenes) filter (where nv), 0)::int w_ord_nv,
                coalesce(sum(intentos_validos), 0)::int w_iv, coalesce(sum(intentos_validos) filter (where nv), 0)::int w_iv_nv,
                coalesce(sum(case when fecha = hoy then 0 else coalesce(horas, 0) end) filter (where nv), 0)::numeric horas_nv
         from (select ddx.*, exists (select 1 from nvs q where q.agent_id = ddx.agent_id and ddx.fecha between q.desde and q.hasta) nv from ddx) ddx where lider_ok and fecha between d_ini and d_fin group by 1),$b$);
  d := pg_temp.sub(d, $a$case when lh.horas_cerradas > 0 then round(lh.intentos_cerrados / lh.horas_cerradas, 1) end as gh_real$a$,
    $b$case when lh.horas_cerradas > 0 then round(lh.intentos_cerrados / lh.horas_cerradas, 1) end as gh_real,
                case when lh.w_ord_nv > 0 and m_sol_n is not null then round(m_sol + (m_sol_n - m_sol) * lh.w_ord_nv / lh.w_ord, 4) else m_sol end as m_sol_p,   -- 047: la meta del líder mezcla la normal y la de nuevos
                case when lh.w_iv_nv > 0 and m_aci_n is not null then round(m_aci + (m_aci_n - m_aci) * lh.w_iv_nv / lh.w_iv, 4) else m_aci end as m_aci_p,
                case when lh.horas_nv > 0 and m_gh_n is not null then round(m_gh + (m_gh_n - m_gh) * lh.horas_nv / lh.horas_cerradas, 4) else m_gh end as m_gh_p$b$);
  d := pg_temp.sub(d, $a$case when l.sol_real is not null and m_sol > 0 then least(150.0, round(l.sol_real * 100 / m_sol, 1)) end$a$,
    $b$case when l.sol_real is not null and l.m_sol_p > 0 then least(150.0, round(l.sol_real * 100 / l.m_sol_p, 1)) end$b$, 2);
  d := pg_temp.sub(d, $a$case when l.aci_real is null then null when l.aci_real = 0 then 150.0 when m_aci > 0 then least(150.0, round(m_aci * 100 / l.aci_real, 1)) end$a$,
    $b$case when l.aci_real is null then null when l.aci_real = 0 then 150.0 when l.m_aci_p > 0 then least(150.0, round(l.m_aci_p * 100 / l.aci_real, 1)) end$b$, 2);
  d := pg_temp.sub(d, $a$case when l.gh_real is null then null when l.gh_real >= m_gh then 100.0 else 0.0 end$a$,
    $b$case when l.gh_real is null then null when l.gh_real >= l.m_gh_p then 100.0 else 0.0 end$b$, 2);
  execute d;
  n1 := public.var_novedades_mes(m0); p1 := public.var_novedades_mes(m1, hoy - 1, null, hoy - 1);
  if n1 is distinct from n0 then raise exception '047b: Novedades de % cambió sin haber cuadro de nuevos', m0; end if;
  if p1 is distinct from p0 then raise exception '047b: Novedades de % cambió sin haber cuadro de nuevos (si entraron datos entre las dos lecturas, reintentar)', m1; end if;
  raise notice '047b verificada: líderes de % y % y Novedades de % idénticos sin cuadro de nuevos', m0, m1, m0;
end $do$;
