# Passo 0, quarta incognita: por que match_pip nao escala.
#
# O DuckDB tem um operador SPATIAL_JOIN nativo. A hipotese e que as quatro
# comparacoes BETWEEN de bbox que escrevi "para ajudar" impedem o otimizador
# de reconhece-lo, forcando IEJoin. Se for isso, a correcao e apagar codigo.
#
# Mede tambem qual predicado de proximidade o otimizador aceita (ST_DWithin
# contra ST_Distance <= r), que e o outro join do pipeline.

suppressMessages(library(duckdb))

con <- dbConnect(duckdb())
for (x in c("INSTALL spatial", "LOAD spatial")) dbExecute(con, x)

N <- 200000
dbExecute(con, sprintf("CREATE TABLE b AS
  SELECT i AS id,
         ST_MakeEnvelope(i*0.0001, (i%%977)*0.0001,
                         i*0.0001+0.00005, (i%%977)*0.0001+0.00005) g,
         ST_XMin(ST_MakeEnvelope(i*0.0001,(i%%977)*0.0001,i*0.0001+0.00005,(i%%977)*0.0001+0.00005)) bxmin,
         ST_YMin(ST_MakeEnvelope(i*0.0001,(i%%977)*0.0001,i*0.0001+0.00005,(i%%977)*0.0001+0.00005)) bymin,
         ST_XMax(ST_MakeEnvelope(i*0.0001,(i%%977)*0.0001,i*0.0001+0.00005,(i%%977)*0.0001+0.00005)) bxmax,
         ST_YMax(ST_MakeEnvelope(i*0.0001,(i%%977)*0.0001,i*0.0001+0.00005,(i%%977)*0.0001+0.00005)) bymax
  FROM range(1,%d) t(i)", N))
dbExecute(con, sprintf("CREATE TABLE c AS
  SELECT i AS rid, i*0.0001+0.00002 lon, (i%%977)*0.0001+0.00002 lat,
         ST_Point(i*0.0001+0.00002, (i%%977)*0.0001+0.00002) p
  FROM range(1,%d) t(i)", N))

operador <- function(sql) {
  p <- unlist(dbGetQuery(con, paste("EXPLAIN", sql)))
  ops <- grep("SPATIAL_JOIN|IE_JOIN|BLOCKWISE_NL|HASH_JOIN|NESTED_LOOP|PIECEWISE",
              p, value = TRUE)
  paste(unique(trimws(gsub("[│─┌┐└┘├┤]", "", ops))), collapse = " + ")
}

mede <- function(label, sql) {
  op <- operador(sql)
  t <- Sys.time()
  n <- dbGetQuery(con, sql)[[1]]
  dt <- as.numeric(difftime(Sys.time(), t, units = "secs"))
  cat(sprintf("%-42s %8.2fs  n=%-8d %s\n", label, dt, n, op))
}

cat("== match_pip: predicado puro vs com bbox manual ==\n")
mede("ST_Within puro",
     "SELECT count(*) FROM c JOIN b ON ST_Within(c.p, b.g)")
mede("ST_Within + 4 BETWEEN (codigo atual)",
     "SELECT count(*) FROM c JOIN b
        ON c.lon BETWEEN b.bxmin AND b.bxmax
       AND c.lat BETWEEN b.bymin AND b.bymax
       AND ST_Within(c.p, b.g)")
mede("ST_Intersects puro",
     "SELECT count(*) FROM c JOIN b ON ST_Intersects(c.p, b.g)")

cat("\n== match_near: qual predicado de proximidade o otimizador aceita ==\n")
mede("ST_DWithin(p, g, 0.0003)",
     "SELECT count(*) FROM c JOIN b ON ST_DWithin(c.p, b.g, 0.0003)")
mede("ST_Distance <= 0.0003",
     "SELECT count(*) FROM c JOIN b ON ST_Distance(c.p, b.g) <= 0.0003")

dbDisconnect(con, shutdown = TRUE)
