-- Pruebas de seguridad y flujo del esquema. Cada bloque lanza error si algo falla.
\set ON_ERROR_STOP on
set client_min_messages = notice;
set timezone = 'UTC';  -- igual que producción

-- Datos de ensayo (como superusuario = Andrea/servicio)
insert into auth.users(id, email) values
 ('00000000-0000-0000-0000-00000000000a', 'andrea@prueba.co'),
 ('00000000-0000-0000-0000-00000000000b', 'intruso@prueba.co');
insert into public.admins(user_id, nombre) values ('00000000-0000-0000-0000-00000000000a', 'Andrea');
insert into public.paquetes(id, nombre, precio, max_invitados) values
 ('10000000-0000-0000-0000-000000000001', 'Gestión', 280000, 10);
insert into public.clientes(id, nombre, celular) values
 ('20000000-0000-0000-0000-000000000001', 'Mamá Uno', '3001112233'),
 ('20000000-0000-0000-0000-000000000002', 'Mamá Dos', '3004445566');
insert into public.eventos(id, cliente_id, festejado, codigo, paquete_id, precio, fecha_limite_rsvp) values
 ('30000000-0000-0000-0000-000000000001', '20000000-0000-0000-0000-000000000001', 'Valentina', 'eventoaa', '10000000-0000-0000-0000-000000000001', 280000, current_date + 10),
 ('30000000-0000-0000-0000-000000000002', '20000000-0000-0000-0000-000000000002', 'Sofía', 'eventobb', '10000000-0000-0000-0000-000000000001', 280000, current_date - 1);
insert into public.familias(id, evento_id, nombre, cupos, token, celular) values
 ('40000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', 'Familia Pérez', 4, 'tokenperez', '3100000001'),
 ('40000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000002', 'Familia Ruiz', 2, 'tokenruizz', '3100000002');
insert into public.pagos(evento_id, valor) values ('30000000-0000-0000-0000-000000000001', 140000);

-- Andrea fija los PIN (como admin)
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select public.admin_fijar_pin('30000000-0000-0000-0000-000000000001', '1234');
select public.admin_fijar_pin('30000000-0000-0000-0000-000000000002', '5678');
do $$ begin
  if (select count(*) from public.eventos) <> 2 then raise exception 'FALLA admin no ve todos los eventos'; end if;
  if (select count(*) from public.pagos) <> 1 then raise exception 'FALLA admin no ve pagos'; end if;
  raise notice 'OK 1 admin ve todo y fija PIN';
end $$;

-- Un usuario autenticado que NO es admin no ve nada privado
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
do $$ begin
  if (select count(*) from public.eventos) <> 0 then raise exception 'FALLA intruso ve eventos'; end if;
  if (select count(*) from public.familias) <> 0 then raise exception 'FALLA intruso ve familias'; end if;
  if (select count(*) from public.clientes) <> 0 then raise exception 'FALLA intruso ve clientes'; end if;
  begin perform public.admin_fijar_pin('30000000-0000-0000-0000-000000000001', '0000');
        raise exception 'FALLA intruso cambia PIN';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  raise notice 'OK 2 usuario no admin no ve datos privados ni cambia PIN';
end $$;

-- Anónimo (cualquiera en internet)
reset role; set role anon;
select set_config('request.jwt.claim.sub', '', false);
do $$ begin
  if (select count(*) from public.eventos) <> 0 then raise exception 'FALLA anon ve eventos'; end if;
  if (select count(*) from public.familias) <> 0 then raise exception 'FALLA anon ve familias'; end if;
  if (select count(*) from public.pagos) <> 0 then raise exception 'FALLA anon ve pagos'; end if;
  if (select count(*) from public.prospectos) <> 0 then raise exception 'FALLA anon ve prospectos'; end if;
  if (select count(*) from public.sesiones_cliente) <> 0 then raise exception 'FALLA anon ve sesiones'; end if;
  if (select count(*) from public.paquetes) <> 1 then raise exception 'FALLA anon no ve catálogo'; end if;
  begin update public.eventos set precio = 1; exception when others then null; end;
  begin perform public._evento_de_sesion('x'); raise exception 'FALLA anon usa función interna';
  exception when insufficient_privilege then null; end;
  raise notice 'OK 3 anónimo solo ve catálogo';
end $$;
-- prospecto: puede crearse con consentimiento, no sin él
insert into public.prospectos(nombre, celular, consentimiento) values ('Mamá Nueva', '3009998877', true);
do $$ begin
  begin insert into public.prospectos(nombre, celular, consentimiento) values ('X', '3009998877', false);
        raise exception 'FALLA prospecto sin consentimiento';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  raise notice 'OK 4 prospecto requiere consentimiento';
end $$;

-- Antes del pago: la invitación no abre, la clienta no ve enlaces y no puede enviar
do $$ declare s text; j jsonb; begin
  if public.invitacion('tokenperez') is not null then raise exception 'FALLA invitación abre sin habilitar envío'; end if;
  begin perform public.responder_invitacion('tokenperez', true, p_adultos => 1); raise exception 'FALLA responde sin habilitar';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  s := public.cliente_entrar('eventoaa', '1234');
  j := public.cliente_evento(s);
  if j::text like '%tokenperez%' then raise exception 'FALLA clienta ve enlaces antes del pago'; end if;
  if (public.cliente_vista_previa(s))->'evento'->>'festejado' <> 'Valentina' then raise exception 'FALLA vista previa'; end if;
  begin perform public.cliente_marcar_enviada(s, '40000000-0000-0000-0000-000000000001'); raise exception 'FALLA envía sin habilitar';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  begin perform public.responder_invitacion('tokenperez', null, p_adultos => 1); raise exception 'FALLA acepta respuesta nula';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  raise notice 'OK 4b sin pago no hay invitación ni enlaces (sí vista previa)';
end $$;
reset role;
update public.eventos set permitir_envio = true;
set role anon;

-- Invitado
do $$ declare j jsonb; begin
  j := public.invitacion('tokenperez');
  if j->'evento'->>'festejado' <> 'Valentina' then raise exception 'FALLA invitado no ve su evento'; end if;
  if j::text like '%precio%' or j::text like '%pin_hash%' or j::text like '%Ruiz%' or j::text like '%3100000001%'
    then raise exception 'FALLA invitación expone datos privados: %', j; end if;
  if public.invitacion('tokenfalso') is not null then raise exception 'FALLA token falso abre invitación'; end if;
  perform public.responder_invitacion('tokenperez', true, p_adultos => 2, p_ninos => 1,
    p_asistentes => '["Carlos Pérez", "  ", "Ana Pérez", "Sobra 1", "Sobra 2"]', p_dieta => 'Vegetariano',
    p_mensaje => 'Allá estaremos');
  reset role;
  if (select asistentes from public.familias where token='tokenperez') <> '["Carlos Pérez","Ana Pérez","Sobra 1"]'::jsonb
    then raise exception 'FALLA nombres: %', (select asistentes from public.familias where token='tokenperez'); end if;
  if (select confirmados from public.familias where token='tokenperez') <> 3 then raise exception 'FALLA confirmados'; end if;
  set role anon;
  -- cambiar a "no" limpia los asistentes y la dieta
  perform public.responder_invitacion('tokenperez', false);
  reset role;
  if (select asistentes::text || coalesce(dieta,'') || confirmados from public.familias where token='tokenperez') <> '[]0'
    then raise exception 'FALLA el no no limpia'; end if;
  set role anon;
  perform public.responder_invitacion('tokenperez', true, p_adultos => 3, p_mensaje => 'Allá estaremos');
  begin perform public.responder_invitacion('tokenperez', true, p_adultos => 9); raise exception 'FALLA acepta más cupos';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  begin perform public.responder_invitacion('tokenruizz', true, p_adultos => 1); raise exception 'FALLA responde tras fecha límite';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  raise notice 'OK 5 invitado ve solo lo suyo, cupos y fecha límite se respetan';
end $$;

-- Clienta
do $$ declare s1 text; s2 text; j jsonb; i int; begin
  s1 := public.cliente_entrar('eventoaa', '1234');
  if s1 is null then raise exception 'FALLA PIN correcto no entra'; end if;
  if public.cliente_entrar('eventoaa', '9999') is not null then raise exception 'FALLA PIN malo entra'; end if;
  j := public.cliente_evento(s1);
  if j->'evento'->>'festejado' <> 'Valentina' then raise exception 'FALLA clienta no ve su evento'; end if;
  if j::text like '%Ruiz%' or j::text like '%Sofía%' or j::text like '%pin_hash%' then raise exception 'FALLA clienta ve datos ajenos'; end if;
  if (j->>'pagado')::int <> 140000 then raise exception 'FALLA saldo pagado'; end if;
  if (j->'familias'->0->>'confirmados')::int <> 3 then raise exception 'FALLA clienta no ve respuesta del invitado'; end if;
  -- no puede subirse el precio ni el estado comercial
  perform public.cliente_guardar_evento(s1, '{"festejado":"Valentina M.","lugar":"Salón Real","enviar_a_revision":true}');
  perform public.cliente_guardar_evento(s1, '{"precio":1,"estado":"aprobado","permitir_envio":true}');
  reset role;
  if (select precio from public.eventos where codigo='eventoaa') <> 280000 then raise exception 'FALLA clienta cambia precio'; end if;
  if (select estado from public.eventos where codigo='eventoaa') <> 'en_revision' then raise exception 'FALLA estado'; end if;
  set role anon;
  -- familias y máximo del paquete (10): ya hay 4
  perform public.cliente_guardar_familia(s1, '{"nombre":"Tía Carmen","cupos":5}');
  begin perform public.cliente_guardar_familia(s1, '{"nombre":"Primos","cupos":3}'); raise exception 'FALLA supera máximo';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  -- no puede tocar familias de otro evento
  perform public.cliente_borrar_familia(s1, '40000000-0000-0000-0000-000000000002');
  reset role;
  if not exists (select 1 from public.familias where id='40000000-0000-0000-0000-000000000002') then raise exception 'FALLA borra familia ajena'; end if;
  set role anon;
  begin perform public.cliente_guardar_familia(s1, '{"id":"40000000-0000-0000-0000-000000000002","nombre":"Hack","cupos":1}');
        raise exception 'FALLA edita familia ajena';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  -- ya habilitado: ve los enlaces y puede marcar como enviada
  if not (public.cliente_evento(s1))::text like '%tokenperez%' then raise exception 'FALLA no ve enlaces tras habilitar'; end if;
  perform public.cliente_marcar_enviada(s1, '40000000-0000-0000-0000-000000000001');
  -- contenido peligroso rechazado
  begin perform public.cliente_guardar_evento(s1, '{"mapa_url":"javascript:alert(1)"}'); raise exception 'FALLA acepta javascript en mapa';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  -- tras la aprobación de Andrea ya no puede editar
  reset role; update public.eventos set estado = 'aprobado' where codigo = 'eventoaa'; set role anon;
  begin perform public.cliente_guardar_evento(s1, '{"lugar":"Otro"}'); raise exception 'FALLA edita tras aprobación';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  -- sesión inválida
  begin perform public.cliente_evento('sesionfalsa'); raise exception 'FALLA sesión falsa';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  -- bloqueo por intentos: 5 fallos => bloqueado aunque luego ponga el PIN correcto
  for i in 1..5 loop perform public.cliente_entrar('eventobb', '0000'); end loop;
  begin perform public.cliente_entrar('eventobb', '5678'); raise exception 'FALLA no bloquea tras 5 intentos';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  perform public.cliente_salir(s1);
  begin perform public.cliente_evento(s1); raise exception 'FALLA sesión sigue tras salir';
  exception when others then if sqlerrm like 'FALLA%' then raise; end if; end;
  raise notice 'OK 6 clienta: solo su evento, sin tocar precios, máximo del paquete, bloqueo de PIN';
end $$;

-- Borrado de datos al cerrar (Ley 1581)
reset role; set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select public.admin_borrar_datos_evento('30000000-0000-0000-0000-000000000001');
do $$ begin
  if exists (select 1 from public.familias where evento_id='30000000-0000-0000-0000-000000000001' and (celular is not null or nombre <> 'Invitado'))
    then raise exception 'FALLA no borra datos personales'; end if;
  if (select festejado from public.eventos where id='30000000-0000-0000-0000-000000000001') <> 'Evento cerrado'
    then raise exception 'FALLA no borra nombre de la festejada'; end if;
  if (select confirmados from public.familias where id='40000000-0000-0000-0000-000000000001') <> 3
    then raise exception 'FALLA pierde las cifras'; end if;
  raise notice 'OK 7 borrado de datos conserva solo cifras';
end $$;
reset role;
