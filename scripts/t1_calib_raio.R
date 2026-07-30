# T1, calibracao do raio de match, contra V0003 do censobr.
#
# Compara duas politicas em varios raios:
#   livre       - casa com o predio mais proximo, qualquer setor
#   mesmo setor - casa so com predio do mesmo setor do ponto
#
# A politica "mesmo setor" importa porque os dois erros nao sao equivalentes:
# errar o predio dentro do setor so mexe na distribuicao interna, que e
# justamente o que estamos estimando. Errar o setor corrompe o join censitario,
# que e a promessa do produto.

source("R/00_utils.R")

CODE <- "3519055"
EPSG <- "EPSG:31983"
RAIOS <- c(0, 5, 10, 15, 20, 30, 50, 100)

tr <- tracts_muni(CODE)
tracts_pq <- tracts_to_parquet(tr, file.path(DIR_TMP, paste0("tracts_", CODE, ".parquet")))
bb <- sf::st_bbox(tr)
csv <- cnefe_fetch(CODE)
truth <- tracts_truth(CODE)
dom_oficial <- sum(truth$dom_particular)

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
   SELECT p.id, p.geometry, s.setor_id,
          ST_Transform(p.geometry,'EPSG:4326','%s', always_xy := true) AS gu
   FROM p JOIN s ON ST_X(p.pt) BETWEEN s.s_xmin AND s.s_xmax
                AND ST_Y(p.pt) BETWEEN s.s_ymin AND s.s_ymax
                AND ST_Within(p.pt, s.geom)
   QUALIFY row_number() OVER (PARTITION BY p.id ORDER BY s.setor_id) = 1",
  OVERTURE_PATH, bb[["xmax"]], bb[["xmin"]], bb[["ymax"]], bb[["ymin"]], EPSG)
X("ALTER TABLE b ADD COLUMN uxmin DOUBLE"); X("ALTER TABLE b ADD COLUMN uymin DOUBLE")
X("ALTER TABLE b ADD COLUMN uxmax DOUBLE"); X("ALTER TABLE b ADD COLUMN uymax DOUBLE")
X("UPDATE b SET uxmin=ST_XMin(gu), uymin=ST_YMin(gu), uxmax=ST_XMax(gu), uymax=ST_YMax(gu)")

# Pontos, com o setor do PROPRIO ponto (nao do predio) via PIP na malha.
X("CREATE TABLE c0 AS
   SELECT row_number() OVER () rid, TRY_CAST(COD_ESPECIE AS INTEGER) especie,
          TRY_CAST(LONGITUDE AS DOUBLE) lon, TRY_CAST(LATITUDE AS DOUBLE) lat,
          ST_Point(TRY_CAST(LONGITUDE AS DOUBLE), TRY_CAST(LATITUDE AS DOUBLE)) pt
   FROM read_csv('%s', delim=';', header=true, all_varchar=true, ignore_errors=true)
   WHERE TRY_CAST(LATITUDE AS DOUBLE) IS NOT NULL", csv)

X("CREATE TABLE c AS
   SELECT c0.rid, c0.especie, c0.lon, c0.lat, c0.pt, s.setor_id AS setor_pt,
          ST_Transform(c0.pt,'EPSG:4326','%s', always_xy := true) ptu
   FROM c0 LEFT JOIN s ON c0.lon BETWEEN s.s_xmin AND s.s_xmax
                      AND c0.lat BETWEEN s.s_ymin AND s.s_ymax
                      AND ST_Within(c0.pt, s.geom)
   QUALIFY row_number() OVER (PARTITION BY c0.rid ORDER BY s.setor_id) = 1", EPSG)
X("ALTER TABLE c ADD COLUMN ux DOUBLE"); X("ALTER TABLE c ADD COLUMN uy DOUBLE")
X("UPDATE c SET ux=ST_X(ptu), uy=ST_Y(ptu)")

cat("pontos sem setor na malha definitiva: ",
    Q("SELECT count(*) n FROM c WHERE setor_pt IS NULL")$n, "\n", sep = "")

# Candidatos ate o maior raio, calculado uma vez so.
RMAX <- max(RAIOS)
X("CREATE TABLE cand AS
   SELECT c.rid, c.especie, c.setor_pt, b.id bid, b.setor_id setor_b,
          ST_Distance(c.ptu, b.gu) d
   FROM c JOIN b ON c.ux BETWEEN b.uxmin - %f AND b.uxmax + %f
                AND c.uy BETWEEN b.uymin - %f AND b.uymax + %f
   WHERE ST_Distance(c.ptu, b.gu) <= %f", RMAX, RMAX, RMAX, RMAX, RMAX)

res <- data.frame()
for (r in RAIOS) {
  for (pol in c("livre", "mesmo setor")) {
    filtro <- if (pol == "mesmo setor") "AND setor_pt = setor_b" else ""
    q <- Q("
      WITH m AS (
        SELECT rid, bid, setor_pt, setor_b, especie, d,
               row_number() OVER (PARTITION BY rid ORDER BY d, bid) rn
        FROM cand WHERE d <= %f %s
      )
      SELECT
        sum(CASE WHEN especie = 1 THEN 1 ELSE 0 END) AS dom_casados,
        sum(CASE WHEN especie = 1 AND setor_pt <> setor_b THEN 1 ELSE 0 END) AS cruza_setor,
        count(DISTINCT bid) AS predios_usados
      FROM m WHERE rn = 1", r, filtro)
    res <- rbind(res, data.frame(
      raio_m = r, politica = pol,
      dom_casados = q$dom_casados,
      cobertura = round(100 * q$dom_casados / dom_oficial, 2),
      cruza_setor = q$cruza_setor,
      predios = q$predios_usados))
  }
}

cat("\n== cobertura de domicilios vs V0003 =", dom_oficial, "==\n")
print(res[order(res$politica, res$raio_m), ], row.names = FALSE)

dbDisconnect(con, shutdown = TRUE)
