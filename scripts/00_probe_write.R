# Passo 0 do plano: verificar as tres incognitas de escrita antes de construir
# o pipeline. Cada uma tem plano B; este script decide qual caminho seguir.
#
#   1. DuckDB COPY escreve metadado GeoParquet valido?
#   2. Existe quantizacao de coordenada no spatial?
#   3. COPY aceita nivel de compressao ZSTD?

suppressMessages(library(duckdb))

tmp <- "DATA/tmp"
dir.create(tmp, recursive = TRUE, showWarnings = FALSE)

con <- dbConnect(duckdb())
for (x in c("INSTALL spatial", "LOAD spatial")) dbExecute(con, x)

# Poligonos sinteticos com coordenadas de muitas casas decimais, para que a
# quantizacao (se existir) tenha efeito mensuravel no tamanho do arquivo.
dbExecute(con, "
  CREATE TABLE probe AS
  SELECT
    'poly_' || i                                            AS id,
    ST_GeomFromText(
      'POLYGON((' ||
      (-47.0531234567 + i * 0.0001) || ' ' || (-22.6331234567 + i * 0.0001) || ',' ||
      (-47.0530234567 + i * 0.0001) || ' ' || (-22.6331234567 + i * 0.0001) || ',' ||
      (-47.0530234567 + i * 0.0001) || ' ' || (-22.6330234567 + i * 0.0001) || ',' ||
      (-47.0531234567 + i * 0.0001) || ' ' || (-22.6330234567 + i * 0.0001) || ',' ||
      (-47.0531234567 + i * 0.0001) || ' ' || (-22.6331234567 + i * 0.0001) || '))'
    )                                                       AS geometry
  FROM range(1, 20001) t(i)
")

cat("== probe table ==\n")
print(dbGetQuery(con, "SELECT count(*) n FROM probe"))

report <- list()

# --- 1. COPY -> parquet, e o metadado 'geo' aparece no footer? --------------
f_plain <- file.path(tmp, "probe_plain.parquet")
report$copy_plain <- tryCatch({
  dbExecute(con, sprintf(
    "COPY probe TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD)", f_plain))
  "OK"
}, error = function(e) paste("ERR:", conditionMessage(e)))
cat("\n1a. COPY FORMAT PARQUET:", report$copy_plain, "\n")

# parquet_kv_metadata expoe o key-value do footer, que e onde vive o 'geo'
report$geo_meta <- tryCatch({
  kv <- dbGetQuery(con, sprintf(
    "SELECT decode(key) k, decode(value) v FROM parquet_kv_metadata('%s')", f_plain))
  if (nrow(kv) == 0) "NENHUM key-value no footer" else paste(kv$k, collapse = ", ")
}, error = function(e) paste("ERR:", conditionMessage(e)))
cat("1b. keys no footer:", report$geo_meta, "\n")

# GeoParquet exige tambem que a coluna seja BYTE_ARRAY (WKB) no schema fisico
report$schema <- tryCatch({
  sc <- dbGetQuery(con, sprintf(
    "SELECT name, type, converted_type FROM parquet_schema('%s')", f_plain))
  paste(apply(sc, 1, function(r) paste0(r[["name"]], ":", r[["type"]])), collapse = " | ")
}, error = function(e) paste("ERR:", conditionMessage(e)))
cat("1c. schema fisico:", report$schema, "\n")

# --- 2. quantizacao de coordenada ------------------------------------------
for (fn in c("ST_ReducePrecision(geometry, 0.000001)",
             "ST_QuantizeCoordinates(geometry, 6, 6, 0, 0)",
             "ST_SnapToGrid(geometry, 0.000001)",
             "ST_Simplify(geometry, 0.0)")) {
  nm <- sub("\\(.*", "", fn)
  r <- tryCatch({
    dbGetQuery(con, sprintf("SELECT %s g FROM probe LIMIT 1", fn))
    "DISPONIVEL"
  }, error = function(e) "ausente")
  report[[nm]] <- r
  cat("2. ", nm, ": ", r, "\n", sep = "")
}

# --- 3. nivel de compressao ZSTD ------------------------------------------
for (opt in c("COMPRESSION_LEVEL 19", "ZSTD_COMPRESSION_LEVEL 19")) {
  f <- file.path(tmp, paste0("probe_", gsub("[^A-Za-z]", "", opt), ".parquet"))
  r <- tryCatch({
    dbExecute(con, sprintf(
      "COPY probe TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD, %s)", f, opt))
    paste0("ACEITO (", file.size(f), " bytes)")
  }, error = function(e) "rejeitado")
  report[[opt]] <- r
  cat("3. ", opt, ": ", r, "\n", sep = "")
}

# --- comparativo de tamanho: default vs nivel alto vs quantizado -----------
cat("\n== tamanhos ==\n")
cat("ZSTD default      :", file.size(f_plain), "bytes\n")
for (f in list.files(tmp, pattern = "^probe_.*parquet$", full.names = TRUE)) {
  cat(sprintf("%-18s: %d bytes\n", basename(f), file.size(f)))
}

# --- leitura de volta pelo caminho que o pacote R vai usar -----------------
# arrow + st_as_sfc no WKB, sem depender de driver Parquet do GDAL
cat("\n== round-trip via arrow + sf (caminho do pacote R) ==\n")
report$roundtrip <- tryCatch({
  suppressMessages(library(arrow)); suppressMessages(library(sf))
  # COPY grava GEOMETRY nativo; para o arrow ler, exportamos WKB explicito
  f_wkb <- file.path(tmp, "probe_wkb.parquet")
  dbExecute(con, sprintf(
    "COPY (SELECT id, ST_AsWKB(geometry) AS geometry FROM probe)
     TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD)", f_wkb))
  tb <- arrow::read_parquet(f_wkb)
  g <- sf::st_as_sfc(structure(tb$geometry, class = "WKB"), EWKB = FALSE)
  x <- sf::st_sf(id = tb$id, geometry = g, crs = 4326)
  paste0("OK - ", nrow(x), " feicoes, classe ", paste(class(x), collapse = "/"),
         ", ", file.size(f_wkb), " bytes")
}, error = function(e) paste("ERR:", conditionMessage(e)))
cat(report$roundtrip, "\n")

dbDisconnect(con, shutdown = TRUE)
cat("\n== fim passo 0 ==\n")
