# Diagnostico T1: por que so 8.9% dos pontos CNEFE caem DENTRO de um poligono?
#
# Hipoteses:
#  H1 deslocamento sistematico entre CNEFE e Overture (erro de georreferencia)
#  H2 coordenada CNEFE aponta o lote/entrada, nao o telhado
#  H3 Overture nao tem as casas de Holambra (so estufas e galpoes)
#
# H1 aparece como um vetor medio nao-nulo e consistente.
# H2/H3 aparecem como vetor medio ~zero com dispersao grande.

source("R/00_utils.R")

CODE <- "3519055"
EPSG <- "EPSG:31983"

tr <- tracts_muni(CODE)
tracts_pq <- tracts_to_parquet(tr, file.path(DIR_TMP, paste0("tracts_", CODE, ".parquet")))
bb <- sf::st_bbox(tr)
csv <- cnefe_fetch(CODE)

con <- duck()
X <- function(s, ...) dbExecute(con, sprintf(s, ...))
Q <- function(s, ...) dbGetQuery(con, sprintf(s, ...))

X("CREATE TABLE s AS SELECT setor_id, s_xmin, s_ymin, s_xmax, s_ymax,
   ST_GeomFromWKB(wkb) AS geom FROM read_parquet('%s')", tracts_pq)

X("CREATE TABLE b AS
   WITH raw AS (
     SELECT id, geometry FROM read_parquet('%s')
     WHERE bbox.xmin <= %.8f AND bbox.xmax >= %.8f
       AND bbox.ymin <= %.8f AND bbox.ymax >= %.8f
   ), p AS (SELECT id, geometry, ST_PointOnSurface(geometry) pt FROM raw)
   SELECT p.id, p.geometry,
          ST_Transform(p.geometry,'EPSG:4326','%s', always_xy := true) AS gu,
          ST_X(p.pt) cx, ST_Y(p.pt) cy
   FROM p JOIN s ON ST_X(p.pt) BETWEEN s.s_xmin AND s.s_xmax
                AND ST_Y(p.pt) BETWEEN s.s_ymin AND s.s_ymax
                AND ST_Within(p.pt, s.geom)
   QUALIFY row_number() OVER (PARTITION BY p.id ORDER BY s.setor_id) = 1",
  OVERTURE_PATH, bb[["xmax"]], bb[["xmin"]], bb[["ymax"]], bb[["ymin"]], EPSG)
X("ALTER TABLE b ADD COLUMN uxmin DOUBLE"); X("ALTER TABLE b ADD COLUMN uymin DOUBLE")
X("ALTER TABLE b ADD COLUMN uxmax DOUBLE"); X("ALTER TABLE b ADD COLUMN uymax DOUBLE")
X("UPDATE b SET uxmin=ST_XMin(gu), uymin=ST_YMin(gu), uxmax=ST_XMax(gu), uymax=ST_YMax(gu)")

X("CREATE TABLE c AS
   SELECT row_number() OVER () rid, TRY_CAST(COD_ESPECIE AS INTEGER) especie,
          TRY_CAST(LONGITUDE AS DOUBLE) lon, TRY_CAST(LATITUDE AS DOUBLE) lat,
          ST_Point(TRY_CAST(LONGITUDE AS DOUBLE), TRY_CAST(LATITUDE AS DOUBLE)) pt,
          ST_Transform(ST_Point(TRY_CAST(LONGITUDE AS DOUBLE), TRY_CAST(LATITUDE AS DOUBLE)),
                       'EPSG:4326','%s', always_xy := true) ptu
   FROM read_csv('%s', delim=';', header=true, all_varchar=true, ignore_errors=true)
   WHERE TRY_CAST(LATITUDE AS DOUBLE) IS NOT NULL", EPSG, csv)
X("ALTER TABLE c ADD COLUMN ux DOUBLE"); X("ALTER TABLE c ADD COLUMN uy DOUBLE")
X("UPDATE c SET ux=ST_X(ptu), uy=ST_Y(ptu)")

cat("== quantos pontos caem dentro de algum poligono ==\n")
print(Q("SELECT count(DISTINCT c.rid) dentro, (SELECT count(*) FROM c) total
         FROM c JOIN b ON c.lon BETWEEN ST_XMin(b.geometry) AND ST_XMax(b.geometry)
                      AND c.lat BETWEEN ST_YMin(b.geometry) AND ST_YMax(b.geometry)
                      AND ST_Within(c.pt, b.geometry)"))

# Vetor ponto -> predio mais proximo, em metros. Raio generoso (60m) para nao
# truncar a distribuicao e mascarar um deslocamento grande.
X("CREATE TABLE nn AS
   SELECT rid, bid, d, dx, dy FROM (
     SELECT c.rid, b.id bid,
            ST_Distance(c.ptu, b.gu) d,
            (b.uxmin + b.uxmax)/2 - c.ux AS dx,
            (b.uymin + b.uymax)/2 - c.uy AS dy,
            row_number() OVER (PARTITION BY c.rid ORDER BY ST_Distance(c.ptu, b.gu)) rn
     FROM c JOIN b ON c.ux BETWEEN b.uxmin - 60 AND b.uxmax + 60
                  AND c.uy BETWEEN b.uymin - 60 AND b.uymax + 60
     WHERE ST_Distance(c.ptu, b.gu) <= 60
   ) WHERE rn = 1")

cat("\n== H1: existe deslocamento sistematico? (vetor medio em metros) ==\n")
print(Q("SELECT count(*) n,
                round(avg(dx),2) dx_medio, round(avg(dy),2) dy_medio,
                round(median(dx),2) dx_mediana, round(median(dy),2) dy_mediana,
                round(stddev(dx),2) dx_sd, round(stddev(dy),2) dy_sd
         FROM nn"))
cat("(dx/dy medio ~0 com sd grande => sem deslocamento sistematico, e ruido/lote)\n")

cat("\n== distribuicao da distancia ao predio mais proximo (m) ==\n")
print(Q("SELECT round(quantile_cont(d, 0.10),1) p10, round(quantile_cont(d, 0.25),1) p25,
                round(median(d),1) p50, round(quantile_cont(d, 0.75),1) p75,
                round(quantile_cont(d, 0.90),1) p90, round(max(d),1) mx,
                sum(CASE WHEN d = 0 THEN 1 ELSE 0 END) dist_zero
         FROM nn"))

cat("\n== cobertura acumulada por raio (so especie 1 = domicilio) ==\n")
print(Q("SELECT r AS raio_m,
                (SELECT count(*) FROM nn JOIN c USING (rid)
                 WHERE c.especie = 1 AND nn.d <= r) AS casados,
                (SELECT count(*) FROM c WHERE especie = 1) AS total_dom
         FROM (SELECT unnest([0, 2, 5, 10, 15, 20, 30, 45, 60]) r)"))

cat("\n== H3: tamanho dos predios que recebem domicilio vs os que nao ==\n")
print(Q("SELECT CASE WHEN nn.bid IS NULL THEN 'sem domicilio' ELSE 'com domicilio' END tipo,
                count(*) n, round(median(ST_Area(b.gu)),1) area_mediana_m2
         FROM b LEFT JOIN (SELECT DISTINCT bid FROM nn JOIN c USING (rid)
                           WHERE c.especie = 1 AND nn.d <= 15) nn ON nn.bid = b.id
         GROUP BY 1"))

dbDisconnect(con, shutdown = TRUE)
