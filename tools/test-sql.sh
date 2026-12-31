#!/usr/bin/env bash
# Prueba migraciones y políticas en un Postgres temporal (no toca Supabase). Uso: bash tools/test-sql.sh
set -euo pipefail
PGBIN=${PGBIN:-$(ls -d /usr/lib/postgresql/*/bin | tail -1)}; D=$(mktemp -d); PORT=${PGPORT_TEST:-54329}; ROOT=$(cd "$(dirname "$0")/.." && pwd)
chown postgres "$D" 2>/dev/null || true
run() { su postgres -c "$*"; }
# Copia legible por el usuario postgres: en un runner el repositorio está bajo un home al que ese usuario no entra.
mkdir -p "$D/work/tests" && cp -r "$ROOT/supabase" "$D/work/supabase" && cp -r "$ROOT/tests/contract" "$D/work/tests/contract" && { [ ! -d "$ROOT/pruebas-ti" ] || cp -r "$ROOT/pruebas-ti" "$D/work/pruebas-ti"; } && chmod -R a+rX "$D" "$D/work"
run "$PGBIN/initdb -D $D/data -A trust >/dev/null"
# Las pruebas fijan la fecha (28-10-2026): el servidor de prueba arranca con ese reloj (libfaketime) para que no dependan del día en que corren.
FT=$(ls /usr/lib/*/faketime/libfaketime.so.1 /usr/lib/faketime/libfaketime.so.1 2>/dev/null | head -1 || true); PRE=""
if [ -n "$FT" ]; then PRE="LD_PRELOAD=$FT FAKETIME='@2026-10-28 15:00:00' FAKETIME_DONT_RESET=1"; else echo "AVISO: sin libfaketime; las pruebas con fecha fija solo pasan el 28-10-2026 (apt install libfaketime)"; fi
run "$PRE $PGBIN/pg_ctl -D $D/data -o '-p $PORT -k $D' -l $D/log -w start >/dev/null"
trap 'run "$PGBIN/pg_ctl -D $D/data stop >/dev/null" || true; rm -rf "$D"' EXIT
P="psql -h $D -p $PORT -U postgres -v ON_ERROR_STOP=1 -q postgres"
for f in supabase/tests/00_shim_supabase.sql supabase/migrations/*.sql supabase/seed.sql supabase/tests/128_permisos.sql supabase/tests/05_dml_de_prueba.sql supabase/tests/10_politicas.sql supabase/tests/20_aprobar_propuesta.sql supabase/tests/30_decision_y_hito.sql supabase/tests/40_cambios_y_reapertura.sql supabase/tests/50_validacion.sql supabase/tests/60_contrato_compuertas.sql supabase/tests/70_snapshots.sql supabase/tests/80_escritura_api.sql supabase/tests/80_campos.sql supabase/tests/90_ciclo_de_vida.sql supabase/tests/95_contexto.sql supabase/tests/96_calculos.sql supabase/tests/97_plan_avance.sql supabase/tests/98_importar.sql supabase/tests/99_mantener.sql supabase/tests/100_hallazgos.sql supabase/tests/101_cielo.sql supabase/tests/102_capacidad.sql supabase/tests/103_auditoria.sql supabase/tests/104_guardar.sql supabase/tests/105_iniciativa.sql supabase/tests/106_compromiso.sql supabase/tests/107_comite.sql supabase/tests/108_avisos.sql supabase/tests/109_resumen.sql supabase/tests/110_personas.sql supabase/tests/111_mision.sql supabase/tests/112_pasos.sql supabase/tests/113_bitacora_sello.sql supabase/tests/114_cargar_lote.sql supabase/tests/115_actualizacion_semanal.sql supabase/tests/116_comentarios_pmo.sql supabase/tests/117_acceso_asignacion.sql supabase/tests/118_subfases.sql supabase/tests/119_consumo_docs.sql supabase/tests/120_paridad.sql supabase/tests/121_residuos_j1.sql supabase/tests/122_finalizado.sql supabase/tests/123_hoja_ruta.sql supabase/tests/124_arranque.sql supabase/tests/125_rendimiento.sql supabase/tests/126_identidad.sql supabase/tests/127_consulta_unica.sql supabase/tests/129_confidencialidad.sql supabase/tests/130_guardado.sql supabase/tests/131_lista_hitos.sql supabase/tests/132_lista_riesgos.sql supabase/tests/133_lista_tramites.sql supabase/tests/140_lista_bitacora.sql supabase/tests/141_lista_registros.sql supabase/tests/142_lista_ficha.sql supabase/tests/143_responsables.sql supabase/tests/144_iniciativas_de.sql supabase/tests/150_resumen.sql supabase/tests/151_lista_iniciativas.sql supabase/tests/152_lista_portafolio.sql supabase/tests/153_lista_tablero.sql supabase/tests/154_lista_cronograma.sql supabase/tests/155_lista_roadmap.sql supabase/tests/156_lista_calendario.sql supabase/tests/160_tenedores.sql supabase/tests/161_cielo_trabajo_acotados.sql supabase/tests/162_contadores.sql supabase/tests/163_inicio.sql supabase/tests/164_pantalla_resumen.sql supabase/tests/165_pantalla_hojaruta.sql supabase/tests/166_pantalla_capacidad.sql supabase/tests/167_pantalla_analisis.sql supabase/tests/168_lecturas_publicadas.sql supabase/tests/170_revision04.sql${SQL_EXTRA:+ $SQL_EXTRA}; do
  echo "== $f"
  set +e
  run "cd $D/work && $PGBIN/psql -h $D -p $PORT -U postgres -v ON_ERROR_STOP=1 -q -t -A postgres -f $f" > "$D/out.txt" 2>&1; rc=$?
  set -e
  sed 's/^psql:[^ ]* NOTICE:  //' "$D/out.txt" | grep -v '^$' | grep -v 'does not exist, skipping' || true
  [ "$rc" = 0 ] || { echo "ERROR en $f (código $rc)"; echo "::error title=SQL $f::$(grep -v NOTICE "$D/out.txt" | head -8 | tr '\n' ' ' | cut -c1-600)"; exit 1; }
done
