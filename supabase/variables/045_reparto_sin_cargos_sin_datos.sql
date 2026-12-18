-- ============================================================================
-- 045 · Los días de un cargo sin datos para medir no cuentan en el reparto entre cargos
-- Decisión de Daniel (18-dic-2026, «ok»): desde la 043 el pago de cada cargo es
--   valor × (días en ese cargo ÷ días en sus cargos pagados) × reconocimiento.
-- Si uno de los cargos de la persona quedó en $0 porque no hay datos para medirlo (por ejemplo,
-- días asignados a Novedades sin gestiones en el panel de Novedades), esos días entraban al
-- reparto y le quitaban parte del pago de sus otros cargos (un caso en noviembre: 3 días en
-- Novedades sin gestiones se llevaban el 44 % de la base de la persona).
-- Regla nueva: los días de un cargo sin datos no cuentan en el reparto. El cargo sin datos
-- sigue en $0 y con su aviso; los demás cargos se reparten el 100 %.
--   · «Sin datos» = el mismo caso que ya dejaba el cargo en $0: en Verificación y V. Histórica,
--     ni Efectividad ni Cancelación medibles; en Novedades, ni Solución ni Gestión Ácida.
--   · Si la medición de Novedades falló en ese momento (error pasajero), sus días SÍ siguen
--     contando: no es falta de datos y el monto no debe saltar por una falla momentánea.
--   · Un cargo con datos y mal resultado (reconocimiento 0 %) no cambia: sus días cuentan.
-- Solo cambia var_calcular_mes. Cada cargo trae `sin_datos` (true/false) en la respuesta.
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
-- compara el pago de antes y el de después; devuelve null si todo cuadra, o el primer problema
create or replace function pg_temp.chk045(p_old jsonb, p_new jsonb) returns text language plpgsql as $$
declare o jsonb; n jsonb; c jsonb; base numeric; hay boolean; es_ap boolean; s_prop numeric;
begin
  if (p_old - 'agentes' - 'totales') is distinct from (p_new - 'agentes' - 'totales') then return 'cambió algo fuera de agentes y totales'; end if;
  if p_old->'lideres' is distinct from p_new->'lideres' or p_old->'totales'->'lideres' is distinct from p_new->'totales'->'lideres' then return 'cambiaron los líderes'; end if;
  if jsonb_array_length(p_old->'agentes') <> jsonb_array_length(p_new->'agentes') then return 'cambió el número de agentes'; end if;
  for n in select * from jsonb_array_elements(p_new->'agentes') loop
    select x into o from jsonb_array_elements(p_old->'agentes') x where x->>'agent_id' = n->>'agent_id';
    if o is null then return 'agente nuevo: ' || (n->>'agent_id'); end if;
    select coalesce(bool_or((x->>'sin_datos')::boolean), false), coalesce(sum((x->>'dias')::numeric) filter (where not (x->>'sin_datos')::boolean), 0), coalesce(sum((x->>'proporcion')::numeric), 0)
      into hay, base, s_prop from jsonb_array_elements(n->'cargos') x;
    if exists (select 1 from jsonb_array_elements(n->'cargos') x where not (x ? 'sin_datos') or (x->>'sin_datos') is null) then return 'cargo sin la marca sin_datos: ' || (n->>'agent_id'); end if;
    if not hay or base = 0 then
      -- nadie sin datos (o todos sin datos: ya estaba en $0): todo idéntico salvo la marca nueva
      if (o - 'cargos' - 'pendientes') is distinct from (n - 'cargos' - 'pendientes') then return 'cambió un agente que no debía: ' || (n->>'agent_id'); end if;
      if not hay and (o->'cargos') is distinct from (select coalesce(jsonb_agg(x - 'sin_datos'), '[]'::jsonb) from jsonb_array_elements(n->'cargos') x) then return 'cambiaron los cargos de un agente que no debía: ' || (n->>'agent_id'); end if;
      if not hay and (o->'pendientes') is distinct from (n->'pendientes') then return 'cambiaron los avisos de un agente que no debía: ' || (n->>'agent_id'); end if;
    else
      select coalesce(g.es_apoyo, false) into es_ap from public.var_agente g where g.agent_id = n->>'agent_id';
      for c in select * from jsonb_array_elements(n->'cargos') loop
        if (c->>'sin_datos')::boolean then
          if (c->>'proporcion')::numeric <> 0 or (c->>'subtotal')::numeric <> 0 then return 'cargo sin datos con proporción o pago: ' || (n->>'agent_id'); end if;
        else
          if not coalesce(es_ap, false) and abs((c->>'proporcion')::numeric - (c->>'dias')::numeric / base) > 0.00001 then return 'proporción distinta de días ÷ días con datos: ' || (n->>'agent_id'); end if;
          if abs((c->>'subtotal')::numeric - (c->>'valor')::numeric * (c->>'proporcion')::numeric * (c->>'reconocimiento')::numeric / 100) > 1 + (c->>'valor')::numeric * 0.0006 then return 'subtotal distinto de valor × proporción × reconocimiento: ' || (n->>'agent_id'); end if;
        end if;
      end loop;
      if not coalesce(es_ap, false) and abs(s_prop - 1) > 0.0001 then return 'las proporciones no suman 1: ' || (n->>'agent_id'); end if;
      if (n->>'pago_variables')::numeric < (o->>'pago_variables')::numeric then return 'a alguien le bajó el pago: ' || (n->>'agent_id'); end if;
      if (o - 'cargos' - 'pendientes' - 'pago_variables' - 'pago_estimado') is distinct from (n - 'cargos' - 'pendientes' - 'pago_variables' - 'pago_estimado') then return 'cambió algo más del agente: ' || (n->>'agent_id'); end if;
    end if;
  end loop;
  if (p_new->'totales'->>'agentes')::numeric < (p_old->'totales'->>'agentes')::numeric then return 'bajó el total de agentes'; end if;
  return null;
end $$;

do $do$
declare d text; hoy date := public.var_hoy_col(); m0 date := (date_trunc('month', hoy) - interval '1 month')::date; m1 date := date_trunc('month', hoy)::date;
        a0 jsonb; a1 jsonb; b0 jsonb; b1 jsonb; p text;
begin
  if position('pag_todos' in pg_temp.def('var_calcular_mes')) > 0 then raise notice '045 ya estaba aplicada: no se hace nada'; return; end if;
  a0 := public.var_calcular_mes(m0); b0 := public.var_calcular_mes(m1, null, hoy - 1);
  d := pg_temp.def('var_calcular_mes');
  d := pg_temp.sub(d, $a$es_ap boolean; prop numeric;$a$, $b$es_ap boolean; prop numeric; pag_todos numeric; sd boolean;$b$);
  -- antes de repartir: lo que midió Novedades para la persona (para saber si ese cargo tiene datos)
  d := pg_temp.sub(d, $a$es_ap := null;$a$, $b$es_ap := null; nm := null;
    select x->'mes' into nm from jsonb_array_elements(nv->'agentes') x where x->>'agent_id' = ag->>'agent_id';$b$);
  -- días que entran al reparto: solo los de cargos con datos (045); pag_todos = todos los días en cargos pagados
  d := pg_temp.sub(d, $a$coalesce(sum((x->>'dias')::numeric) filter (where x->>'cargo' = 'novedades' or coalesce((x->>'medible')::boolean, false)), 0)$a$,
    $b$coalesce(sum((x->>'dias')::numeric) filter (where (x->>'cargo' = 'novedades' and (nov_err or (nm->>'solucion_cumpl') is not null or (nm->>'acida_cumpl') is not null))
                 or (x->>'cargo' <> 'novedades' and coalesce((x->>'medible')::boolean, false) and (((x->>'efectividad_cumpl') is not null and (x->>'ritmo') is not null) or (x->>'cancelacion_cumpl') is not null))), 0),
           coalesce(sum((x->>'dias')::numeric) filter (where x->>'cargo' = 'novedades' or coalesce((x->>'medible')::boolean, false)), 0)$b$);
  d := pg_temp.sub(d, $a$into ap_dias, pag_dias from jsonb_array_elements(ag->'cargos') x;$a$, $b$into ap_dias, pag_dias, pag_todos from jsonb_array_elements(ag->'cargos') x;$b$);
  -- Novedades
  d := pg_temp.sub(d, $a$dias_p := nov_dias + case when pag_dias > 0 then ap_dias * nov_dias / pag_dias else 0 end;$a$,
    $b$sd := fn_sol is null and fn_aci is null and not nov_err;   -- 045: cargo sin datos para medir: sus días no cuentan en el reparto
        dias_p := nov_dias + case when pag_dias > 0 and not sd then ap_dias * nov_dias / pag_dias else 0 end;$b$);
  d := pg_temp.sub(d, $a$prop := case when coalesce(es_ap, false) then 0 when pag_dias > 0 then nov_dias / pag_dias else 0 end;$a$,
    $b$prop := case when coalesce(es_ap, false) or sd then 0 when pag_dias > 0 then nov_dias / pag_dias else 0 end;$b$);
  -- Verificación y Verificación Histórica
  d := pg_temp.sub(d, $a$dias_p := (c->>'dias')::numeric + case when pag_dias > 0 then ap_dias * (c->>'dias')::numeric / pag_dias else 0 end;$a$,
    $b$sd := f_ef is null and f_ca is null;   -- 045: cargo sin datos para medir: sus días no cuentan en el reparto
      dias_p := (c->>'dias')::numeric + case when pag_dias > 0 and not sd then ap_dias * (c->>'dias')::numeric / pag_dias else 0 end;$b$);
  d := pg_temp.sub(d, $a$prop := case when coalesce(es_ap, false) then 0 when pag_dias > 0 then (c->>'dias')::numeric / pag_dias else 0 end;$a$,
    $b$prop := case when coalesce(es_ap, false) or sd then 0 when pag_dias > 0 then (c->>'dias')::numeric / pag_dias else 0 end;$b$);
  d := pg_temp.sub(d, $a$'dias_habiles', dh, 'proporcion', round(prop, 6),$a$, $b$'dias_habiles', dh, 'proporcion', round(prop, 6), 'sin_datos', sd,$b$, 2);
  -- avisos
  d := pg_temp.sub(d, $a$if ap_dias > 0 and pag_dias = 0 then$a$, $b$if ap_dias > 0 and pag_todos = 0 then$b$);
  d := pg_temp.sub(d, $a$select count(*) into n_sa from jsonb_array_elements(r->'sin_asignar') x where x->>'agent_id' = ag->>'agent_id';$a$,
    $b$if ap_dias > 0 and pag_dias = 0 and pag_todos > 0 then pend := pend || '"tiene días en Apoyo otra área y sus demás cargos no tienen datos para medirse: no hay resultados para pagarlos"'::jsonb; end if;
    if pag_todos > pag_dias and pag_dias > 0 then pend := pend || to_jsonb(format('%s día(s) en un cargo sin datos para medir: no cuentan en el reparto entre cargos; el pago sale de los resultados de sus otros cargos', round(pag_todos - pag_dias, 2))); end if;
    select count(*) into n_sa from jsonb_array_elements(r->'sin_asignar') x where x->>'agent_id' = ag->>'agent_id';$b$);
  execute d;
  a1 := public.var_calcular_mes(m0); b1 := public.var_calcular_mes(m1, null, hoy - 1);
  p := pg_temp.chk045(a0, a1); if p is not null then raise exception '045 (%): %', m0, p; end if;
  p := pg_temp.chk045(b0, b1); if p is not null then raise exception '045 (%): %', m1, p; end if;
  raise notice '045 verificada. % : agentes % → % | % (hasta ayer): agentes % → %', m0, a0->'totales'->>'agentes', a1->'totales'->>'agentes', m1, b0->'totales'->>'agentes', b1->'totales'->>'agentes';
end $do$;
