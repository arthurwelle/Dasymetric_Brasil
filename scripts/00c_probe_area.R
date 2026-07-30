# Passo 0, terceira incognita descoberta em voo: ST_Area_Spheroid do DuckDB
# interpreta as coordenadas como (lat, lon) e erra 26%. Testa os candidatos de
# correcao contra a verdade do sf.
#
# verdade: sf st_area (s2 geodesico) = 11412.4 m2 | sf UTM 23S = 11387.3 m2

suppressMessages(library(duckdb))

WKT <- paste0("POLYGON((-47.0510 -22.6310, -47.0500 -22.6310, ",
              "-47.0500 -22.6300, -47.0510 -22.6300, -47.0510 -22.6310))")

con <- dbConnect(duckdb())
for (x in c("INSTALL spatial", "LOAD spatial")) dbExecute(con, x)

g <- sprintf("ST_GeomFromText('%s')", WKT)

candidatos <- c(
  "ST_Area_Spheroid cru"            = sprintf("ST_Area_Spheroid(%s)", g),
  "ST_Area_Spheroid + Flip"         = sprintf("ST_Area_Spheroid(ST_FlipCoordinates(%s))", g),
  "ST_Area em UTM23S (always_xy)"   = sprintf(
    "ST_Area(ST_Transform(%s, 'EPSG:4326', 'EPSG:31983', always_xy := true))", g),
  "ST_Area em UTM23S (sem flag)"    = sprintf(
    "ST_Area(ST_Transform(%s, 'EPSG:4326', 'EPSG:31983'))", g)
)

for (nm in names(candidatos)) {
  r <- tryCatch(
    sprintf("%.1f m2", dbGetQuery(con, sprintf("SELECT %s v", candidatos[[nm]]))$v),
    error = function(e) paste("ERR:", substr(conditionMessage(e), 1, 70)))
  cat(sprintf("%-32s %s\n", nm, r))
}

cat("\nverdade sf s2 geodesico : 11412.4 m2\n")
cat("verdade sf UTM 23S      : 11387.3 m2\n")

dbDisconnect(con, shutdown = TRUE)
