# T3 - Altamira-PA (1500602): modos de falha rurais.
#
# 159.000 km2, setores rurais enormes, cobertura Overture rala. Expoe o que
# Holambra e Sao Paulo nao expoem:
#   - setor com V0003 > 0 e nenhuma edificacao retida (perde populacao)
#   - taxa de orfaos alta, com V0003 como juiz
#   - bbox gigante

source("R/01_build_muni.R")
source("R/02_validate.R")

CODE <- "1500602"

src <- stage_muni(CODE)
message("staging: ", round(file.size(src) / 1024^2, 1), " MB")

r <- build_muni(CODE, radius_m = 30, same_setor = FALSE, buildings_src = src)
v <- validate_muni(CODE, r$por_setor, r$tracts, r$stats)
report_muni(v)

cat("\n-- contrato de leitura --\n")
str(check_read_contract(r$stats$path))

# O caso grave em detalhe: quantos domicilios oficiais ficam sem lugar.
d <- v$por_setor
graves <- d[d$caso == "GRAVE: domicilio sem predio", ]
cat("\n-- setores que perdem populacao --\n")
if (nrow(graves) == 0) {
  cat("  nenhum\n")
} else {
  cat(sprintf("  %d setores | %d domicilios sem onde alocar (%.2f%% do municipio)\n",
              nrow(graves), sum(graves$dom_particular),
              100 * sum(graves$dom_particular) / sum(d$dom_particular)))
  print(head(graves[order(-graves$dom_particular),
                    c("setor_id", "dom_particular", "pop", "n_predios")], 10),
        row.names = FALSE)
}

# Urbano vs rural: a hipotese e que a falha se concentra no rural.
tr <- r$tracts
d2 <- merge(d, sf::st_drop_geometry(tr)[, c("setor_id", "code_situacao")],
            by = "setor_id", all.x = TRUE)
d2$zona <- ifelse(d2$code_situacao %in% c(1, 2, 3), "urbano", "rural")
cat("\n-- cobertura por zona --\n")
agg <- aggregate(cbind(dom_particular, n_dom, n_predios) ~ zona, d2, sum)
agg$cobertura <- round(100 * agg$n_dom / agg$dom_particular, 2)
print(agg, row.names = FALSE)

saveRDS(list(build = r, valid = v), file.path(DIR_TMP, paste0("t3_", CODE, ".rds")))
