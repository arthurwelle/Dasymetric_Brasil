# Passo 0, continuacao: as duas alavancas de tamanho medidas em dado REAL do
# Overture (bbox de Holambra), nao em poligono sintetico.
#
# Decide: nivel de ZSTD, e se ST_ReducePrecision vale a pena.
# Roda uma vez o download do bbox, cacheia local, e varia so a escrita.

suppressMessages(library(duckdb))

tmp <- "DATA/tmp"
dir.create(tmp, recursive = TRUE, showWarnings = FALSE)
cache <- file.path(tmp, "holambra_raw.parquet")

OVERTURE <- "s3://overturemaps-us-west-2/release/2026-06-17.0/theme=buildings/type=building/*"
BBOX <- c(xmin = -47.25, xmax = -47.05, ymin = -22.70, ymax = -22.55)

con <- dbConnect(duckdb())
for (x in c("INSTALL spatial", "LOAD spatial", "INSTALL httpfs", "LOAD httpfs",
            "SET s3_region='us-west-2'")) dbExecute(con, x)

if (!file.exists(cache)) {
  cat("baixando bbox de Holambra do S3 (~150s)...\n")
  t0 <- Sys.time()
  dbExecute(con, sprintf("
    COPY (
      SELECT id, geometry, height, num_floors
      FROM read_parquet('%s')
      WHERE bbox.xmin BETWEEN %f AND %f AND bbox.ymin BETWEEN %f AND %f
    ) TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD)",
    OVERTURE, BBOX["xmin"], BBOX["xmax"], BBOX["ymin"], BBOX["ymax"], cache))
  cat("baixado em", round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1), "s\n")
} else {
  cat("usando cache local\n")
}

dbExecute(con, sprintf("CREATE TABLE b AS SELECT * FROM read_parquet('%s')", cache))
n <- dbGetQuery(con, "SELECT count(*) n FROM b")$n
cat("predios:", n, "\n\n")

# baseline de tamanho por predio, para projetar SP
res <- data.frame()
variant <- function(label, geom_expr, copy_opts) {
  f <- file.path(tmp, paste0("size_", gsub("[^A-Za-z0-9]", "", label), ".parquet"))
  ok <- tryCatch({
    dbExecute(con, sprintf(
      "COPY (SELECT id, %s AS geometry, height, num_floors FROM b)
       TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD%s)",
      geom_expr, f, copy_opts))
    TRUE
  }, error = function(e) { cat("ERR", label, ":", conditionMessage(e), "\n"); FALSE })
  if (!ok) return(NULL)
  sz <- file.size(f)
  data.frame(variante = label, bytes = sz, bytes_por_predio = round(sz / n, 1),
             proj_SP_MB = round(sz / n * 1500000 / 1024^2, 1))
}

# ST_ReducePrecision espera o tamanho da grade em unidades do CRS (graus).
# 1e-6 grau ~ 11cm no equador; 1e-5 ~ 1.1m.
res <- rbind(res,
  variant("precisao cheia, zstd default", "geometry", ""),
  variant("precisao cheia, zstd 19", "geometry", ", COMPRESSION_LEVEL 19"),
  variant("precisao cheia, zstd 1", "geometry", ", COMPRESSION_LEVEL 1"),
  variant("reduce 1e-6 (11cm), default", "ST_ReducePrecision(geometry, 0.000001)", ""),
  variant("reduce 1e-6 (11cm), zstd 19", "ST_ReducePrecision(geometry, 0.000001)", ", COMPRESSION_LEVEL 19"),
  variant("reduce 1e-5 (1.1m), default", "ST_ReducePrecision(geometry, 0.00001)", "")
)

cat("== tamanho por variante (projecao SP assume 1.5M linhas pos-D12) ==\n")
print(res, row.names = FALSE)

# ST_ReducePrecision preserva a validade da geometria? Colapso de vertice em
# predio pequeno poderia gerar poligono invalido ou area zero.
cat("\n== ST_ReducePrecision degrada geometria? ==\n")
print(dbGetQuery(con, "
  SELECT
    count(*)                                                   AS n,
    sum(CASE WHEN NOT ST_IsValid(g) THEN 1 ELSE 0 END)         AS invalidos,
    sum(CASE WHEN ST_Area_Spheroid(g) = 0 THEN 1 ELSE 0 END)   AS area_zero,
    round(avg(abs(ST_Area_Spheroid(g) - ST_Area_Spheroid(geometry))), 4) AS erro_area_m2_medio,
    round(max(abs(ST_Area_Spheroid(g) - ST_Area_Spheroid(geometry))), 2) AS erro_area_m2_max
  FROM (SELECT geometry, ST_ReducePrecision(geometry, 0.000001) g FROM b)
"))

dbDisconnect(con, shutdown = TRUE)
