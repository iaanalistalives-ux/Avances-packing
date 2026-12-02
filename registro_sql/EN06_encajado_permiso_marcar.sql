-- EN06 · Estatus del Cliente: quién ve el formulario y quién marca. APLICADO 02/12/2026 con el «procede» de Christian (migración en06_encajado_permiso_marcar).
-- Marcha atrás: quitar el bloque "EN06" de encajado_marcar_cliente y drop function encajado_puede_marcar(); drop table encajado_quien_marca;
create table public.encajado_quien_marca (
  usuario text primary key, nombre text not null, marca boolean not null default false);
alter table public.encajado_quien_marca enable row level security;
revoke all on public.encajado_quien_marca from anon, authenticated;
insert into public.encajado_quien_marca values
  ('gpalomino','GISELLA PALOMINO',true), ('ctalepcio','CHRISTIAN TALEPCIO',true), ('rcamogliano','RODRIGO CAMOGLIANO',false);
create function public.encajado_puede_marcar() returns jsonb
language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('ve', q.usuario is not null, 'puede', coalesce(q.marca,false))
  from (select 1) u left join encajado_quien_marca q on q.usuario = lower(enc_usuario_sesion())
$$;
revoke all on function public.encajado_puede_marcar() from public;
grant execute on function public.encajado_puede_marcar() to anon, authenticated;
-- En encajado_marcar_cliente, después de comprobar la sesión:
--   /* EN06 */ if not exists (select 1 from encajado_quien_marca where usuario = lower(v_usr) and marca) then
--     return jsonb_build_object('ok', false, 'error', 'Solo quien registra el Estatus del Cliente puede hacer este cambio.'); end if;
