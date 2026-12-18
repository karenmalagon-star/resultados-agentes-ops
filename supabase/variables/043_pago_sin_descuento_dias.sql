-- ============================================================================
-- 043 · Pago del mes sin descuento por los días no laborados
-- Pedido de Daniel (input 41, 17 y 18-dic-2026): «Se debería mostrar lo que la persona
-- ganó durante el mes que estuvo, sin el descuento de los días no laborados; ese proceso
-- ya internamente se hace de otra forma.» Ejemplo: 10 días con todos los KPI cumplidos
-- debe dar el valor completo del cargo, no un tercio. «Aplica a todos» (líder incluido).
--
-- Antes:  subtotal del cargo = valor × (días que cuentan ÷ días hábiles del mes) × reconocimiento
--         líder             = valor × (días liderados ÷ días que debía) × reconocimiento
-- Ahora:  subtotal del cargo = valor × proporción × reconocimiento
--           proporción = días de la persona en ese cargo ÷ días de la persona en cargos pagados
--           (1 si estuvo en un solo cargo; si estuvo en varios, las partes suman 1).
--           Los días en Apoyo otra área y los no laborados no entran en la cuenta.
--         líder             = valor × reconocimiento
--         Personas marcadas «de apoyo» (var_agente.es_apoyo): no tienen variable aquí; si un día
--         quedaron en un cargo medible, ese cargo va en $0 con aviso (la página no las muestra y
--         antes sumaban al total una parte mínima; sin el prorrateo sumarían el valor completo).
-- La respuesta trae 'regla_pago' = 'sin_descuento_dias' para que la página sepa qué regla aplica.
-- No cambia ningún indicador, peso, escalera ni multiplicador. Solo var_calcular_mes.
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
-- Lo que NO debe cambiar: todo menos los montos, la proporción nueva, los avisos y la nota.
create or replace function pg_temp.sin_montos(c jsonb) returns jsonb language sql as $$
  select jsonb_build_object(
    'resto', c - 'agentes' - 'lideres' - 'totales' - 'nota' - 'regla_pago',
    'agentes', (select jsonb_agg((a - 'pago_variables' - 'pago_estimado' - 'pendientes' - 'cargos') || jsonb_build_object('cargos', (select jsonb_agg(k - 'subtotal' - 'proporcion' order by k->>'cargo') from jsonb_array_elements(a->'cargos') k)) order by a->>'agent_id') from jsonb_array_elements(c->'agentes') a),
    'lideres', (select jsonb_agg(l - 'pago_variables' - 'pago_estimado' - 'pendientes' order by l->>'lider_uid') from jsonb_array_elements(c->'lideres') l));
$$;

do $do$
declare
  d text; m date; hasta date; hoy date := public.var_hoy_col();
  a0 jsonb; a1 jsonb; ag jsonb; k jsonb; li jsonb; l0 jsonb; n_ag int := 0; n_li int := 0; sp numeric; sd numeric; esp numeric; tol numeric; t0 numeric; t1 numeric;
begin
  if position('043:' in pg_temp.def('var_calcular_mes')) > 0 then raise notice '043 ya estaba aplicada: no se hace nada'; return; end if;
  create temp table _antes043 on commit drop as
    select mm as mes, public.var_calcular_mes(mm, null, case when mm = date_trunc('month', hoy)::date then hoy - 1 end) c
    from (values ((date_trunc('month', hoy) - interval '1 month')::date), (date_trunc('month', hoy)::date)) v(mm);

  d := pg_temp.def('var_calcular_mes');
  d := pg_temp.sub(d, $a$ap_dias numeric; pag_dias numeric; dias_p numeric; es_ap boolean;$a$, $b$ap_dias numeric; pag_dias numeric; dias_p numeric; es_ap boolean; prop numeric;$b$);
  d := pg_temp.sub(d, $a$subtotal := v_nov * (dias_p / dh) * suma;$a$,
                      $b$prop := case when coalesce(es_ap, false) then 0 when pag_dias > 0 then nov_dias / pag_dias else 0 end;   -- 043: sin descuento por días; parte de sus días pagados que estuvo en este cargo
        subtotal := v_nov * prop * suma;$b$);
  d := pg_temp.sub(d, $a$subtotal := valor * (dias_p / dh) * suma;$a$,
                      $b$prop := case when coalesce(es_ap, false) then 0 when pag_dias > 0 then (c->>'dias')::numeric / pag_dias else 0 end;   -- 043: sin descuento por días
      subtotal := valor * prop * suma;$b$);
  d := pg_temp.sub(d, $a$'dias_pago', round(dias_p, 4), 'dias_habiles', dh,$a$, $b$'dias_pago', round(dias_p, 4), 'dias_habiles', dh, 'proporcion', round(prop, 6),$b$, 2);
  d := pg_temp.sub(d, $a$    if coalesce(es_ap, false) then ap_dias := 0; end if;   -- personas de apoyo de otra área: no tienen variable aquí$a$,
                      $b$    if coalesce(es_ap, false) then ap_dias := 0; pend := pend || '"persona de apoyo de otra área: no tiene variable aquí; sus días en un cargo medible van en $0"'::jsonb; end if;   -- 043: personas de apoyo: sin variable$b$);
  d := pg_temp.sub(d, $a$    if dias_debia = 0 and (li->>'dias_liderados')::int > 0 then pend := pend || '"días que debía liderar = 0: revisar fecha de ingreso o ausencias"'::jsonb; end if;
$a$, $b$$b$);
  d := pg_temp.sub(d, $a$'novedades_error', nov_err, 'auditoria_meta_pct'$a$, $b$'novedades_error', nov_err, 'regla_pago', 'sin_descuento_dias', 'auditoria_meta_pct'$b$);
  d := pg_temp.sub(d, $a$subtotal := v_lider * razon * suma;$a$, $b$subtotal := v_lider * suma;   -- 043: sin descuento por días (aplica a todos)$b$);
  d := pg_temp.sub(d, $a$'%s día(s) en Apoyo otra área: cuentan para el pago con los resultados de sus otros días'$a$, $b$'%s día(s) en Apoyo otra área: no se miden ni descuentan; el pago sale de los resultados de sus otros días'$b$);
  d := pg_temp.sub(d, $a$'Montos ESTIMADOS al día: el prorrateo divide por los días hábiles del mes completo; puntualidad y multiplicador pendientes se estiman como cumplidos / 100 %. La liquidación exige digitarlos.'$a$,
                      $b$'Montos ESTIMADOS al día: es lo ganado según los resultados del período, sin descuento por los días no laborados (eso se liquida aparte); puntualidad y multiplicador pendientes se estiman como cumplidos / 100 %. La liquidación exige digitarlos.'$b$);
  execute d;

  -- ---------- auto-verificación (si algo no cuadra, todo se deshace) ----------
  for m, a0 in select mes, c from _antes043 loop
    hasta := case when m = date_trunc('month', hoy)::date then hoy - 1 end;
    a1 := public.var_calcular_mes(m, null, hasta);
    if pg_temp.sin_montos(a0) is distinct from pg_temp.sin_montos(a1) then raise exception '043: en % cambió algo que no es un monto', m; end if;
    if a1->>'regla_pago' is distinct from 'sin_descuento_dias' then raise exception '043: falta la marca de la regla'; end if;
    for ag in select * from jsonb_array_elements(a1->'agentes') loop
      sp := 0; select coalesce(sum((x->>'dias')::numeric), 0) into sd from jsonb_array_elements(ag->'cargos') x;
      for k in select * from jsonb_array_elements(ag->'cargos') loop
        sp := sp + (k->>'proporcion')::numeric;
        if sd > 0 and abs((k->>'proporcion')::numeric - (k->>'dias')::numeric / sd) > 0.00001 and not exists (select 1 from var_agente g where g.agent_id = ag->>'agent_id' and g.es_apoyo) then
          raise exception '043: % · % · % · la proporción % no es días del cargo ÷ días pagados (%)', m, ag->>'nombre', k->>'cargo', k->>'proporcion', round((k->>'dias')::numeric / sd, 6); end if;
        -- subtotal nuevo = valor × proporción × reconocimiento (reconocimiento viene redondeado a 0,1 %)
        esp := (k->>'valor')::numeric * (k->>'proporcion')::numeric * (k->>'reconocimiento')::numeric / 100;
        tol := (k->>'valor')::numeric * 0.0006 + 1;
        if abs((k->>'subtotal')::numeric - esp) > tol then raise exception '043: % · % · subtotal % no es valor × proporción × reconocimiento (%)', m, ag->>'nombre', k->>'subtotal', round(esp); end if;
        n_ag := n_ag + 1;
      end loop;
      if jsonb_array_length(ag->'cargos') > 0 and sp > 0 and abs(sp - 1) > 0.0003 then raise exception '043: % · % · las proporciones suman %', m, ag->>'nombre', sp; end if;
      if abs((ag->>'pago_estimado')::numeric - round((ag->>'pago_variables')::numeric * (ag->>'multiplicador')::numeric / 100)) > 1 then raise exception '043: % · % · pago estimado no es subtotal × multiplicador', m, ag->>'nombre'; end if;
    end loop;
    for li in select * from jsonb_array_elements(a1->'lideres') loop
      esp := (li->>'valor')::numeric * (li->>'reconocimiento')::numeric / 100;
      if abs((li->>'pago_variables')::numeric - esp) > (li->>'valor')::numeric * 0.0006 + 1 then raise exception '043: % · líder % · % no es valor × reconocimiento (%)', m, li->>'nombre', li->>'pago_variables', round(esp); end if;
      select x into l0 from jsonb_array_elements(a0->'lideres') x where x->>'lider_uid' = li->>'lider_uid';
      if (li->>'pago_variables')::numeric < (l0->>'pago_variables')::numeric - 1 then raise exception '043: % · líder % · el pago bajó', m, li->>'nombre'; end if;
      n_li := n_li + 1;
    end loop;
    t0 := (a0->'totales'->>'total')::numeric; t1 := (a1->'totales'->>'total')::numeric;
    if t1 < t0 then raise exception '043: el total de % bajó (% → %)', m, t0, t1; end if;
    raise notice '043 · %: total estimado % → %', to_char(m, 'YYYY-MM'), t0, t1;
  end loop;
  if n_ag = 0 or n_li = 0 then raise exception '043: no se verificó ningún cargo (%) o líder (%)', n_ag, n_li; end if;
end $do$;
