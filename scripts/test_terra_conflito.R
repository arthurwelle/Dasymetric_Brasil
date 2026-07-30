# Teste de conflito de biblioteca, fora do pacote de proposito.
#
# O plan.txt original sinalizou o erro "unable to find an inherited method for
# function 'relate'", que aparece quando terra e sf disputam a assinatura de
# metodo. O pacote dasybr nao depende de terra nem em Suggests; este script
# verifica que carregar terra ANTES nao quebra o resultado.
#
#   Rscript scripts/test_terra_conflito.R

if (!requireNamespace("terra", quietly = TRUE)) {
  cat("terra nao instalado - nada a testar\n"); quit(save = "no")
}

library(terra)   # de proposito, antes do sf
suppressMessages(library(sf))
suppressMessages(library(arrow))

f <- "DATA/out/3519055.parquet"
stopifnot(file.exists(f))

tb <- arrow::read_parquet(f)
g <- sf::st_as_sfc(structure(tb$geometry, class = "WKB"), EWKB = FALSE)
x <- sf::st_sf(as.data.frame(tb[, setdiff(names(tb), "geometry")]),
               geometry = g, crs = 4326)

cat("classe:", paste(class(x), collapse = "/"), "\n")
stopifnot(inherits(x, "sf"), !inherits(x, "SpatVector"))

r <- tryCatch({
  sf::st_intersects(x[1:20, ], x[1:20, ])
  sf::st_within(x[1:20, ], x[1:20, ])
  "OK - nenhuma operacao espacial quebrou com terra carregado"
}, error = function(e) paste("FALHOU:", conditionMessage(e)))

cat(r, "\n")
if (startsWith(r, "FALHOU")) quit(save = "no", status = 1)
