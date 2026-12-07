-- ============================================================================
-- Módulo de Variables · 037 · "General" del Resumen = lo mismo que se paga (input 40, decisión de Daniel del 7-dic-2026)
--  Antes "General" era el cumplimiento ponderado (sin escalera ni Puntualidad): alguien con Efectividad 89,7 % y Cancelación
--  129,5 % veía General 106 % mientras el Pago le reconocía 67,5 %. Ahora "General" es el reconocimiento del cierre:
--   · Agentes (Hoy y Acumulado): cada indicador pasa por la escalera, la Efectividad solo cuenta con compuerta, y se pondera
--     con la Puntualidad (menos de 3 tardes en el mes; sin registros se estima cumplida). Igual a "Reconocimiento" de Pago.
--   · Novedades: Solución y Gestión Ácida por escalera, Gestiones por hora todo o nada, Puntualidad.
--   · Líder: var_resumen_mes da el bloque Operación ('general_operacion' en lideres_mes) y var_novedades_mes el bloque
--     Novedades ('reconoce' en por_lider); la Edge los combina 70/30 (si un bloque no tiene resultados, el otro pesa 100 %).
--   · La fila del líder de la tabla del día (consolidado del turno) usa la misma regla del bloque Operación.
--  La migración se verifica sola contra var_calcular_mes (mes en curso y anterior): si "General" no coincide con el
--  "Reconocimiento" del Pago, o si cambia cualquier otra cifra del Resumen, se deshace completa.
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
-- Todo lo del Resumen del mes anterior MENOS las claves "general" (que sí cambian) y las nuevas.
create or replace function pg_temp.huella(m date) returns text language sql as $$
  select md5(coalesce((select jsonb_agg(jsonb_build_object('a', a->>'agent_id', 'd', case when jsonb_typeof(a->'dia') = 'object' then (a->'dia') - 'general' end, 'ds', a->'dias', 't', a->'tardes', 'au', a->'auditoria',
                 'c', (select jsonb_agg(c - 'general' order by c->>'cargo') from jsonb_array_elements(a->'cargos') c)) order by a->>'agent_id') from jsonb_array_elements(r->'agentes') a)::text, '-'))
      || ' ' || md5(coalesce((select jsonb_object_agg(t.key, t.value - 'general') from jsonb_each(coalesce(r->'consolidado', '{}'::jsonb)) t)::text, '-'))
      || ' ' || md5(coalesce(r->'sin_asignar', '[]'::jsonb)::text) || ' ' || md5(coalesce(r->'metas', '{}'::jsonb)::text)
      || ' ' || md5(coalesce((select jsonb_agg(l - 'general' - 'general_operacion' order by l->>'nombre') from jsonb_array_elements(coalesce(r->'lideres_mes', '[]'::jsonb)) l)::text, '-'))
      || ' ' || md5(coalesce((select jsonb_agg(jsonb_build_object('a', a->>'agent_id', 'm', case when jsonb_typeof(a->'mes') = 'object' then (a->'mes') - 'general' end, 'd', a->'dias') order by a->>'agent_id') from jsonb_array_elements(n->'agentes') a)::text, '-'))
      || ' ' || md5(coalesce((select jsonb_agg(l - 'reconoce' order by l->>'lider_uid') from jsonb_array_elements(coalesce(n->'por_lider', '[]'::jsonb)) l)::text, '-'))
  from (select public.var_resumen_mes(m) r, public.var_novedades_mes(m) n) q;
$$;

do $do$
declare d text; m0 date := date_trunc('month', public.var_hoy_col())::date; m_ant date := (date_trunc('month', public.var_hoy_col()) - interval '1 month')::date; m date; antes text; despues text; dif text;
  k_tar text := $b$coalesce((select m.valor::int from var_manual m where m.mes = p_mes and m.sujeto_tipo = 'agente' and m.sujeto_id = g.agent_id and m.cargo is null and m.clave = 'dias_tarde' and m.vigente limit 1),
                   (select case when count(*) = 0 then null else count(*) filter (where pd.tarde) end from var_puntualidad_dia pd where pd.agent_id = g.agent_id and pd.fecha >= p_mes and pd.fecha < (p_mes + interval '1 month')::date
                      and exists (select 1 from var_asignacion s where s.vigente and s.fecha = pd.fecha and s.agent_id = pd.agent_id and s.estado not in ('ausencia','incapacidad','vacaciones'))))$b$;
begin
  antes := pg_temp.huella(m_ant);

  -- ── var_resumen_mes ─────────────────────────────────────────────────────────────────────────────────────────────────────
  d := pg_temp.def('var_resumen_mes');
  d := pg_temp.sub(d,
    $a$      coalesce((cfg->'cargos'->k->>'medible')::boolean, false) medible$a$,
    $b$      (select (v->>'peso')::numeric from jsonb_array_elements(coalesce(cfg->'cargos'->k->'variables','[]'::jsonb)) v where v->>'clave' = 'puntualidad') w_pu,
      coalesce((cfg->'cargos'->k->>'medible')::boolean, false) medible$b$);
  d := pg_temp.sub(d,
    $a$  agc as (select agent_id, estado as cargo,$a$,
    $b$  tar as (select g.agent_id, $b$ || k_tar || $b$ tardes from var_agente g),   -- tardes del mes por agente (misma regla del Pago)
  agc as (select agent_id, estado as cargo,$b$);
  d := pg_temp.sub(d, $a$select a.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.medible,$a$, $b$select a.*, m.meta_ef, m.meta_ca, m.w_ef, m.w_ca, m.w_pu, m.medible, t.tardes,$b$, 2);
  d := pg_temp.sub(d, $a$    from agc a left join metas m on m.cargo = a.cargo),$a$, $b$    from agc a left join metas m on m.cargo = a.cargo left join tar t on t.agent_id = a.agent_id),$b$);
  d := pg_temp.sub(d, $a$    from ad_d a left join metas m on m.cargo = a.estado),$a$, $b$    from ad_d a left join metas m on m.cargo = a.estado left join tar t on t.agent_id = a.agent_id),$b$);
  -- General del agente (mes y día) = reconocimiento del cierre
  d := pg_temp.sub(d,
    $a$      case when medible and (ef_cumpl is not null or ca_cumpl is not null) then$a$,
    $b$      case when medible and ((ef_cumpl is not null and ritmo is not null) or ca_cumpl is not null) then$b$, 2);
  d := pg_temp.sub(d,
    $a$        round((coalesce(case when ritmo is not null and ritmo >= comp then ef_cumpl else 0 end * w_ef, 0) + coalesce(ca_cumpl * w_ca, 0))$a$,
    $b$        round(100 * (coalesce(case when ritmo is null then null when ritmo >= comp then var_escalera(ef_cumpl) else 0 end * w_ef, 0) + coalesce(var_escalera(ca_cumpl) * w_ca, 0) + case when tardes is null or tardes < 3 then 1 else 0 end * coalesce(w_pu, 0))$b$, 2);
  d := pg_temp.sub(d,
    $a$              / nullif(coalesce(case when ef_cumpl is not null then w_ef end,0) + coalesce(case when ca_cumpl is not null then w_ca end,0), 0), 1) end as general$a$,
    $b$              / nullif(coalesce(case when ef_cumpl is not null and ritmo is not null then w_ef end,0) + coalesce(case when ca_cumpl is not null then w_ca end,0) + coalesce(w_pu, 0), 0), 1) end as general$b$, 2);
  -- General de la fila del líder por turno (tabla del día): regla del bloque Operación
  d := pg_temp.sub(d,
    $a$        'general', case when c.ef_cumpl is not null or c.ca_cumpl is not null then round((coalesce(case when c.ritmo >= comp then c.ef_cumpl else 0 end * c.w_ef,0) + coalesce(c.ca_cumpl * c.w_ca,0)) / nullif(coalesce(case when c.ef_cumpl is not null then c.w_ef end,0) + coalesce(case when c.ca_cumpl is not null then c.w_ca end,0),0), 1) end,$a$,
    $b$        'general', case when (c.ef_cumpl is not null and c.ritmo is not null) or c.ca_cumpl is not null then round(100 * (coalesce(case when c.ritmo is null then null when c.ritmo >= comp then var_escalera(c.ef_cumpl) else 0 end * c.w_ef,0) + coalesce(var_escalera(c.ca_cumpl) * c.w_ca,0)) / nullif(coalesce(case when c.ef_cumpl is not null and c.ritmo is not null then c.w_ef end,0) + coalesce(case when c.ca_cumpl is not null then c.w_ca end,0),0), 1) end,$b$, 2);
  d := pg_temp.sub(d, $a$'dias_habiles', var_dias_habiles(p_mes),$a$, $b$'dias_habiles', var_dias_habiles(p_mes), 'bloques_lider', coalesce(cfg->'cargos'->'lider'->'bloques', '{}'::jsonb),$b$);
  execute d;

  -- ── var_novedades_mes ───────────────────────────────────────────────────────────────────────────────────────────────────
  d := pg_temp.def('var_novedades_mes');
  d := pg_temp.sub(d,
    $a$  w_gh  numeric := coalesce((select (v->>'peso')::numeric from jsonb_array_elements(vars) v where v->>'clave' = 'gestiones_hora'), 25);$a$,
    $b$  w_gh  numeric := coalesce((select (v->>'peso')::numeric from jsonb_array_elements(vars) v where v->>'clave' = 'gestiones_hora'), 25);
  w_pu  numeric := coalesce((select (v->>'peso')::numeric from jsonb_array_elements(vars) v where v->>'clave' = 'puntualidad'), 15);$b$);
  d := pg_temp.sub(d, $a$  mmc as (select mmx.*,$a$, $b$  mmc as (select mmx.*, (select $b$ || k_tar || $b$ from (select mmx.agent_id) g) as tardes,$b$);
  d := pg_temp.sub(d,
    $a$'general', case when c.sol_cumpl is not null or c.aci_cumpl is not null or c.gh_cumpl is not null then$a$,
    $b$'general', case when c.sol_cumpl is not null or c.aci_cumpl is not null then$b$);
  d := pg_temp.sub(d,
    $a$round((coalesce(c.sol_cumpl * w_sol, 0) + coalesce(c.aci_cumpl * w_aci, 0) + coalesce(c.gh_cumpl * w_gh, 0))$a$,
    $b$round(100 * (coalesce(var_escalera(c.sol_cumpl) * w_sol, 0) + coalesce(var_escalera(c.aci_cumpl) * w_aci, 0) + coalesce(case when c.gh_cumpl >= 100 then 1 else 0 end * w_gh, 0) + case when c.tardes is null or c.tardes < 3 then 1 else 0 end * w_pu)$b$);
  d := pg_temp.sub(d,
    $a$/ nullif(coalesce(case when c.sol_cumpl is not null then w_sol end, 0) + coalesce(case when c.aci_cumpl is not null then w_aci end, 0) + coalesce(case when c.gh_cumpl is not null then w_gh end, 0), 0), 1) end)$a$,
    $b$/ nullif(coalesce(case when c.sol_cumpl is not null then w_sol end, 0) + coalesce(case when c.aci_cumpl is not null then w_aci end, 0) + coalesce(case when c.gh_cumpl is not null then w_gh end, 0) + w_pu, 0), 1) end)$b$);
  d := pg_temp.sub(d,
    $a$end) order by l.lider_uid) from lx l), '[]'::jsonb),$a$,
    $b$end,
        'reconoce', case when k.sc is null and k.ac is null then null else round(100 * (coalesce(var_escalera(k.sc) * w_sol, 0) + coalesce(var_escalera(k.ac) * w_aci, 0) + coalesce(case when k.gc >= 100 then 1 else 0 end * w_gh, 0))
                      / nullif(coalesce(case when k.sc is not null then w_sol end, 0) + coalesce(case when k.ac is not null then w_aci end, 0) + coalesce(case when k.gc is not null then w_gh end, 0), 0), 4) end) order by l.lider_uid)
      from lx l cross join lateral (select case when l.sol_real is not null and m_sol > 0 then least(150.0, round(l.sol_real * 100 / m_sol, 1)) end sc,
                                           case when l.aci_real is null then null when l.aci_real = 0 then 150.0 when m_aci > 0 then least(150.0, round(m_aci * 100 / l.aci_real, 1)) end ac,
                                           case when l.gh_real is null then null when l.gh_real >= m_gh then 100.0 else 0.0 end gc) k), '[]'::jsonb),$b$);
  execute d;

  -- ── Verificación 1: nada más cambió en el mes anterior ──────────────────────────────────────────────────────────────────
  despues := pg_temp.huella(m_ant);
  if despues is distinct from antes then raise exception 'El Resumen de % cambió en algo distinto de General (antes % · después %): se deshace todo', to_char(m_ant, 'YYYY-MM'), antes, despues; end if;

  -- ── Verificación 2: General = Reconocimiento del Pago, agente por agente, cargo por cargo, líder por líder ──────────────
  --   mes anterior completo (agentes y líderes) y mes en curso hasta ayer (solo agentes: en el Pago los líderes van siempre por mes completo)
  foreach m in array array[m_ant, m0] loop
    continue when m = m0 and public.var_hoy_col() = m0;
    with lim as (select case when m = m0 then public.var_hoy_col() - 1 end h),
    c as (select public.var_calcular_mes(m, null, lim.h) j from lim), r as (select public.var_resumen_mes(m, null, null, lim.h) j from lim), n as (select public.var_novedades_mes(m, null, null, lim.h) j from lim),
    pago as (select a->>'agent_id' agent_id, x->>'cargo' cargo, (x->>'reconocimiento')::numeric rec from c, jsonb_array_elements(c.j->'agentes') a, jsonb_array_elements(a->'cargos') x),
    res as (select a->>'agent_id' agent_id, x->>'cargo' cargo, (x->>'general')::numeric gen from r, jsonb_array_elements(r.j->'agentes') a, jsonb_array_elements(a->'cargos') x where (x->>'medible')::boolean
            union all select a->>'agent_id', 'novedades', (a->'mes'->>'general')::numeric from n, jsonb_array_elements(n.j->'agentes') a),
    lp as (select l->>'lider_uid' uid, (l->>'reconocimiento_operacion')::numeric op, (l->>'reconocimiento_novedades')::numeric nov from c, jsonb_array_elements(c.j->'lideres') l),
    lr as (select l->>'lider_uid' uid, round((l->>'general_operacion')::numeric, 1) op,
                  (select round((p->>'reconoce')::numeric, 1) from n, jsonb_array_elements(n.j->'por_lider') p where p->>'lider_uid' = l->>'lider_uid') nov from r, jsonb_array_elements(r.j->'lideres_mes') l),
    difs as (select 'agente ' || p.agent_id || ' ' || p.cargo || ': pago ' || p.rec || ' vs general ' || coalesce(s.gen::text, 'nulo') t from pago p left join res s on s.agent_id = p.agent_id and s.cargo = p.cargo where coalesce(s.gen, 0) <> p.rec
             union all select 'líder ' || p.uid || ': pago ' || coalesce(p.op::text, 'nulo') || '/' || coalesce(p.nov::text, 'nulo') || ' vs resumen ' || coalesce(s.op::text, 'nulo') || '/' || coalesce(s.nov::text, 'nulo')
                       from lp p join lr s on s.uid = p.uid where m <> m0 and (p.op is distinct from s.op or p.nov is distinct from s.nov))
    select string_agg(t, ' | ') into dif from difs;
    if dif is not null then raise exception 'General no coincide con el Pago en % (%): se deshace todo', to_char(m, 'YYYY-MM'), dif; end if;
  end loop;
end $do$;
