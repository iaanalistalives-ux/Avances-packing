-- EN10_encajado_estatus_lista_de_todas_las_op  (22/12/2026)  ·  SOLO REGISTRO: ya fue ejecutado por Claude. Guardar sin Run.
-- Pedido de Christian: cuando una PO y color tiene dos OP, el «% Auditado» de Estatus del Cliente debe salir igual que en el
-- dashboard (lote ÷ cantidad lista sumada de todas sus OP). La función agrega «listaTotal»; lo demás no cambia.
do $mig$
declare v text; w text;
begin
  select pg_get_functiondef(oid) into v from pg_proc where proname = 'encajado_auditorias_de' and pronamespace = 'public'::regnamespace;
  insert into portal_respaldo_funciones(proname, def, motivo) values ('encajado_auditorias_de', v, 'EN10 antes: sin listaTotal');
  w := replace(v, '''meses'',           coalesce(p_meses, 0),',
    '''listaTotal'',      coalesce((select sum(cantidad_lista) from encajado_avances where enc_clave(grupo, estilo, po, color) = enc_clave(p_grupo, p_estilo, p_po, p_color)), 0),
    ''meses'',           coalesce(p_meses, 0),');
  if w = v then raise exception 'No se encontró dónde agregar listaTotal'; end if;
  execute w;
end $mig$;
-- Marcha atrás: ejecutar la definición «EN10 antes» de portal_respaldo_funciones.
