# Calibracao do raio de match, para qualquer municipio.
#
#   Rscript scripts/calib_raio.R 3550308
#   Rscript scripts/calib_raio.R 3519055 --amostra 1
#
# O raio de 30m saiu de Holambra, municipio horizontal de 7 mil enderecos. Sao
# Paulo e vertical e tem 5,7 milhoes: densidade maior significa que o vizinho
# mais proximo e mais provavelmente o certo em raio pequeno, mas tambem que um
# raio grande pega o predio errado com mais facilidade. Tem que ser remedido.
#
# Duas politicas comparadas:
#   livre        casa com o predio mais proximo
#   mesmo setor  so com predio cujo setor GEOMETRICO bate com o do ponto
#
# Depois da ADR 0006 a restricao perdeu o motivo original (o setor viaja com o
# ponto, nao com o predio), entao aqui se mede se ela ainda paga o proprio custo.
#
# Usa amostra dos pontos por padrao: escolher raio nao precisa do censo inteiro,
# e o passo de vizinho mais proximo e 62% do tempo em SP.

source("R/00_utils.R")

args <- commandArgs(trailingOnly = TRUE)
CODE <- if (length(args)) args[1] else "3550308"
AMOSTRA <- {
  i <- which(args == "--amostra")
  if (length(i)) as.numeric(args[i + 1]) else 0.1
}
RAIOS <- c(0, 5, 10, 15, 20, 30, 50)
RMAX <- max(RAIOS)

tr <- tracts_muni(CODE)
tracts_pq <- tracts_to_parquet(tr, file.path(DIR_TMP, paste0("tracts_", CODE, ".parquet")))
bb <- sf::st_bbox(tr)
csv <- cnefe_fetch(CODE)
src <- stage_muni(CODE)
epsg <- utm_epsg(mean(c(bb[["xmin"]], bb[["xmax"]])))

message(CODE, ": ", nrow(tr), " setores, amostra de ", 100 * AMOSTRA, "% dos pontos")

con <- duck(memory_limit = "10GB")
X <- function(s, ...) dbExecute(con, sprintf(s, ...))
Q <- function(s, ...) dbGetQuery(con, sprintf(s, ...))

X("CREATE TABLE s AS SELECT setor_id, ST_GeomFromWKB(wkb) AS geom
   FROM read_parquet('%s')", tracts_pq)
X("CREATE TABLE valid AS SELECT DISTINCT setor_id FROM s")

X("CREATE TABLE b AS
   WITH p AS (SELECT id, geometry, ST_PointOnSurface(geometry) pt
              FROM read_parquet('%s')
              WHERE bxmin <= %.8f AND bxmax >= %.8f AND bymin <= %.8f AND bymax >= %.8f)
   SELECT p.id, p.geometry, s.setor_id,
          ST_Transform(p.geometry,'EPSG:4326','%s', always_xy := true) gu
   FROM p JOIN s ON ST_Within(p.pt, s.geom)
   QUALIFY row_number() OVER (PARTITION BY p.id ORDER BY s.setor_id) = 1",
  src, bb[["xmax"]], bb[["xmin"]], bb[["ymax"]], bb[["ymin"]], epsg)

X("CREATE TABLE cn AS
   SELECT row_number() OVER () rid, TRY_CAST(COD_ESPECIE AS INTEGER) especie,
          TRY_CAST(LONGITUDE AS DOUBLE) lon, TRY_CAST(LATITUDE AS DOUBLE) lat,
          regexp_replace(COD_SETOR, '[^0-9]+$', '') setor_cnefe
   FROM read_csv('%s', delim=';', header=true, all_varchar=true, ignore_errors=true)
   WHERE TRY_CAST(LATITUDE AS DOUBLE) IS NOT NULL
     AND TRY_CAST(COD_ESPECIE AS INTEGER) = 1", csv)

X("CREATE TABLE cp AS SELECT rid, especie, lon, lat, setor_cnefe,
   ST_Point(lon, lat) pt FROM cn USING SAMPLE %f%%", 100 * AMOSTRA)

X("CREATE TABLE cg AS
   SELECT cp.rid, cp.setor_cnefe, s.setor_id setor_geo, cp.pt,
          ST_Transform(cp.pt,'EPSG:4326','%s', always_xy := true) ptu
   FROM cp LEFT JOIN s ON ST_Within(cp.pt, s.geom)
   QUALIFY row_number() OVER (PARTITION BY cp.rid ORDER BY s.setor_id) = 1", epsg)

X("CREATE TABLE c AS
   SELECT cg.rid, cg.pt, cg.ptu, cg.setor_geo,
          COALESCE(v.setor_id, cg.setor_geo) setor_pt
   FROM cg LEFT JOIN valid v ON v.setor_id = cg.setor_cnefe")

n_dom <- Q("SELECT count(*) n FROM c")$n
message("domicilios na amostra: ", n_dom)

X("CREATE TABLE m_pip AS
   SELECT rid, bid FROM (
     SELECT c.rid, b.id bid, row_number() OVER (PARTITION BY c.rid ORDER BY b.id) rn
     FROM c JOIN b ON ST_Within(c.pt, b.geometry)) WHERE rn = 1")
n_pip <- Q("SELECT count(*) n FROM m_pip")$n

t0 <- Sys.time()
X("CREATE TABLE cand AS
   SELECT o.rid, b.id bid, b.setor_id setor_b, o.setor_geo,
          ST_Distance(o.ptu, b.gu) d
   FROM (SELECT c.* FROM c ANTI JOIN m_pip USING (rid)) o
   JOIN b ON ST_DWithin(o.ptu, b.gu, %f)", RMAX)
message("candidatos ate ", RMAX, "m: ", Q("SELECT count(*) n FROM cand")$n,
        " em ", round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1), "s")

res <- data.frame()
for (r in RAIOS) {
  for (pol in c("livre", "mesmo setor")) {
    filtro <- if (pol == "mesmo setor") "AND setor_geo = setor_b" else ""
    q <- Q("SELECT count(*) n FROM (
              SELECT rid, row_number() OVER (PARTITION BY rid ORDER BY d, bid) rn
              FROM cand WHERE d <= %f %s) WHERE rn = 1", r, filtro)
    casados <- n_pip + q$n
    res <- rbind(res, data.frame(
      raio_m = r, politica = pol, casados = casados,
      cobertura = round(100 * casados / n_dom, 2)))
  }
}

cat("\n== cobertura de domicilios,", CODE, "(amostra de", n_dom, "pontos) ==\n")
cat("   point-in-polygon sozinho ja casa", n_pip,
    sprintf("(%.2f%%)\n", 100 * n_pip / n_dom))
print(res[order(res$politica, res$raio_m), ], row.names = FALSE)

cat("\n== ganho marginal por faixa de raio (politica livre, a adotada) ==\n")
lv <- res[res$politica == "livre", ]
lv$ganho_pp <- c(NA, round(diff(lv$cobertura), 2))
print(lv[, c("raio_m", "cobertura", "ganho_pp")], row.names = FALSE)

# Grava para o relatorio. Acumula municipios no mesmo CSV, substituindo a
# entrada anterior do mesmo municipio para poder rodar de novo sem duplicar.
dir.create("OUTPUT", showWarnings = FALSE)
res$code_muni <- CODE
res$n_amostra <- n_dom
res$pip_sozinho <- n_pip
f <- "OUTPUT/calibracao_raio.csv"
if (file.exists(f)) {
  old <- data.table::fread(f, sep = ";", dec = ",")
  old <- old[old$code_muni != CODE, ]
  res <- rbind(old, res, fill = TRUE)
}
data.table::fwrite(res, f, sep = ";", dec = ",", bom = TRUE)
cat("\ngravado: ", f, " (", nrow(res), " linhas)\n", sep = "")

dbDisconnect(con, shutdown = TRUE)
