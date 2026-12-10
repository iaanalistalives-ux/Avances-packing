-- EN07 · Avance de encajado y estatus del cliente por OP (10/12/2026)
-- Caso: PAK-152, PO LIVES-U-127, color BLACK con dos OP (25387 y 25737, adelanto de la talla M).
-- Antes el avance juntaba grupo + estilo + PO + color sin la OP y se quedaba con la OP de la
-- primera fila subida: la 25387 BLACK no salía en Estatus del Cliente.
-- Ahora: un avance por grupo + estilo + PO + color + OP, y la marca del cliente por avance (OP).
-- Las auditorías siguen por PO + color (Sistemas audita la PO y color completos) y el
-- % auditado se calcula sobre la suma de las OP de esa PO y color.
-- Archivo de registro: se guarda sin Run.

-- 1. El historial guarda la OP (las filas viejas quedan sin OP y valen para toda la PO y color)
alter table public.encajado_historial add column if not exists op text;

-- 2. Carga: un avance por OP
create or replace function public.encajado_guardar_lote(p jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_usr   text := enc_usuario_sesion();
  v_po    text := upper(enc_txt(p->>'po'));
  v_kpo   text := enc_clave_po(p->>'po');
  v_token text;
  v_prev  jsonb;
  v_ahora timestamptz := now();
  v_ftxt  text := to_char(now() at time zone 'America/Lima', 'YYYY-MM-DD HH24:MI');
  f jsonb; d jsonb; v_tot numeric; v_ped numeric;
  v_est_res text := ''; v_sin int := 0; v_avi int := 0; v_nfil int := 0;
  v_avances int := 0; v_aviso_av text := ''; v_quitados int := 0;
  v_ops text[] := '{}';
  v_borrados text[] := '{}';
  v_res jsonb;
  r record; v_id int; v_nueva boolean;
begin
  if v_usr is null then raise exception 'No hay una sesión activa: cierra y vuelve a abrir la herramienta.'; end if;
  if not public.encajado_puede_subir() then return jsonb_build_object('ok', false, 'error', 'Tu usuario no tiene permiso para subir avances. Pídelo a Datos e IA.'); end if;
  if v_po = '' then return jsonb_build_object('ok', false, 'error', 'falta la PO'); end if;

  perform pg_advisory_xact_lock(hashtext('encajado_po|' || v_kpo));

  v_token := enc_txt(p->>'id_carga') || '|' || v_kpo || '|' || coalesce(p->>'lote', '');
  if coalesce(p->>'lote','') <> '' then
    select resultado into v_prev from encajado_lotes where token = v_token;
    if v_prev is not null then return v_prev || jsonb_build_object('repetido', true); end if;
  end if;

  for f in select * from jsonb_array_elements(coalesce(p->'filas','[]'::jsonb)) loop
    if jsonb_typeof(f) <> 'array' or jsonb_array_length(f) <> 11 then
      return jsonb_build_object('ok', false, 'error',
        'El cargador envió ' || coalesce(jsonb_array_length(f),0) || ' campos por fila y este backend espera 11. ' ||
        'Son versiones distintas: sube la última versión del cargador a GitHub, recárgala con ' ||
        'Ctrl+Shift+R y vuelve a intentar. No se guardó nada.');
    end if;
  end loop;

  /* Reemplazo: al subir de nuevo, se borra lo anterior del MISMO color y de la MISMA OP.
     - El color se compara por su descripción (BONE = código vacío + BONE = código BONE + BONE).
     - La OP del archivo es la que trae el Excel (lista 'ops') o, si no la trae, la que resuelve OPS.
     - Lo que quedó sin OP en la base también se reemplaza.
     - Otra OP de la misma PO y color no se toca. */
  if coalesce(p->>'primero','0') = '1' and jsonb_array_length(coalesce(p->'colores','[]'::jsonb)) > 0 then
    select coalesce(array_agg(distinct z.x), '{}') into v_ops from (
      select upper(btrim(o)) as x from unnest(string_to_array(coalesce(p->>'ops',''), ',')) o
      union
      select upper(btrim(coalesce(nullif(enc_txt(f2->>1),''), enc_resolver_ops(f2, p->>'grupo')->>'op', '')))
        from jsonb_array_elements(coalesce(p->'filas','[]'::jsonb)) f2
    ) z where z.x <> '';

    with del as (
      delete from encajado_detalle x
       where enc_clave_po(x.po) = v_kpo
         and ( enc_clave_color(coalesce(x.cod_color,'') || ' ' || coalesce(x.color,'')) in
                 (select enc_clave_color(c) from jsonb_array_elements_text(p->'colores') c)
            or enc_clave_color(x.color) in
                 (select enc_clave_color(k) from jsonb_object_keys(coalesce(p->'reqPorColor','{}'::jsonb)) k) )
         and ( cardinality(v_ops) = 0
            or coalesce(btrim(x.op),'') = ''
            or upper(btrim(x.op)) = any(v_ops) )
      returning enc_clave(x.grupo, x.estilo, x.po, x.color) || '#' || upper(btrim(coalesce(x.op,''))) as k
    )
    select coalesce(array_agg(distinct k), '{}') into v_borrados from del;
  end if;

  for f in select * from jsonb_array_elements(coalesce(p->'filas','[]'::jsonb)) loop
    d := enc_resolver_ops(f, p->>'grupo');
    v_tot := null;
    select enc_n(e.value) into v_tot
      from jsonb_each(coalesce(p->'reqPorColor','{}'::jsonb)) e
     where upper(e.key) = upper(enc_txt(f->>5)) limit 1;
    v_ped := nullif(d->>'pedido','')::numeric;
    if d->>'match' <> 'SIN MATCH' and coalesce(v_ped,0) <> 0 and v_tot is not null and v_tot <> v_ped then
      d := d || jsonb_build_object(
        'avisos', case when coalesce(d->>'avisos','') <> '' then d->>'avisos' || ' · ' else '' end ||
                  'el color pide ' || enc_num_txt(v_ped) || ' en OPS y el Excel trae ' || enc_num_txt(v_tot) ||
                  ' requeridas sumando sus tallas',
        'match', case when d->>'match' = 'OK' then 'OK CON AVISOS' else d->>'match' end);
    end if;
    if v_est_res = '' and coalesce(d->>'estilo','') <> '' then v_est_res := d->>'estilo'; end if;
    if d->>'match' = 'SIN MATCH' then v_sin := v_sin + 1;
    elsif coalesce(d->>'avisos','') <> '' then v_avi := v_avi + 1; end if;

    insert into encajado_detalle (id_carga, fecha_carga, fecha_carga_ts, archivo, cliente, grupo, packing,
        po, op, estilo, estilo_cliente, cod_color, color, talla, taller,
        requeridas, encajadas, saldos, pedido_ops, match_ops, avisos)
    values (enc_txt(p->>'id_carga'), v_ftxt, v_ahora, enc_txt(p->>'archivo'), enc_txt(p->>'cliente'), d->>'grupo',
        enc_txt(p->>'packing'), v_po,
        case when enc_txt(f->>1) <> '' then enc_txt(f->>1) else coalesce(d->>'op','') end,
        d->>'estilo', d->>'ecliente', enc_txt(f->>4),
        enc_txt(f->>5), enc_txt(f->>6), enc_txt(f->>7), enc_n(f->8), enc_n(f->9), enc_n(f->10),
        v_ped, d->>'match', coalesce(d->>'avisos',''));
    v_nfil := v_nfil + 1;
  end loop;

  if coalesce(p->>'ultimo','0') = '1' then
    /* EN07: un avance por grupo + estilo + PO + color + OP */
    for r in
      select grupo, estilo, po, color,
             upper(btrim(coalesce(op,'')))                          as op,
             coalesce((array_agg(pedido_ops order by id))[1], 0)    as pedido,
             sum(coalesce(encajadas,0))                             as lista,
             min(id)                                                as orden
        from encajado_detalle
       where enc_clave_po(po) = v_kpo
       group by grupo, estilo, po, color, upper(btrim(coalesce(op,'')))
       order by min(id)
    loop
      /* 1) el avance de esa misma OP */
      select min(a.id) into v_id from encajado_avances a
       where enc_clave(a.grupo, a.estilo, a.po, a.color) = enc_clave(r.grupo, r.estilo, r.po, r.color)
         and upper(btrim(coalesce(a.op,''))) = r.op;
      /* 2) si no hay, se reutiliza un avance de la misma PO y color cuya OP ya no tiene detalle
            (la OP cambió o venía vacía): así conserva su estatus del cliente */
      if v_id is null then
        select min(a.id) into v_id from encajado_avances a
         where enc_clave(a.grupo, a.estilo, a.po, a.color) = enc_clave(r.grupo, r.estilo, r.po, r.color)
           and not exists (select 1 from encajado_detalle dd
                            where enc_clave_po(dd.po) = v_kpo
                              and enc_clave(dd.grupo, dd.estilo, dd.po, dd.color) = enc_clave(a.grupo, a.estilo, a.po, a.color)
                              and upper(btrim(coalesce(dd.op,''))) = upper(btrim(coalesce(a.op,''))));
      end if;
      v_nueva := v_id is null;
      if v_nueva then
        insert into encajado_avances (fecha, fecha_ts, semana, grupo, estilo, po, color, op,
            cantidad_pedido, cantidad_lista, estatus_cliente, fecha_cliente, fecha_cliente_iso, fecha_cliente_ts)
        values (to_char(v_ahora at time zone 'America/Lima', 'DD/MM/YYYY'), v_ahora,
            to_char(v_ahora at time zone 'America/Lima', 'IW')::int::text,
            r.grupo, r.estilo, r.po, r.color, r.op, r.pedido, r.lista, '', '', '', null);
      else
        update encajado_avances
           set fecha = to_char(v_ahora at time zone 'America/Lima', 'DD/MM/YYYY'), fecha_ts = v_ahora,
               semana = to_char(v_ahora at time zone 'America/Lima', 'IW')::int::text,
               grupo = r.grupo, estilo = r.estilo, po = r.po, color = r.color, op = r.op,
               cantidad_pedido = r.pedido, cantidad_lista = r.lista
         where id = v_id;
      end if;
      insert into encajado_historial (accion, usuario, grupo, estilo, po, color, op, detalle)
      values (case when v_nueva then 'CREAR' else 'ACTUALIZAR' end, v_usr, r.grupo, r.estilo, r.po, r.color, r.op,
              'Cantidad Lista = ' || enc_num_txt(r.lista) || ' (desde la carga de Avance de Encajado)');
      /* Mismo OP, PO y color pero con OTRO grupo (error de OPS en una carga anterior): el registro viejo,
         sin estatus del cliente y sin detalle detras, se quita para que no quede duplicado. */
      if btrim(coalesce(r.op,'')) <> '' then
        delete from encajado_avances a
         where enc_clave_po(a.po) = v_kpo
           and upper(btrim(a.op)) = upper(btrim(r.op))
           and enc_clave_color(a.color) = enc_clave_color(r.color)
           and upper(btrim(a.grupo)) <> upper(btrim(r.grupo))
           and coalesce(btrim(a.estatus_cliente),'') = ''
           and not exists (select 1 from encajado_detalle dd
                            where enc_clave_po(dd.po) = v_kpo
                              and enc_clave(dd.grupo, dd.estilo, dd.po, dd.color) = enc_clave(a.grupo, a.estilo, a.po, a.color));
      end if;
      v_avances := v_avances + 1;
    end loop;

    /* Avances cuyo detalle se reemplazó en esta misma subida y ya no tienen detalle de su OP
       se quitan, salvo los que ya tienen estatus del cliente. */
    if cardinality(v_borrados) > 0 then
      delete from encajado_avances a
       where enc_clave_po(a.po) = v_kpo
         and coalesce(btrim(a.estatus_cliente),'') = ''
         and enc_clave(a.grupo, a.estilo, a.po, a.color) || '#' || upper(btrim(coalesce(a.op,''))) = any(v_borrados)
         and not exists (select 1 from encajado_detalle dd
                          where enc_clave_po(dd.po) = v_kpo
                            and enc_clave(dd.grupo, dd.estilo, dd.po, dd.color) = enc_clave(a.grupo, a.estilo, a.po, a.color)
                            and upper(btrim(coalesce(dd.op,''))) = upper(btrim(coalesce(a.op,''))));
      get diagnostics v_quitados = row_count;
    end if;

    insert into encajado_cargas (id_carga, fecha_carga, fecha_carga_ts, archivo, cliente, grupo, packing,
        po, op, estilo, cuadros, filas, requeridas, encajadas)
    values (enc_txt(p->>'id_carga'), v_ftxt, v_ahora, enc_txt(p->>'archivo'), enc_txt(p->>'cliente'),
        enc_txt(p->>'grupo'), enc_txt(p->>'packing'), v_po, enc_txt(p->>'op'),
        coalesce(nullif(v_est_res,''), enc_txt(p->>'estilo')),
        enc_n(p->'cuadros'), enc_n(p->'totalFilas'), enc_n(p->'totalReq'), enc_n(p->'totalEnc'));
  end if;

  v_res := jsonb_build_object('ok', true, 'po', v_po, 'filas', v_nfil, 'sinMatch', v_sin, 'conAvisos', v_avi,
                              'avances', v_avances, 'avancesQuitados', v_quitados, 'avisoAvances', v_aviso_av);
  if coalesce(p->>'lote','') <> '' then
    insert into encajado_lotes (token, usuario, resultado) values (v_token, v_usr, v_res);
  end if;
  return v_res;
end;
$function$;

-- 3. Marca del cliente: por avance (OP). Se agrega p_op (opcional) para quien llegue sin id.
drop function if exists public.encajado_marcar_cliente(integer, text, text, text, text, text, text);
create or replace function public.encajado_marcar_cliente(p_id integer, p_grupo text, p_estilo text, p_po text,
    p_color text, p_estatus text, p_nombre text default null, p_op text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_usr text := enc_usuario_sesion();
  v_est text := upper(enc_txt(p_estatus));
  v_quitar boolean := false;
  v_id int; v_ult text; v_op text;
  v_ahora timestamptz := now();
begin
  if v_usr is null then raise exception 'No hay una sesión activa: cierra y vuelve a abrir la herramienta.'; end if;
  /* EN06: solo quien está en encajado_quien_marca con marca = sí */
  if not exists (select 1 from encajado_quien_marca where usuario = lower(v_usr) and marca) then
    return jsonb_build_object('ok', false, 'error', 'Solo quien registra el Estatus del Cliente puede hacer este cambio.'); end if;
  if v_est in ('SIN_ESTATUS','QUITAR') then v_quitar := true; end if;
  if not v_quitar and v_est not in ('APROBADO_CLIENTE','RECHAZADO_CLIENTE') then
    return jsonb_build_object('ok', false, 'error', 'statusCliente inválido.'); end if;

  select id into v_id from encajado_avances
   where id = p_id and enc_clave(grupo, estilo, po, color) = enc_clave(p_grupo, p_estilo, p_po, p_color);
  if v_id is null then
    select min(id) into v_id from encajado_avances
     where enc_t(grupo) = enc_t(p_grupo) and enc_t(estilo) = enc_t(p_estilo)
       and enc_t(po) = enc_t(p_po) and enc_t(color) = enc_t(p_color)
       and (coalesce(btrim(p_op),'') = '' or upper(btrim(coalesce(op,''))) = upper(btrim(p_op)));
  end if;
  if v_id is null then
    return jsonb_build_object('ok', false,
      'error', 'No se encontró el registro (Grupo/Estilo/PO/Color/OP no coincide con ninguna fila).');
  end if;
  select upper(btrim(coalesce(op,''))) into v_op from encajado_avances where id = v_id;

  if v_quitar then
    update encajado_avances
       set estatus_cliente = '', fecha_cliente = '', fecha_cliente_iso = '', fecha_cliente_ts = null
     where id = v_id;
    insert into encajado_historial (accion, usuario, nombre, grupo, estilo, po, color, op, detalle)
    values ('ESTATUS_CLIENTE', v_usr, nullif(enc_txt(p_nombre),''), p_grupo, p_estilo, p_po, p_color, v_op, 'Estatus quitado (corrección)');
    return jsonb_build_object('ok', true, 'id', v_id, 'fecha', '');
  end if;

  select resultado into v_ult from encajado_aud_vivo
   where es_final and clave = enc_clave(p_grupo, p_estilo, p_po, p_color)
   order by fecha desc nulls last, fila_hoja desc limit 1;

  update encajado_avances
     set estatus_cliente   = v_est,
         fecha_cliente     = to_char(v_ahora at time zone 'America/Lima', 'DD/MM/YYYY HH24:MI'),
         fecha_cliente_iso = to_char(v_ahora at time zone 'America/Lima', 'YYYY-MM-DD HH24:MI'),
         fecha_cliente_ts  = v_ahora
   where id = v_id;

  insert into encajado_historial (accion, usuario, nombre, grupo, estilo, po, color, op, detalle)
  values ('ESTATUS_CLIENTE', v_usr, nullif(enc_txt(p_nombre),''), p_grupo, p_estilo, p_po, p_color, v_op,
          v_est || case when coalesce(v_ult,'') <> 'APROBADO'
                        then ' [AVISO: la última auditoría final no es APROBADO — revisar]' else '' end);

  return jsonb_build_object('ok', true, 'id', v_id,
    'fecha', to_char(v_ahora at time zone 'America/Lima', 'DD/MM/YYYY HH24:MI'));
end;
$function$;
revoke all on function public.encajado_marcar_cliente(integer, text, text, text, text, text, text, text) from public, anon;
grant execute on function public.encajado_marcar_cliente(integer, text, text, text, text, text, text, text) to authenticated;

-- 4. Estatus para el visor: además del de siempre (PO + color), uno por OP
create or replace function public.encajado_estatus()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with e as (
    select id, enc_clave(grupo, estilo, po, color) as k, enc_norm(op) as o,
           jsonb_build_object('e', btrim(coalesce(estatus_cliente,'')),
                              'f', coalesce(fecha_cliente_iso,''),
                              'l', coalesce(cantidad_lista,0),
                              'p', coalesce(cantidad_pedido,0)) as x
      from encajado_avances
  )
  select jsonb_build_object(
    'ok', true,
    'estatus', coalesce((select jsonb_object_agg(k, x order by id) from e where k <> '|||'), '{}'::jsonb),
    'estatusOp', coalesce((select jsonb_object_agg(k || '|' || o, x order by id) from e where k <> '|||'), '{}'::jsonb),
    'filas', (select count(distinct k) from e where k <> '|||'),
    'fuente', 'supabase')
$function$;

-- 5. Marcas del cliente (pestaña Tendencia): cada marca va a su avance (OP)
create or replace view public.publico_encajado_cliente_marcas as
 with h as (
   select hh.id, hh.fecha,
          enc_clave(hh.grupo, hh.estilo, hh.po, hh.color) as k,
          upper(btrim(coalesce(hh.op,''))) as o,
          case when hh.detalle like 'APROBADO_CLIENTE%' then 'APROBADO_CLIENTE'
               when hh.detalle like 'RECHAZADO_CLIENTE%' then 'RECHAZADO_CLIENTE'
               else 'QUITADO' end as e
     from encajado_historial hh
    where hh.accion = 'ESTATUS_CLIENTE'
 ), d as (
   select x.id, x.fecha, x.k, x.o, x.e, x.ant
     from (select h.*, lag(h.e) over (partition by h.k, h.o order by h.id) as ant from h) x
    where x.ant is distinct from x.e
 ), n as (
   select x.id, x.fecha, x.k, x.o, x.e
     from (select d.*, lead(d.e) over (partition by d.k, d.o order by d.id) as sig from d) x
    where x.e <> 'QUITADO' and x.sig is distinct from 'QUITADO'
 ), av as (
   select distinct on (enc_clave(a.grupo, a.estilo, a.po, a.color)) a.id,
          enc_clave(a.grupo, a.estilo, a.po, a.color) as k
     from encajado_avances a
    order by enc_clave(a.grupo, a.estilo, a.po, a.color), (coalesce(a.estatus_cliente,'') <> '') desc, a.id
 )
 select n.id,
        coalesce(a1.id, av.id) as avance_id,
        n.e as estatus,
        (n.fecha at time zone 'America/Lima')::date as fecha,
        to_char(n.fecha at time zone 'America/Lima', 'IYYY-IW') as semana_iso
   from n
   left join lateral (select min(a.id) as id from encajado_avances a
                       where n.o <> '' and enc_clave(a.grupo, a.estilo, a.po, a.color) = n.k
                         and upper(btrim(coalesce(a.op,''))) = n.o) a1 on true
   left join av on av.k = n.k
  where coalesce(a1.id, av.id) is not null
 union all
 select 1000000000::bigint + a.id as id,
        a.id as avance_id,
        a.estatus_cliente as estatus,
        (a.fecha_cliente_ts at time zone 'America/Lima')::date as fecha,
        to_char(a.fecha_cliente_ts at time zone 'America/Lima', 'IYYY-IW') as semana_iso
   from encajado_avances a
  where a.estatus_cliente in ('APROBADO_CLIENTE','RECHAZADO_CLIENTE')
    and (a.fecha_cliente_ts is null
         or a.fecha_cliente_ts < (select min(h.fecha) from h)
         or not exists (select 1 from h where h.k = enc_clave(a.grupo, a.estilo, a.po, a.color)
                                          and (h.o = '' or h.o = upper(btrim(coalesce(a.op,''))))));

-- 6. Dashboard: una fila por OP; el % auditado se calcula sobre la suma de las OP de la PO y color
create or replace view public.publico_encajado_dashboard as
 with agg as (
   select clave,
          count(*) as n_todas,
          count(*) filter (where es_final) as n_final,
          coalesce(sum(lote) filter (where es_final), 0::numeric) as suma_lotes,
          (array_agg(resultado order by fecha desc nulls last, fila_hoja desc) filter (where es_final))[1] as estatus,
          (array_agg(fecha_txt order by fecha desc nulls last, fila_hoja desc) filter (where es_final))[1] as ultima
     from encajado_aud_vivo
    group by clave
 ), v as (
   select a.*, sum(a.cantidad_lista) over (partition by enc_clave(a.grupo, a.estilo, a.po, a.color)) as lista_clave
     from encajado_avances a
 )
 select v.id, v.fecha, v.semana, v.grupo, v.estilo, v.po, v.color, v.op,
        v.cantidad_pedido, v.cantidad_lista,
        case when v.cantidad_pedido > 0 then v.cantidad_lista / v.cantidad_pedido else null::numeric end as pct_listo,
        case when v.lista_clave > 0 then coalesce(g.suma_lotes, 0) / v.lista_clave else null::numeric end as pct_auditado,
        coalesce(g.estatus, '') as estatus_auditoria,
        coalesce(g.n_final, 0::bigint) as num_auditorias,
        coalesce(g.n_todas, 0::bigint) as num_auditorias_todas,
        coalesce(g.ultima, '') as ultima_auditoria,
        v.estatus_cliente,
        v.fecha_cliente
   from v
   left join agg g on g.clave = enc_clave(v.grupo, v.estilo, v.po, v.color);

-- 7. Eliminar desde «Lo ya subido»: la constancia guarda la OP
create or replace function public.enc_borrar_avance_int(p_id integer, p_usr text, p_nombre text, p_lote text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare a encajado_avances%rowtype; n_det int := 0; n_car int := 0; v_ids text[];
begin
  select * into a from encajado_avances where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'id', p_id, 'error', 'no existe'); end if;
  perform pg_advisory_xact_lock(hashtext('encajado_po|' || enc_clave_po(a.po)));
  insert into encajado_borrados(lote,usuario,tabla,fila) values (p_lote,p_usr,'encajado_avances',to_jsonb(a));
  insert into encajado_borrados(lote,usuario,tabla,fila)
    select p_lote,p_usr,'encajado_detalle',to_jsonb(d) from encajado_detalle d
     where enc_clave(d.grupo,d.estilo,d.po,d.color)=enc_clave(a.grupo,a.estilo,a.po,a.color)
       and coalesce(d.op,'')=coalesce(a.op,'');
  select coalesce(array_agg(distinct d.id_carga),'{}') into v_ids from encajado_detalle d
   where enc_clave(d.grupo,d.estilo,d.po,d.color)=enc_clave(a.grupo,a.estilo,a.po,a.color)
     and coalesce(d.op,'')=coalesce(a.op,'');
  delete from encajado_detalle d
   where enc_clave(d.grupo,d.estilo,d.po,d.color)=enc_clave(a.grupo,a.estilo,a.po,a.color)
     and coalesce(d.op,'')=coalesce(a.op,'');
  get diagnostics n_det = row_count;
  insert into encajado_borrados(lote,usuario,tabla,fila)
    select p_lote,p_usr,'encajado_cargas',to_jsonb(c) from encajado_cargas c
     where c.id_carga = any(v_ids) and not exists (select 1 from encajado_detalle d where d.id_carga=c.id_carga);
  delete from encajado_cargas c
   where c.id_carga = any(v_ids) and not exists (select 1 from encajado_detalle d where d.id_carga=c.id_carga);
  get diagnostics n_car = row_count;
  delete from encajado_avances where id = p_id;
  insert into encajado_historial(fecha,accion,usuario,nombre,grupo,estilo,po,color,op,detalle)
    values (now(),'ELIMINAR',p_usr,coalesce(nullif(p_nombre,''),p_usr),a.grupo,a.estilo,a.po,a.color,upper(btrim(coalesce(a.op,''))),
      'OP '||coalesce(a.op,'')||' · Cantidad Lista = '||coalesce(a.cantidad_lista::text,'')||' · estatus cliente: '||coalesce(nullif(a.estatus_cliente,''),'sin marcar')||' · lote '||p_lote);
  return jsonb_build_object('ok', true, 'id', p_id, 'detalle', n_det, 'cargas', n_car);
end $function$;

-- 8. Arreglo del caso PAK-152 · LIVES-U-127 · BLACK (sin estatus del cliente, nada que perder)
--    Antes: avance 1285, OP 25737, pedido 487, lista 1 395 (las dos OP sumadas).
--    Después: 1285 = OP 25737 (pedido 487, lista 513) y avance nuevo OP 25387 (pedido 844, lista 882).
update public.encajado_avances set cantidad_pedido = 487, cantidad_lista = 513
 where id = 1285 and op = '25737' and coalesce(estatus_cliente,'') = '';
insert into public.encajado_avances (fecha, fecha_ts, semana, grupo, estilo, po, color, op,
    cantidad_pedido, cantidad_lista, estatus_cliente, fecha_cliente, fecha_cliente_iso, fecha_cliente_ts)
select fecha, fecha_ts, semana, grupo, estilo, po, color, '25387', 844, 882, '', '', '', null
  from public.encajado_avances
 where id = 1285
   and not exists (select 1 from public.encajado_avances b
                    where b.po = 'LIVES-U-127' and b.color = 'BLACK' and b.op = '25387');
insert into public.encajado_historial (accion, usuario, grupo, estilo, po, color, op, detalle)
values ('ACTUALIZAR', 'ctalepcio', 'PAK-152', '23366', 'LIVES-U-127', 'BLACK', '25737', 'Cantidad Lista = 513 (EN07: avance separado por OP)'),
       ('CREAR',      'ctalepcio', 'PAK-152', '23366', 'LIVES-U-127', 'BLACK', '25387', 'Cantidad Lista = 882 (EN07: avance separado por OP)');

-- 9. Vista previa de la carga: además de por color, por color + OP (coloresOp)
create or replace function public.encajado_resumen_po(p_po text)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with x as (
    select enc_clave_color(coalesce(cod_color,'') || ' ' || coalesce(color,'')) as k,
           upper(btrim(coalesce(op,''))) as o,
           encajadas, enc_txt(taller) as corte, fecha_carga, id
      from encajado_detalle
     where enc_clave_po(po) = enc_clave_po(p_po)
  ), c as (
    select k, sum(coalesce(encajadas,0)) as enc, count(*) as tallas,
           coalesce((select jsonb_agg(corte order by m) from
             (select corte, min(id) as m from x x2 where x2.k = x.k and corte <> '' group by corte) z), '[]'::jsonb) as cortes,
           max(coalesce(fecha_carga,'')) as fecha
      from x group by k
  ), co as (
    select k || case when o <> '' then ' · OP ' || o else '' end as ko,
           sum(coalesce(encajadas,0)) as enc, count(*) as tallas,
           coalesce((select jsonb_agg(corte order by m) from
             (select corte, min(id) as m from x x2 where x2.k = x.k and x2.o = x.o and corte <> '' group by corte) z), '[]'::jsonb) as cortes,
           max(coalesce(fecha_carga,'')) as fecha
      from x group by k, o
  )
  select case when coalesce(btrim(p_po),'') = '' then jsonb_build_object('ok', false, 'error', 'falta la PO')
         else jsonb_build_object('ok', true, 'po', upper(enc_txt(p_po)),
           'colores', coalesce((select jsonb_object_agg(k, jsonb_build_object('enc', enc, 'tallas', tallas,
                                'cortes', cortes, 'fecha', fecha)) from c), '{}'::jsonb),
           'coloresOp', coalesce((select jsonb_object_agg(ko, jsonb_build_object('enc', enc, 'tallas', tallas,
                                'cortes', cortes, 'fecha', fecha)) from co), '{}'::jsonb),
           'nuevo', not exists (select 1 from c)) end
$function$;
