# Diagnostico T2: cobertura global de SP e 98.57%, mas 19.218 de 27.301 setores
# divergem mais de 5%, com super-alocacao de ate +821 domicilios num setor.
#
# O total alocado (4.920.890) e MENOR que o oficial (4.992.162), entao nao ha
# duplicacao de linha: o que ha e domicilio indo para o setor errado.
#
# Hipoteses:
#   H1 rid duplicado por row_number() OVER () em plano paralelo
#   H2 match_pip (irrestrito de proposito) leva ponto do setor A para predio
#      atribuido ao setor B, tipicamente condominio grande que atravessa divisa
#   H3 ST_PointOnSurface do predio cai num setor diferente do corpo do predio

source("R/00_utils.R")

CODE <- "3550308"
EPSG <- "EPSG:31983"
RADIUS <- 30

tr <- tracts_muni(CODE)
tracts_pq <- tracts_to_parquet(tr, file.path(DIR_TMP, paste0("tracts_", CODE, ".parquet")))
bb <- sf::st_bbox(tr)
csv <- cnefe_fetch(CODE)
src <- stage_muni(CODE)

con <- duck(memory_limit = "10GB")
X <- function(s, ...) dbExecute(con, sprintf(s, ...))
Q <- function(s, ...) dbGetQuery(con, sprintf(s, ...))

X("CREATE TABLE s AS SELECT setor_id, s_xmin, s_ymin, s_xmax, s_ymax,
   ST_GeomFromWKB(wkb) AS geom FROM read_parquet('%s')", tracts_pq)

X("CREATE TABLE b_raw AS SELECT id, geometry FROM read_parquet('%s')
   WHERE bxmin <= %.8f AND bxmax >= %.8f AND bymin <= %.8f AND bymax >= %.8f",
  src, bb[["xmax"]], bb[["xmin"]], bb[["ymax"]], bb[["ymin"]])

X("CREATE TABLE b AS
   WITH p AS (SELECT id, geometry, ST_PointOnSurface(geometry) pt FROM b_raw)
   SELECT p.id, p.geometry, p.pt, s.setor_id,
          ST_Transform(p.geometry,'EPSG:4326','%s', always_xy := true) gu
   FROM p JOIN s ON ST_Within(p.pt, s.geom)
   QUALIFY row_number() OVER (PARTITION BY p.id ORDER BY s.setor_id) = 1", EPSG)

X("CREATE TABLE cn AS
   SELECT row_number() OVER () rid, TRY_CAST(COD_ESPECIE AS INTEGER) especie,
          TRY_CAST(LONGITUDE AS DOUBLE) lon, TRY_CAST(LATITUDE AS DOUBLE) lat
   FROM read_csv('%s', delim=';', header=true, all_varchar=true, ignore_errors=true)
   WHERE TRY_CAST(LATITUDE AS DOUBLE) IS NOT NULL
     AND TRY_CAST(LONGITUDE AS DOUBLE) IS NOT NULL", csv)
X("CREATE TABLE cp AS SELECT rid, especie, lon, lat, ST_Point(lon,lat) pt FROM cn")
X("CREATE TABLE c AS
   SELECT cp.rid, cp.especie, cp.pt, s.setor_id setor_pt,
          ST_Transform(cp.pt,'EPSG:4326','%s', always_xy := true) ptu
   FROM cp LEFT JOIN s ON ST_Within(cp.pt, s.geom)
   QUALIFY row_number() OVER (PARTITION BY cp.rid ORDER BY s.setor_id) = 1", EPSG)

cat("== H1: rid e unico? ==\n")
print(Q("SELECT count(*) linhas, count(DISTINCT rid) rids_distintos FROM c"))

X("CREATE TABLE m_pip AS
   SELECT rid, bid FROM (
     SELECT c.rid, b.id bid, row_number() OVER (PARTITION BY c.rid ORDER BY b.id) rn
     FROM c JOIN b ON ST_Within(c.pt, b.geometry)
   ) WHERE rn = 1")

X("CREATE TABLE m_near AS
   SELECT rid, bid FROM (
     SELECT o.rid, b.id bid,
            row_number() OVER (PARTITION BY o.rid
                               ORDER BY ST_Distance(o.ptu, b.gu), b.id) rn
     FROM (SELECT c.* FROM c ANTI JOIN m_pip USING (rid)) o
     JOIN b ON ST_DWithin(o.ptu, b.gu, %f) AND o.setor_pt = b.setor_id
   ) WHERE rn = 1", RADIUS)

cat("\n== H2: quantos casamentos cruzam setor? ==\n")
print(Q("
  SELECT origem, count(*) n,
         sum(CASE WHEN c.setor_pt IS DISTINCT FROM b.setor_id THEN 1 ELSE 0 END) cruza,
         round(100.0*sum(CASE WHEN c.setor_pt IS DISTINCT FROM b.setor_id THEN 1 ELSE 0 END)
               /count(*), 2) pct
  FROM (SELECT rid, bid, 'pip' origem FROM m_pip
        UNION ALL SELECT rid, bid, 'near' FROM m_near) m
  JOIN c ON c.rid = m.rid
  JOIN b ON b.id = m.bid
  WHERE c.especie = 1
  GROUP BY origem"))

cat("\n== H3: predios que absorvem ponto de mais de um setor ==\n")
print(Q("
  WITH x AS (
    SELECT m.bid, b.setor_id setor_predio, c.setor_pt,
           count(*) n
    FROM (SELECT rid, bid FROM m_pip UNION ALL SELECT rid, bid FROM m_near) m
    JOIN c ON c.rid = m.rid
    JOIN b ON b.id = m.bid
    WHERE c.especie = 1
    GROUP BY 1,2,3
  )
  SELECT setores_tocados, count(*) predios, sum(dom) domicilios FROM (
    SELECT bid, count(DISTINCT setor_pt) setores_tocados, sum(n) dom FROM x GROUP BY bid
  ) GROUP BY 1 ORDER BY 1"))

cat("\n== o pior setor do relatorio, destrinchado ==\n")
print(Q("
  SELECT c.setor_pt AS setor_de_origem_do_ponto, count(*) domicilios
  FROM (SELECT rid, bid FROM m_pip UNION ALL SELECT rid, bid FROM m_near) m
  JOIN c ON c.rid = m.rid
  JOIN b ON b.id = m.bid
  WHERE b.setor_id = '355030816000270' AND c.especie = 1
  GROUP BY 1 ORDER BY 2 DESC LIMIT 10"))

dbDisconnect(con, shutdown = TRUE)
