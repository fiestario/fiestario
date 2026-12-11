#!/bin/bash
# Crea una base limpia, aplica migraciones y corre las pruebas.
P="psql -h ${PGHOST:-/tmp} -p ${PGPORT:-54322} -U ${PGUSER:-postgres} -q"
$P -c "drop database if exists fiestario_test" -c "create database fiestario_test" >/dev/null 2>&1
for f in tests/supabase_stub.sql supabase/migrations/*.sql tests/test_seguridad.sql; do
  out=$($P -d fiestario_test -v ON_ERROR_STOP=1 -f "$f" 2>&1); rc=$?
  echo "$out" | grep -E "NOTICE:  OK|ERROR|FALLA" 
  if [ $rc -ne 0 ]; then echo "ERROR en $f"; echo "$out" | tail -5; exit 1; fi
done
echo "TODAS LAS PRUEBAS PASARON"
