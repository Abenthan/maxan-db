# Backups de la base de datos

Los dumps son la foto real de la BD compartida y sirven de baseline para regenerar
`init/` con `tools/build_init.ps1`.

> `backups/*.sql` y `backups/*.dump` están en `.gitignore`: los dumps **no se versionan**
> (se regeneran y pueden contener datos reales).
> Este README sí se versiona.

## Convención de nombres

```
dump-maxan_erp-<YYYYMMDDHHMM>.sql        # pg_dump -Fc (custom, binario)
dump-maxan_erp-<YYYYMMDDHHMM>-plain.sql  # SQL plano con --column-inserts
```

- El sufijo `-plain` es SQL legible, restaurable en DBeaver. Se le quitan los
  meta-comandos `\restrict` / `\unrestrict` que agrega pg_dump 16 y que rompen DBeaver.
- El archivo sin sufijo es **binario** aunque la extensión sea `.sql` (convención heredada).

## Backups disponibles

| Archivo | Fecha | Formato | Origen |
|---|---|---|---|
| `dump-maxan_erp-202609010559.sql` | 2026-09-01 05:59 | `-Fc` | baseline histórico |
| `dump-maxan_erp-202611290708.sql` | 2026-11-29 07:08 | `-Fc` | producción (previo a notas crédito) |
| `dump-maxan_erp-202611290708-plain.sql` | 2026-11-29 07:08 | plano | producción (previo a notas crédito) |
| `dump-maxan_erp_dev-202611290713.sql` | 2026-11-29 07:13 | `-Fc` | desarrollo (previo a notas crédito) |
| `dump-maxan_erp_dev-202611290713-plain.sql` | 2026-11-29 07:13 | plano | desarrollo (previo a notas crédito) |
| `dump-maxan_erp-202611300648-pre-notas-credito.dump` | 2026-11-30 06:48 | `-Fc` | producción (pre-despliegue notas crédito) |

SHA-256 del backup del 2026-11-29:

```
CB1507F277AE2F1177A635726200D2A5B5FFEFDE11602634FBA407B4AF29E367  dump-maxan_erp-202611290708.sql
AFA22A7F880492AF6B7B706928D7D8A5D7AD7CE45A2254F2C3EBCA0947C2F8AC  dump-maxan_erp-202611290708-plain.sql
253EC6D4A212584ED03062BCF1E25BBCD2A60D1ECE45E6641AB57626681868B0  dump-maxan_erp_dev-202611290713.sql
818B13D1B7D72D07A300D5352F2BF741EA59B0BFADC9C28B0CADA49CB43A7F66  dump-maxan_erp_dev-202611290713-plain.sql
```

Backup pre-despliegue de notas crédito (2026-11-30 06:48):

```
A91E6B665B7120E8A8D01AEE6BE86318AAA6C60E48B20F232BD66C494A462416  dump-maxan_erp-202611300648-pre-notas-credito.dump
```

## Cómo generar un backup

En el servidor (o en local con el contenedor de la BD):

```bash
TS=$(date +%Y%m%d%H%M)

# Formato custom (-Fc)
docker exec maxan_db pg_dump -U maxan_user -d maxan_erp -Fc -f /tmp/$TS.dump
docker cp maxan_db:/tmp/$TS.dump ./dump-maxan_erp-$TS.sql

# SQL plano
docker exec maxan_db pg_dump -U maxan_user -d maxan_erp \
  --column-inserts --no-owner --no-privileges -f /tmp/$TS-plain.sql
docker cp maxan_db:/tmp/$TS-plain.sql ./dump-maxan_erp-$TS-plain.sql
```

Verificación mínima: que el `-Fc` empiece con `PGDMP` y que
`pg_restore --list` muestre las tablas esperadas.

## Cómo restaurar

### Formato custom (`-Fc`)

```bash
docker exec -i maxan_db pg_restore -U maxan_user -d maxan_erp \
  --clean --if-exists --no-owner < dump-maxan_erp-202611290708.sql
```

### SQL plano

```bash
docker exec -i maxan_db psql -U maxan_user -d maxan_erp -v ON_ERROR_STOP=1 \
  < dump-maxan_erp-202611290708-plain.sql
```

> **Importante:** un dump con `--column-inserts` inserta IDs explícitos y **no** avanza las
> secuencias. Después de restaurar hay que re-sincronizar **todas** las secuencias
> (`setval` contra `MAX(col)`), incluidas `facturacion.ventas_manual_seq` y las nuevas
> `notas_credito_*_id_seq`. Ver `AGENTS.md` del ERP, punto #73.
