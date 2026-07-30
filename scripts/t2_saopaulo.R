# T2 - Sao Paulo (3550308): teste de escala.
#
# Roda o MESMO codigo de T1, sem ramo especial. O que este teste mede:
#   - tamanho e bytes/predio do arquivo final
#   - pico de RAM (o join de 4.9M poligonos x ~4M pontos tem que ficar
#     inteiro dentro do DuckDB; o R nunca materializa feicao)
#   - se a curva do raio calibrada em Holambra vale em area densa
#   - divergencia entre peso_dom e peso_vol, unica cidade onde height existe
#     em 42% dos predios

source("R/01_build_muni.R")
source("R/02_validate.R")

CODE <- "3550308"

rss_mb <- function() {
  out <- tryCatch(system2("powershell", c("-NoProfile", "-Command",
    "(Get-Process -Id $PID).WorkingSet64"), stdout = TRUE), error = function(e) NA)
  round(as.numeric(gc()[2, 2]) , 1)  # MB usados pelo R (heap), o que importa aqui
}

t0 <- Sys.time()
src <- stage_muni(CODE)
message("staging: ", round(file.size(src) / 1024^2, 1), " MB em ",
        round(as.numeric(difftime(Sys.time(), t0, units = "min")), 1), " min")

message("R heap antes do build: ", rss_mb(), " MB")
r <- build_muni(CODE, radius_m = 30, same_setor = FALSE, buildings_src = src,
                memory_limit = "10GB")
message("R heap depois do build: ", rss_mb(), " MB")

v <- validate_muni(CODE, r$por_setor, r$tracts, r$stats)
report_muni(v)

cat("\n-- contrato de leitura --\n")
str(check_read_contract(r$stats$path))

# Divergencia entre as duas colunas de peso. So faz sentido aqui: height
# existe em 42% dos predios de SP contra 2.7% do pais.
suppressMessages(library(arrow)); suppressMessages(library(data.table))
tb <- as.data.table(arrow::read_parquet(r$stats$path,
        col_select = c("setor_id", "n_dom", "area_m2", "height", "num_floors")))
tb[, peso_dom := n_dom / sum(n_dom), by = setor_id]
tb[, vol := area_m2 * fifelse(!is.na(height), height,
                     fifelse(!is.na(num_floors), 3 * as.numeric(num_floors), 3))]
tb[, peso_vol := vol / sum(vol), by = setor_id]
tb[, dif := abs(peso_dom - peso_vol)]

cat("\n-- peso_dom vs peso_vol em SP --\n")
cat(sprintf("  predios com height: %.1f%%\n", 100 * mean(!is.na(tb$height))))
cat(sprintf("  diferenca absoluta media entre os pesos: %.5f\n", mean(tb$dif, na.rm = TRUE)))
cat(sprintf("  correlacao: %.4f\n",
            cor(tb$peso_dom, tb$peso_vol, use = "complete.obs")))
cat("  divergencia total por setor (0 = identicos, 1 = disjuntos):\n")
por_setor <- tb[, .(tvd = 0.5 * sum(abs(peso_dom - peso_vol), na.rm = TRUE)), by = setor_id]
print(summary(por_setor$tvd))

saveRDS(list(build = r, valid = v), file.path(DIR_TMP, paste0("t2_", CODE, ".rds")))
