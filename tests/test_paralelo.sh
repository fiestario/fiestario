#!/bin/bash
# Ataques en paralelo: fuerza bruta de PIN y exceso de cupos. Requiere run_db.sh antes.
P="psql -h ${PGHOST:-/tmp} -p ${PGPORT:-54322} -U ${PGUSER:-postgres} -d fiestario_test -qtA"
$P -c "update public.eventos set estado='borrador', permitir_envio=false where codigo='eventobb'; delete from public.intentos_pin; select public.codigo_aleatorio(1);" >/dev/null
# 40 PINes distintos al mismo tiempo contra eventobb (PIN real 5678 incluido)
for pin in $(seq 5650 5689); do
  $P -c "set role anon; select coalesce(public.cliente_entrar('eventobb', '$pin'),'null')" >/tmp/pin_$pin.out 2>&1 &
done; wait
eval_n=$($P -c "select count(*) from public.intentos_pin where codigo='eventobb'")
ok_n=$(grep -L -E "null|ERROR" /tmp/pin_*.out | wc -l)
if [ "$eval_n" -le 5 ] && [ "$ok_n" -eq 0 ]; then echo "OK 8 fuerza bruta en paralelo bloqueada ($eval_n evaluados)"; else echo "FALLA fuerza bruta: $eval_n evaluados, $ok_n entradas"; exit 1; fi
# cupos en paralelo: sesión válida del eventobb (desbloquea con nuevo PIN)
$P -c "set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false); select public.admin_fijar_pin('30000000-0000-0000-0000-000000000002','5678');" >/dev/null
S=$($P -c "set role anon; select public.cliente_entrar('eventobb','5678')" | tail -1)
$P -c "delete from public.familias where evento_id='30000000-0000-0000-0000-000000000002'" >/dev/null
for i in $(seq 1 10); do
  $P -c "set role anon; select public.cliente_guardar_familia('$S', '{\"nombre\":\"F$i\",\"cupos\":10}')" >/dev/null 2>&1 &
done; wait
tot=$($P -c "select coalesce(sum(cupos),0) from public.familias where evento_id='30000000-0000-0000-0000-000000000002'")
if [ "$tot" -le 10 ]; then echo "OK 9 máximo de invitados se respeta en paralelo ($tot cupos)"; else echo "FALLA cupos en paralelo: $tot"; exit 1; fi
