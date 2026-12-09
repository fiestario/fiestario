-- Fiestario · esquema base
-- Tres accesos:
--   1. Andrea (administradora): Supabase Auth + tabla admins. Ve y edita todo.
--   2. Clienta (mamá, papá o quinceañera): enlace privado + PIN de 4 dígitos.
--      No usa Supabase Auth; entra por funciones que validan una sesión propia.
--   3. Invitado: enlace personal con token. Solo ve su invitación y responde.
-- Regla de oro: anon y authenticated no leen tablas privadas directamente;
-- todo lo de clientas e invitados pasa por funciones SECURITY DEFINER.

------------------------------------------------------------------ utilidades
create or replace function public.codigo_aleatorio(n int)
returns text language sql volatile set search_path = '' as $$
  -- alfabeto sin caracteres confusos (sin 0/O, 1/l/I)
  select string_agg(substr('abcdefghjkmnpqrstuvwxyz23456789',
         (get_byte(extensions.gen_random_bytes(1), 0) % 31) + 1, 1), '')
  from generate_series(1, least(greatest(n, 1), 32))
$$;

create or replace function public.tocar_actualizado()
returns trigger language plpgsql set search_path = '' as $$
begin new.actualizado := now(); return new; end $$;

------------------------------------------------------------------ administración
create table public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  nombre text,
  creado timestamptz not null default now()
);

create or replace function public.es_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admins where user_id = auth.uid())
$$;

------------------------------------------------------------------ ajustes del negocio
create table public.ajustes (
  clave text primary key,
  valor jsonb not null,
  publico boolean not null default false   -- true: se muestra en el catálogo
);

------------------------------------------------------------------ catálogo
create table public.paquetes (
  id uuid primary key default gen_random_uuid(),
  nombre text not null,
  descripcion text,
  precio integer not null check (precio >= 0),
  max_invitados integer,
  incluye jsonb not null default '[]',
  tipos_evento text[] not null default '{xv}',
  orden integer not null default 0,
  activo boolean not null default true,
  creado timestamptz not null default now()
);

create table public.adicionales (
  id uuid primary key default gen_random_uuid(),
  nombre text not null,
  descripcion text,
  precio integer not null check (precio >= 0),
  orden integer not null default 0,
  activo boolean not null default true
);

create table public.testimonios (
  id uuid primary key default gen_random_uuid(),
  autor text not null,
  texto text not null,
  tipo_evento text,
  publicado boolean not null default false,
  creado timestamptz not null default now()
);

------------------------------------------------------------------ clientas y eventos
create table public.clientes (
  id uuid primary key default gen_random_uuid(),
  nombre text not null,
  celular text,
  correo text,
  rol text not null default 'mama' check (rol in ('mama','papa','festejada','pareja','otro')),
  codigo_referido text unique default public.codigo_aleatorio(6),
  referido_por uuid references public.clientes(id),
  origen text,
  notas text,
  creado timestamptz not null default now(),
  actualizado timestamptz not null default now()
);
create index on public.clientes (referido_por);
create trigger clientes_actualizado before update on public.clientes
  for each row execute function public.tocar_actualizado();

create table public.eventos (
  id uuid primary key default gen_random_uuid(),
  cliente_id uuid not null references public.clientes(id) on delete restrict,
  tipo text not null default 'xv'
    check (tipo in ('xv','revelacion','boda','grado','bautizo','cumpleanos','otro')),
  festejado text not null,                 -- "Valentina", "Ana y Luis", "Bebé Gómez"
  fecha date,
  hora time,
  lugar text,
  direccion text,
  mapa_url text,
  fecha_limite_rsvp date,
  -- acceso de la clienta
  codigo text not null unique default public.codigo_aleatorio(8),
  pin_hash text,
  -- comercial
  paquete_id uuid references public.paquetes(id),
  precio integer not null default 0 check (precio >= 0),
  descuento integer not null default 0 check (descuento >= 0),
  adicionales jsonb not null default '[]',
  estado text not null default 'borrador'
    check (estado in ('borrador','en_revision','aprobado','enviado','cerrado','cancelado')),
  permitir_envio boolean not null default false,  -- Andrea habilita el envío tras el pago
  -- contenido de la invitación
  diseno jsonb not null default '{}',     -- estilo, colores, letra, adornos, portada
  contenido jsonb not null default '{}',  -- historia, mensaje, itinerario, vestimenta, regalos
  musica jsonb not null default '{}',
  foto_path text,                         -- ruta en el bucket "fotos"
  -- legal: autorización del tratamiento de datos (y de padres si la festejada es menor)
  autorizacion jsonb,                     -- {nombre, parentesco, documento, fecha, version}
  -- ciclo de vida
  creado timestamptz not null default now(),
  actualizado timestamptz not null default now(),
  cerrado timestamptz,
  datos_borrados timestamptz,
  constraint mapa_url_https check (mapa_url is null or mapa_url ~* '^https://[^\s<>"]+$'),
  constraint contenido_tamano check (pg_column_size(contenido) + pg_column_size(diseno) + pg_column_size(musica) < 200000)
);
create index on public.eventos (cliente_id);
create index on public.eventos (paquete_id);
create trigger eventos_actualizado before update on public.eventos
  for each row execute function public.tocar_actualizado();

create table public.familias (
  id uuid primary key default gen_random_uuid(),
  evento_id uuid not null references public.eventos(id) on delete cascade,
  nombre text not null,                   -- "Familia Pérez", "Tía Carmen"
  celular text,
  cupos integer not null default 1 check (cupos between 1 and 30),
  token text not null unique default public.codigo_aleatorio(10),
  mesa text,
  notas text,
  estado text not null default 'pendiente' check (estado in ('pendiente','si','no')),
  confirmados integer not null default 0 check (confirmados >= 0),
  mensaje text,
  enviado timestamptz,
  abierto timestamptz,
  respondido timestamptz,
  creado timestamptz not null default now(),
  constraint confirmados_max check (confirmados <= cupos)
);
create index on public.familias (evento_id);

create table public.pagos (
  id uuid primary key default gen_random_uuid(),
  evento_id uuid not null references public.eventos(id) on delete cascade,
  valor integer not null check (valor > 0),
  fecha date not null default ((now() at time zone 'America/Bogota')::date),
  metodo text not null default 'nequi' check (metodo in ('nequi','transferencia','efectivo','otro')),
  comprobante_path text,                  -- bucket privado "comprobantes"
  nota text,
  creado timestamptz not null default now()
);
create index on public.pagos (evento_id);

------------------------------------------------------------------ negocio
create table public.prospectos (
  id uuid primary key default gen_random_uuid(),
  nombre text not null check (length(nombre) between 2 and 120),
  celular text not null check (length(celular) between 7 and 20),
  tipo_evento text,
  fecha_evento date,
  invitados integer,
  estilo text,
  codigo_referido text,
  mensaje text check (length(mensaje) <= 1000),
  consentimiento boolean not null check (consentimiento),
  estado text not null default 'nuevo' check (estado in ('nuevo','contactado','cotizado','ganado','perdido')),
  creado timestamptz not null default now(),
  constraint tamanos check (length(coalesce(tipo_evento,'')||coalesce(estilo,'')||coalesce(codigo_referido,'')) <= 300)
);

create table public.costos (
  id uuid primary key default gen_random_uuid(),
  tipo text not null check (tipo in ('por_evento','fijo_mensual')),
  concepto text not null,
  valor integer not null check (valor >= 0),
  activo boolean not null default true
);

------------------------------------------------------------------ sesiones de clienta y control de PIN
create table public.sesiones_cliente (
  token text primary key,
  evento_id uuid not null references public.eventos(id) on delete cascade,
  creado timestamptz not null default now(),
  expira timestamptz not null default now() + interval '30 days'
);
create index on public.sesiones_cliente (evento_id);
create table public.intentos_pin (
  id bigint generated always as identity primary key,
  codigo text not null,
  ok boolean not null,
  creado timestamptz not null default now()
);
create index on public.intentos_pin (codigo, creado);

------------------------------------------------------------------ RLS
alter table public.admins            enable row level security;
alter table public.ajustes           enable row level security;
alter table public.paquetes          enable row level security;
alter table public.adicionales       enable row level security;
alter table public.testimonios       enable row level security;
alter table public.clientes          enable row level security;
alter table public.eventos           enable row level security;
alter table public.familias          enable row level security;
alter table public.pagos             enable row level security;
alter table public.prospectos        enable row level security;
alter table public.costos            enable row level security;
alter table public.sesiones_cliente  enable row level security;
alter table public.intentos_pin      enable row level security;

-- Andrea: acceso total a todo
do $$ declare t text; begin
  foreach t in array array['admins','ajustes','paquetes','adicionales','testimonios','clientes',
    'eventos','familias','pagos','prospectos','costos','sesiones_cliente','intentos_pin'] loop
    execute format('create policy admin_todo on public.%I for all to authenticated
                    using (public.es_admin()) with check (public.es_admin())', t);
  end loop; end $$;

-- Público (catálogo): solo lo activo / publicado / marcado como público
create policy publico_lee on public.paquetes    for select to anon, authenticated using (activo);
create policy publico_lee on public.adicionales for select to anon, authenticated using (activo);
create policy publico_lee on public.testimonios for select to anon, authenticated using (publicado);
create policy publico_lee on public.ajustes     for select to anon, authenticated using (publico);
-- Prospectos: cualquiera puede dejar sus datos (con consentimiento), nadie más los lee
create policy publico_crea on public.prospectos for insert to anon, authenticated
  with check (consentimiento and estado = 'nuevo');

------------------------------------------------------------------ INVITADO (token personal)
-- Devuelve la invitación sin datos de otros invitados ni datos comerciales.
create or replace function public.invitacion(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.familias; e public.eventos;
begin
  select * into f from public.familias where token = p_token;
  if not found then return null; end if;
  select * into e from public.eventos where id = f.evento_id;
  if e.estado in ('cancelado') or e.datos_borrados is not null or not e.permitir_envio then return null; end if;
  if f.abierto is null then
    update public.familias set abierto = now() where id = f.id;
  end if;
  return jsonb_build_object(
    'familia', jsonb_build_object('nombre', f.nombre, 'cupos', f.cupos, 'estado', f.estado,
               'confirmados', f.confirmados, 'mensaje', f.mensaje, 'mesa', f.mesa),
    'evento', jsonb_build_object('tipo', e.tipo, 'festejado', e.festejado, 'fecha', e.fecha,
               'hora', e.hora, 'lugar', e.lugar, 'direccion', e.direccion, 'mapa_url', e.mapa_url,
               'fecha_limite_rsvp', e.fecha_limite_rsvp, 'diseno', e.diseno,
               'contenido', e.contenido, 'musica', e.musica, 'foto_path', e.foto_path,
               'cerrado', e.estado = 'cerrado'));
end $$;

create or replace function public.responder_invitacion(p_token text, p_asiste boolean,
  p_confirmados integer, p_mensaje text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.familias; e public.eventos; n integer;
begin
  select * into f from public.familias where token = p_token for update;
  if not found then raise exception 'invitacion_no_existe'; end if;
  select * into e from public.eventos where id = f.evento_id;
  if p_asiste is null then raise exception 'respuesta_invalida'; end if;
  if e.estado in ('cerrado','cancelado') or e.datos_borrados is not null then
    raise exception 'evento_cerrado'; end if;
  if not e.permitir_envio then raise exception 'invitacion_no_habilitada'; end if;
  if e.fecha_limite_rsvp is not null
     and (now() at time zone 'America/Bogota')::date > e.fecha_limite_rsvp then
    raise exception 'fecha_limite_vencida'; end if;
  n := case when p_asiste then coalesce(p_confirmados, 0) else 0 end;
  if p_asiste and (n < 1 or n > f.cupos) then raise exception 'cupos_invalidos'; end if;
  update public.familias
     set estado = case when p_asiste then 'si' else 'no' end,
         confirmados = n,
         mensaje = left(nullif(trim(p_mensaje), ''), 500),
         respondido = now()
   where id = f.id;
  return jsonb_build_object('ok', true, 'estado', case when p_asiste then 'si' else 'no' end,
                            'confirmados', n);
end $$;

------------------------------------------------------------------ CLIENTA (enlace + PIN)
create or replace function public.cliente_entrar(p_codigo text, p_pin text)
returns text language plpgsql security definer set search_path = '' as $$
declare e public.eventos; fallos_15m integer; fallos_24h integer; tk text;
begin
  if coalesce(p_codigo, '') !~ '^[a-z2-9]{8}$' or coalesce(p_pin, '') !~ '^[0-9]{4}$' then
    return null;
  end if;
  -- serializa los intentos por código (evita saltarse el bloqueo con peticiones en paralelo)
  perform pg_advisory_xact_lock(hashtextextended('cliente_entrar:' || p_codigo, 0));
  select count(*) filter (where creado > now() - interval '15 minutes'), count(*)
    into fallos_15m, fallos_24h
    from public.intentos_pin
   where codigo = p_codigo and not ok and creado > now() - interval '24 hours';
  if fallos_15m >= 5 or fallos_24h >= 20 then raise exception 'demasiados_intentos'; end if;
  select * into e from public.eventos where codigo = p_codigo;
  if not found or e.pin_hash is null or e.datos_borrados is not null
     or e.pin_hash <> extensions.crypt(p_pin, e.pin_hash) then
    insert into public.intentos_pin(codigo, ok) values (p_codigo, false);
    return null;
  end if;
  insert into public.intentos_pin(codigo, ok) values (p_codigo, true);
  tk := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.sesiones_cliente(token, evento_id) values (tk, e.id);
  return tk;
end $$;

-- Uso interno: valida la sesión y devuelve el evento
create or replace function public._evento_de_sesion(p_sesion text)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare eid uuid;
begin
  select evento_id into eid from public.sesiones_cliente
   where token = p_sesion and expira > now();
  if eid is null then raise exception 'sesion_invalida'; end if;
  return eid;
end $$;
revoke all on function public._evento_de_sesion(text) from public, anon, authenticated;

-- Uso interno: falla si el evento ya está cerrado o cancelado
create or replace function public._exigir_abierto(p_evento uuid)
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if (select estado from public.eventos where id = p_evento) in ('cerrado','cancelado') then
    raise exception 'evento_cerrado'; end if;
end $$;
revoke all on function public._exigir_abierto(uuid) from public, anon, authenticated;

-- Vista previa para la clienta (antes del pago, sin tokens de invitados)
create or replace function public.cliente_vista_previa(p_sesion text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion); e public.eventos;
begin
  select * into e from public.eventos where id = eid;
  return jsonb_build_object(
    'familia', jsonb_build_object('nombre', 'Familia de ejemplo', 'cupos', 4, 'estado', 'pendiente',
               'confirmados', 0, 'mensaje', null, 'mesa', null),
    'evento', jsonb_build_object('tipo', e.tipo, 'festejado', e.festejado, 'fecha', e.fecha,
               'hora', e.hora, 'lugar', e.lugar, 'direccion', e.direccion, 'mapa_url', e.mapa_url,
               'fecha_limite_rsvp', e.fecha_limite_rsvp, 'diseno', e.diseno,
               'contenido', e.contenido, 'musica', e.musica, 'foto_path', e.foto_path,
               'cerrado', false),
    'vista_previa', true);
end $$;

create or replace function public.cliente_salir(p_sesion text)
returns void language sql security definer set search_path = '' as $$
  delete from public.sesiones_cliente where token = p_sesion
$$;

create or replace function public.cliente_evento(p_sesion text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion); r jsonb; pagado integer;
begin
  select coalesce(sum(valor), 0) into pagado from public.pagos where evento_id = eid;
  select jsonb_build_object(
    'evento', to_jsonb(e) - 'pin_hash' - 'cliente_id',
    'cliente', jsonb_build_object('nombre', c.nombre, 'rol', c.rol, 'codigo_referido', c.codigo_referido),
    'paquete', (select jsonb_build_object('nombre', p.nombre, 'max_invitados', p.max_invitados, 'incluye', p.incluye)
                  from public.paquetes p where p.id = e.paquete_id),
    'pagado', pagado,
    'familias', coalesce((select jsonb_agg(case when e.permitir_envio then to_jsonb(f) - 'evento_id'
                                                 else to_jsonb(f) - 'evento_id' - 'token' end order by f.creado)
                            from public.familias f where f.evento_id = eid), '[]'))
    into r
    from public.eventos e join public.clientes c on c.id = e.cliente_id
   where e.id = eid;
  return r;
end $$;

-- La clienta solo puede cambiar contenido y diseño, no precios ni estado comercial.
create or replace function public.cliente_guardar_evento(p_sesion text, p_cambios jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion); e public.eventos;
begin
  select * into e from public.eventos where id = eid;
  if e.estado not in ('borrador','en_revision') then raise exception 'evento_bloqueado'; end if;
  update public.eventos set
    festejado         = coalesce(nullif(trim(p_cambios->>'festejado'), ''), festejado),
    fecha             = case when p_cambios ? 'fecha' then (p_cambios->>'fecha')::date else fecha end,
    hora              = case when p_cambios ? 'hora' then (p_cambios->>'hora')::time else hora end,
    lugar             = case when p_cambios ? 'lugar' then p_cambios->>'lugar' else lugar end,
    direccion         = case when p_cambios ? 'direccion' then p_cambios->>'direccion' else direccion end,
    mapa_url          = case when p_cambios ? 'mapa_url' then p_cambios->>'mapa_url' else mapa_url end,
    fecha_limite_rsvp = case when p_cambios ? 'fecha_limite_rsvp' then (p_cambios->>'fecha_limite_rsvp')::date else fecha_limite_rsvp end,
    diseno            = case when p_cambios ? 'diseno' then p_cambios->'diseno' else diseno end,
    contenido         = case when p_cambios ? 'contenido' then p_cambios->'contenido' else contenido end,
    musica            = case when p_cambios ? 'musica' then p_cambios->'musica' else musica end,
    estado            = case when (p_cambios->>'enviar_a_revision')::boolean and estado = 'borrador'
                             then 'en_revision' else estado end
  where id = eid;
end $$;

create or replace function public.cliente_autorizar(p_sesion text, p_nombre text,
  p_parentesco text, p_documento text, p_version text)
returns void language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion);
begin
  perform public._exigir_abierto(eid);
  if length(trim(coalesce(p_nombre, ''))) < 3 then raise exception 'nombre_requerido'; end if;
  update public.eventos set autorizacion = jsonb_build_object(
    'nombre', trim(p_nombre), 'parentesco', p_parentesco, 'documento', p_documento,
    'version', p_version, 'fecha', now())
  where id = eid;
end $$;

-- Crear o editar una familia invitada. Respeta el máximo de invitados del paquete.
create or replace function public.cliente_guardar_familia(p_sesion text, p_familia jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion); e public.eventos; maxi integer;
        total integer; fid uuid := nullif(p_familia->>'id', '')::uuid; r public.familias;
        nuevos integer := greatest(1, coalesce((p_familia->>'cupos')::int, 1));
begin
  select * into e from public.eventos where id = eid for update;  -- serializa cambios de cupos
  if e.estado in ('cerrado','cancelado') then raise exception 'evento_cerrado'; end if;
  if e.paquete_id is null then raise exception 'sin_paquete'; end if;
  select max_invitados into maxi from public.paquetes where id = e.paquete_id;
  select coalesce(sum(cupos), 0) into total from public.familias
   where evento_id = eid and (fid is null or id <> fid);
  if maxi is not null and total + nuevos > maxi then raise exception 'supera_maximo_paquete'; end if;
  if fid is null then
    insert into public.familias(evento_id, nombre, celular, cupos, mesa, notas)
    values (eid, trim(p_familia->>'nombre'), p_familia->>'celular', nuevos,
            p_familia->>'mesa', p_familia->>'notas')
    returning * into r;
  else
    update public.familias set
      nombre = coalesce(nullif(trim(p_familia->>'nombre'), ''), nombre),
      celular = p_familia->>'celular', cupos = nuevos,
      mesa = p_familia->>'mesa', notas = p_familia->>'notas',
      confirmados = least(confirmados, nuevos)
    where id = fid and evento_id = eid
    returning * into r;
    if not found then raise exception 'familia_no_existe'; end if;
  end if;
  return to_jsonb(r) - 'evento_id';
end $$;

create or replace function public.cliente_borrar_familia(p_sesion text, p_familia uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion);
begin
  perform public._exigir_abierto(eid);
  delete from public.familias where id = p_familia and evento_id = eid;
end $$;

-- Marca la invitación como enviada (la clienta la manda desde su WhatsApp).
create or replace function public.cliente_marcar_enviada(p_sesion text, p_familia uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare eid uuid := public._evento_de_sesion(p_sesion); e public.eventos;
begin
  select * into e from public.eventos where id = eid;
  if e.estado in ('cerrado','cancelado') then raise exception 'evento_cerrado'; end if;
  if not e.permitir_envio then raise exception 'envio_no_habilitado'; end if;
  update public.familias set enviado = coalesce(enviado, now())
   where id = p_familia and evento_id = eid;
end $$;

------------------------------------------------------------------ ANDREA: PIN de la clienta
create or replace function public.admin_fijar_pin(p_evento uuid, p_pin text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.es_admin() then raise exception 'solo_admin'; end if;
  if p_pin !~ '^[0-9]{4}$' then raise exception 'pin_invalido'; end if;
  update public.eventos set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf'))
   where id = p_evento;
  delete from public.sesiones_cliente where evento_id = p_evento;  -- cierra sesiones viejas
  delete from public.intentos_pin where codigo = (select codigo from public.eventos where id = p_evento);
end $$;

-- Borrado de datos personales al cerrar el evento (Ley 1581): deja solo cifras.
create or replace function public.admin_borrar_datos_evento(p_evento uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare v_foto text;
begin
  if not public.es_admin() then raise exception 'solo_admin'; end if;
  select foto_path into v_foto from public.eventos where id = p_evento;
  update public.familias set nombre = 'Invitado', celular = null, notas = null, mensaje = null, mesa = null
   where evento_id = p_evento;
  -- la autorización se conserva como prueba (Decreto 1377 de 2013)
  update public.eventos set datos_borrados = now(), estado = 'cerrado', cerrado = coalesce(cerrado, now()),
         festejado = 'Evento cerrado', lugar = null, direccion = null, mapa_url = null,
         contenido = '{}', diseno = '{}', musica = '{}', foto_path = null
   where id = p_evento;
  delete from public.sesiones_cliente where evento_id = p_evento;
  return v_foto;  -- el panel de Andrea borra este archivo del almacenamiento
end $$;

------------------------------------------------------------------ permisos de funciones
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.invitacion(text) to anon, authenticated;
grant execute on function public.responder_invitacion(text, boolean, integer, text) to anon, authenticated;
grant execute on function public.cliente_entrar(text, text) to anon, authenticated;
grant execute on function public.cliente_salir(text) to anon, authenticated;
grant execute on function public.cliente_evento(text) to anon, authenticated;
grant execute on function public.cliente_guardar_evento(text, jsonb) to anon, authenticated;
grant execute on function public.cliente_autorizar(text, text, text, text, text) to anon, authenticated;
grant execute on function public.cliente_guardar_familia(text, jsonb) to anon, authenticated;
grant execute on function public.cliente_borrar_familia(text, uuid) to anon, authenticated;
grant execute on function public.cliente_marcar_enviada(text, uuid) to anon, authenticated;
grant execute on function public.cliente_vista_previa(text) to anon, authenticated;
grant execute on function public.es_admin() to authenticated;
grant execute on function public.admin_fijar_pin(uuid, text) to authenticated;
grant execute on function public.admin_borrar_datos_evento(uuid) to authenticated;
-- codigo_aleatorio se usa en DEFAULT de columnas: Andrea inserta como authenticated
grant execute on function public.codigo_aleatorio(int) to authenticated;
-- funciones creadas en migraciones futuras no quedan públicas por defecto
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;

------------------------------------------------------------------ almacenamiento
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('fotos', 'fotos', true, 5242880, array['image/jpeg','image/png','image/webp']),
  ('comprobantes', 'comprobantes', false, 5242880, array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;

create policy fotos_admin on storage.objects for all to authenticated
  using (bucket_id in ('fotos','comprobantes') and public.es_admin())
  with check (bucket_id in ('fotos','comprobantes') and public.es_admin());
