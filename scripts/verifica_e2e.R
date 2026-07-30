# Verificacao end-to-end: o fluxo que o produto promete, com dado real.
#
# Baixa nada: le os parquet gerados localmente pelo caminho do pacote R
# (arrow + st_as_sfc, sem driver Parquet do GDAL), junta populacao real do
# censobr, redistribui e confere que a soma se conserva.
#
#   Rscript scripts/verifica_e2e.R

source("R/00_utils.R")
suppressMessages(pkgload::load_all("dasybr", quiet = TRUE))
suppressMessages(library(sf))
suppressMessages(library(arrow))
suppressMessages(library(data.table))

ler_local <- function(code) {
  f <- file.path(DIR_OUT, paste0(code, ".parquet"))
  tb <- arrow::read_parquet(f)
  g <- sf::st_as_sfc(structure(tb$geometry, class = "WKB"), EWKB = FALSE)
  x <- sf::st_sf(as.data.frame(tb[, setdiff(names(tb), "geometry")]),
                 geometry = g, crs = 4326)
  dasybr:::.add_weights(x, "both")
}

for (code in c("3519055", "3550308", "1500602")) {
  cat("\n================ ", code, " ================\n", sep = "")

  x <- ler_local(code)
  truth <- tracts_truth(code)
  pop <- data.frame(setor_id = truth$setor_id, pop_setor = truth$pop)
  pop <- pop[!is.na(pop$pop_setor), ]

  mapa <- dasy_allocate(x, pop, "pop_setor")

  setores_com_peso <- unique(x$setor_id[!is.na(x$peso_dom)])
  esperado <- sum(pop$pop_setor[pop$setor_id %in% setores_com_peso])
  obtido <- sum(mapa$pop_setor, na.rm = TRUE)

  cat(sprintf("  linhas (edificacao x setor) : %s\n", format(nrow(x), big.mark = ".")))
  cat(sprintf("  edificacoes no mapa         : %s\n", format(nrow(mapa), big.mark = ".")))
  cat(sprintf("  populacao dos setores com peso: %s\n", format(round(esperado), big.mark = ".")))
  cat(sprintf("  populacao redistribuida       : %s\n", format(round(obtido), big.mark = ".")))
  cat(sprintf("  erro relativo                 : %.2e\n", abs(obtido - esperado) / esperado))

  stopifnot(
    "a soma nao se conservou"      = abs(obtido - esperado) / esperado < 1e-9,
    "mapa tem edificacao repetida" = anyDuplicated(mapa$id) == 0L,
    "resultado nao e sf"           = inherits(mapa, "sf"),
    "resultado virou SpatVector"   = !inherits(mapa, "SpatVector"),
    "apareceu NaN"                 = !any(is.nan(mapa$pop_setor)))

  # A edificacao mais populosa e um bom teste de olho: em SP tem que ser uma
  # torre, e o valor tem que ser a soma dos setores que ela atravessa.
  top <- mapa[which.max(mapa$pop_setor), ]
  n_set <- sum(x$id == top$id)
  cat(sprintf("  edificacao mais populosa      : %.0f moradores, atravessa %d setor(es)\n",
              top$pop_setor, n_set))

  cat("  OK\n")
}

cat("\n== todas as verificacoes passaram ==\n")
