-- Etapa 1: la invitación real guarda lo mismo que pide la confirmación de la demo.
alter table public.familias
  add column tipo text not null default 'fam' check (tipo in ('fam','ind','grp')),
  add column saludo text check (length(saludo) <= 20),
  add column asistentes jsonb not null default '[]'
    check (jsonb_typeof(asistentes) = 'array' and jsonb_array_length(asistentes) <= 30),
  add column adultos integer not null default 0 check (adultos >= 0),
  add column ninos integer not null default 0 check (ninos >= 0),
  add column dieta text check (length(dieta) <= 200),
  add constraint nombre_tamano check (length(nombre) between 1 and 80),
  add constraint celular_formato check (celular is null or celular ~ '^3[0-9]{9}$');

-- La invitación devuelve también el paquete (el video es de Gestión/Premium) y los datos de la respuesta.
create or replace function public.invitacion(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.familias; e public.eventos; pq text; rf text;
begin
  if coalesce(p_token, '') !~ '^[a-z2-9]{10}$' then return null; end if;
  select * into f from public.familias where token = p_token;
  if not found then return null; end if;
  select * into e from public.eventos where id = f.evento_id;
  if e.estado in ('cancelado') or e.datos_borrados is not null or not e.permitir_envio then return null; end if;
  select nombre into pq from public.paquetes where id = e.paquete_id;
  select codigo_referido into rf from public.clientes where id = e.cliente_id;
  if f.abierto is null then
    update public.familias set abierto = now() where id = f.id;
  end if;
  return jsonb_build_object(
    'familia', jsonb_build_object('nombre', f.nombre, 'tipo', f.tipo, 'saludo', f.saludo, 'cupos', f.cupos,
               'estado', f.estado, 'confirmados', f.confirmados, 'asistentes', f.asistentes,
               'adultos', f.adultos, 'ninos', f.ninos, 'dieta', f.dieta, 'mensaje', f.mensaje, 'mesa', f.mesa),
    'evento', jsonb_build_object('tipo', e.tipo, 'festejado', e.festejado, 'fecha', e.fecha,
               'hora', e.hora, 'lugar', e.lugar, 'direccion', e.direccion, 'mapa_url', e.mapa_url,
               'fecha_limite_rsvp', e.fecha_limite_rsvp, 'diseno', e.diseno,
               'contenido', e.contenido, 'musica', e.musica, 'foto_path', e.foto_path,
               'paquete', pq, 'ref', rf, 'cerrado', e.estado = 'cerrado'));
end $$;

drop function public.responder_invitacion(text, boolean, integer, text);
create function public.responder_invitacion(p_token text, p_asiste boolean,
  p_adultos integer default 1, p_ninos integer default 0, p_asistentes jsonb default '[]',
  p_dieta text default null, p_mensaje text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.familias; e public.eventos; n integer; nombres jsonb;
begin
  if p_asiste is null then raise exception 'respuesta_invalida'; end if;
  select * into f from public.familias where token = p_token for update;
  if not found then raise exception 'invitacion_no_existe'; end if;
  select * into e from public.eventos where id = f.evento_id;
  if e.estado in ('cerrado','cancelado') or e.datos_borrados is not null then
    raise exception 'evento_cerrado'; end if;
  if not e.permitir_envio then raise exception 'invitacion_no_habilitada'; end if;
  if e.fecha_limite_rsvp is not null
     and (now() at time zone 'America/Bogota')::date > e.fecha_limite_rsvp then
    raise exception 'fecha_limite_vencida'; end if;
  if p_asiste then
    if coalesce(p_adultos, 0) < 0 or coalesce(p_ninos, 0) < 0 then raise exception 'cupos_invalidos'; end if;
    n := coalesce(p_adultos, 0) + coalesce(p_ninos, 0);
    if n < 1 or n > f.cupos then raise exception 'cupos_invalidos'; end if;
    -- solo nombres de texto, recortados, sin vacíos, máximo uno por persona confirmada
    select coalesce(jsonb_agg(left(trim(x), 60)), '[]') into nombres
      from (select x from jsonb_array_elements_text(
              case when jsonb_typeof(p_asistentes) = 'array' then p_asistentes else '[]' end) x
             where trim(x) <> '' limit n) s;
  else
    n := 0; nombres := '[]';
  end if;
  update public.familias
     set estado = case when p_asiste then 'si' else 'no' end,
         confirmados = n,
         adultos = case when p_asiste then coalesce(p_adultos, 0) else 0 end,
         ninos = case when p_asiste then coalesce(p_ninos, 0) else 0 end,
         asistentes = nombres,
         dieta = case when p_asiste then left(nullif(trim(p_dieta), ''), 200) end,
         mensaje = left(nullif(trim(p_mensaje), ''), 500),
         respondido = now()
   where id = f.id;
  return jsonb_build_object('ok', true, 'estado', case when p_asiste then 'si' else 'no' end,
                            'confirmados', n);
end $$;
revoke execute on function public.responder_invitacion(text, boolean, integer, integer, jsonb, text, text) from public;
grant execute on function public.responder_invitacion(text, boolean, integer, integer, jsonb, text, text) to anon, authenticated;

-- La clienta puede indicar el tipo y el saludo de cada familia.
create or replace function public.cliente_guardar_familia(p_sesion text, p_familia jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion); e public.eventos; maxi integer;
        total integer; fid uuid := nullif(p_familia->>'id', '')::uuid; r public.familias;
        nuevos integer := greatest(1, coalesce((p_familia->>'cupos')::int, 1));
begin
  select * into e from public.eventos where id = eid for update;
  if e.estado in ('cerrado','cancelado') then raise exception 'evento_cerrado'; end if;
  if e.paquete_id is null then raise exception 'sin_paquete'; end if;
  select max_invitados into maxi from public.paquetes where id = e.paquete_id;
  select coalesce(sum(cupos), 0) into total from public.familias
   where evento_id = eid and (fid is null or id <> fid);
  if maxi is not null and total + nuevos > maxi then raise exception 'supera_maximo_paquete'; end if;
  if fid is null then
    insert into public.familias(evento_id, nombre, celular, cupos, mesa, notas, tipo, saludo)
    values (eid, trim(p_familia->>'nombre'), nullif(p_familia->>'celular', ''), nuevos,
            p_familia->>'mesa', p_familia->>'notas', coalesce(p_familia->>'tipo', 'fam'),
            nullif(p_familia->>'saludo', ''))
    returning * into r;
  else
    update public.familias set
      nombre = coalesce(nullif(trim(p_familia->>'nombre'), ''), nombre),
      celular = nullif(p_familia->>'celular', ''), cupos = nuevos,
      mesa = p_familia->>'mesa', notas = p_familia->>'notas',
      tipo = coalesce(p_familia->>'tipo', tipo), saludo = nullif(p_familia->>'saludo', ''),
      confirmados = least(confirmados, nuevos)
    where id = fid and evento_id = eid
    returning * into r;
    if not found then raise exception 'familia_no_existe'; end if;
  end if;
  return to_jsonb(r) - 'evento_id';
end $$;
