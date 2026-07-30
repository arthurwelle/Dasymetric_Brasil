# T1 - Holambra (3519055): teste de corretude.
#
# 32 setores, verificavel a mao. O que este teste prova:
#   - sum(n_dom) por setor bate com V0003 do censobr
#   - a retencao D12 corta as estufas
#   - o contrato de leitura do pacote R fecha (soma dos pesos = 1)
#
# Usa staging local para nao repagar os ~150s de metadata scan do S3 a cada
# iteracao. Rode com force=TRUE no stage_muni se trocar o release do Overture.

source("R/01_build_muni.R")
source("R/02_validate.R")

CODE <- "3519055"

src <- stage_muni(CODE)
message("staging: ", src, " (", round(file.size(src) / 1024^2, 2), " MB)")

r <- build_muni(CODE, radius_m = 30, same_setor = FALSE, buildings_src = src)
v <- validate_muni(CODE, r$por_setor, r$tracts, r$stats)
report_muni(v)

cat("\n-- contrato de leitura (arrow + sf, caminho do pacote R) --\n")
str(check_read_contract(r$stats$path))

saveRDS(list(build = r, valid = v), file.path(DIR_TMP, paste0("t1_", CODE, ".rds")))
