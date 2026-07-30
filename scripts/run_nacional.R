# Run nacional: 5.570 municipios, 27 UFs.
#
# Script autocontido para rodar na maquina Linux (32GB RAM, >100GB livre).
# Nao depende de nada da sessao interativa. Retomavel: municipio ja processado
# com o release corrente do Overture e pulado.
#
#   Rscript scripts/run_nacional.R              # tudo
#   Rscript scripts/run_nacional.R 35 31        # so SP e MG
#   Rscript scripts/run_nacional.R --workers 6
#
# Estrutura por UF:
#   1 query no S3  -> staging da UF   (~150s de metadata scan + transfer)
#   loop dos municipios da UF em paralelo
#   apaga o staging da UF
#
# Pico de disco ~5-10GB (uma UF por vez). Saida final estimada em 5-7GB.

source("R/01_build_muni.R")
source("R/02_validate.R")

args <- commandArgs(trailingOnly = TRUE)

WORKERS <- {
  i <- which(args == "--workers")
  if (length(i)) as.integer(args[i + 1]) else max(1, parallel::detectCores() - 2)
}
args <- args[!grepl("^--", args)]
args <- args[!args %in% as.character(WORKERS)]
UFS <- if (length(args)) args else names(UF_SIGLA)

RADIUS <- 30
CATALOG <- file.path(DIR_OUT, "catalog.csv")
LOGF <- file.path(DIR_OUT, "run_nacional.log")

# Cada worker mantem uma conexao DuckDB viva, entao o limite de memoria e por
# worker e nao global. Divide 70% da RAM entre os workers, deixando folga para o
# R e o sistema. Sem isso, N workers com limite alto super-comprometem a maquina.
ram_gb <- function() {
  v <- tryCatch({
    if (.Platform$OS.type == "windows") {
      x <- system2("powershell", c("-NoProfile", "-Command",
        "(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory"), stdout = TRUE)
      as.numeric(x[1]) / 1024^3
    } else {
      as.numeric(system2("awk", c("/MemTotal/ {print $2}", "/proc/meminfo"),
                         stdout = TRUE)) / 1024^2
    }
  }, error = function(e) NA_real_)
  if (is.na(v) || v <= 0) 16 else v
}
RAM_GB <- ram_gb()
MEM_WORKER <- sprintf("%dGB", max(2L, as.integer(floor((RAM_GB * 0.7) / WORKERS))))

log_line <- function(...) {
  msg <- sprintf("[%s] %s", format(Sys.time(), "%H:%M:%S"), paste0(...))
  message(msg)
  cat(msg, "\n", file = LOGF, append = TRUE, sep = "")
}

#' Uma linha do catalogo por municipio, ja com as metricas de qualidade que
#' decidem se o dado e publicavel.
catalog_row <- function(s, resumo) {
  data.frame(
    code_muni = s$code_muni,
    overture_release = s$overture_release,
    radius_m = s$radius_m,
    bytes = s$bytes,
    n_rows = s$n_predios_retidos,
    n_setores = s$n_setores,
    n_predios_muni = s$n_predios_muni,
    dom_oficial = resumo$dom_oficial,
    dom_alocado = resumo$dom_alocado,
    cobertura = round(resumo$cobertura_global, 5),
    taxa_orfaos = round(s$taxa_orfaos, 5),
    taxa_orfaos_dom = round(s$taxa_orfaos_dom, 5),
    n_setores_sem_predio = resumo$setores_graves,
    n_setores_divergentes = resumo$setores_divergentes,
    segundos = round(s$segundos, 1),
    # Gate: municipio com cobertura baixa ou setor perdendo populacao nao e
    # publicado calado. Marca e segue.
    suspeito = resumo$setores_graves > 0 || resumo$cobertura_global < 0.85,
    stringsAsFactors = FALSE)
}

processa_muni <- function(code, tr_uf, src, radius = RADIUS) {
  tryCatch({
    # .WCON e a conexao viva do worker (ver worker_init). Reusa-la evita pagar
    # INSTALL/LOAD das extensoes 5.570 vezes; em Holambra, 1 s de 28 s e
    # processamento e o resto e setup deste tipo.
    con <- if (exists(".WCON", envir = globalenv())) get(".WCON", envir = globalenv()) else NULL
    r <- build_muni(code, radius_m = radius, same_setor = FALSE,
                    buildings_src = src, tracts = tr_uf, con = con,
                    limpar_cnefe = TRUE, verbose = FALSE)
    v <- validate_muni(code, r$por_setor, r$tracts, r$stats)
    catalog_row(r$stats, v$resumo)
  }, error = function(e) {
    log_line("ERRO ", code, ": ", conditionMessage(e))
    try(cnefe_limpar(code), silent = TRUE)
    data.frame(code_muni = code, overture_release = OVERTURE_RELEASE,
               radius_m = radius, bytes = NA, n_rows = NA, n_setores = NA,
               n_predios_muni = NA, dom_oficial = NA, dom_alocado = NA,
               cobertura = NA, taxa_orfaos = NA, taxa_orfaos_dom = NA,
               n_setores_sem_predio = NA, n_setores_divergentes = NA,
               segundos = NA, suspeito = TRUE, stringsAsFactors = FALSE)
  })
}

ja_feitos <- function() {
  if (!file.exists(CATALOG)) return(character(0))
  d <- utils::read.csv(CATALOG, colClasses = "character")
  d$code_muni[d$overture_release == OVERTURE_RELEASE & !is.na(d$bytes) & d$bytes != "NA"]
}

log_line("=== run nacional | Overture ", OVERTURE_RELEASE, " | ", WORKERS,
         " workers | UFs: ", paste(UFS, collapse = ","), " ===")

for (uf in UFS) {
  t_uf <- Sys.time()
  log_line("UF ", uf, " (", UF_SIGLA[[uf]], "): lendo setores")

  tr_uf <- tracts_uf(as.numeric(uf))
  munis <- sort(unique(substr(tr_uf$setor_id, 1, 7)))

  feitos <- ja_feitos()
  pendentes <- setdiff(munis, feitos)
  log_line("UF ", uf, ": ", length(munis), " municipios, ", length(pendentes),
           " pendentes")
  if (!length(pendentes)) next

  # Staging da UF inteira num arquivo so. O custo do S3 e overhead fixo de
  # metadata scan, entao 1 query por UF em vez de 1 por municipio.
  src <- file.path(DIR_STAGING, sprintf("uf_%s.parquet", uf))
  if (!file.exists(src)) {
    log_line("UF ", uf, ": staging do Overture")
    stage_bbox(sf::st_bbox(tr_uf), src)
  }
  log_line("UF ", uf, ": staging ", round(file.size(src) / 1024^3, 2), " GB")

  # O CNEFE e baixado pelo proprio worker, dentro de build_muni, e apagado logo
  # apos o municipio ser processado. Baixar a UF inteira de antemao acumularia
  # ate ~2 GB por UF sem necessidade, e o cadastro do pais tem ~11 GB.

  linhas <- if (WORKERS > 1 && length(pendentes) > 1) {
    cl <- parallel::makeCluster(WORKERS)
    on.exit(try(parallel::stopCluster(cl), silent = TRUE), add = TRUE)

    # Uma conexao DuckDB por worker, viva pela UF inteira. Todas as tabelas do
    # pipeline usam CREATE OR REPLACE, entao nao ha residuo entre municipios.
    parallel::clusterExport(cl, "MEM_WORKER", envir = environment())
    parallel::clusterEvalQ(cl, {
      source("R/01_build_muni.R"); source("R/02_validate.R")
      assign(".WCON", duck(memory_limit = MEM_WORKER), envir = globalenv())
      NULL
    })
    parallel::clusterExport(cl, c("tr_uf", "src", "RADIUS", "processa_muni",
                                  "catalog_row", "log_line", "LOGF"),
                            envir = environment())
    out <- parallel::parLapply(cl, pendentes, function(c) processa_muni(c, tr_uf, src))

    parallel::clusterEvalQ(cl, {
      try(DBI::dbDisconnect(get(".WCON", envir = globalenv()), shutdown = TRUE),
          silent = TRUE)
      NULL
    })
    parallel::stopCluster(cl)
    out
  } else {
    con1 <- duck(memory_limit = MEM_WORKER)
    assign(".WCON", con1, envir = globalenv())
    on.exit(try(dbDisconnect(con1, shutdown = TRUE), silent = TRUE), add = TRUE)
    o <- lapply(pendentes, function(c) processa_muni(c, tr_uf, src))
    try(dbDisconnect(con1, shutdown = TRUE), silent = TRUE)
    rm(".WCON", envir = globalenv())
    o
  }

  d <- do.call(rbind, linhas)
  utils::write.table(d, CATALOG, sep = ",", row.names = FALSE,
                     col.names = !file.exists(CATALOG), append = file.exists(CATALOG))

  unlink(src)   # libera disco antes da proxima UF
  log_line("UF ", uf, " concluida em ",
           round(as.numeric(difftime(Sys.time(), t_uf, units = "min")), 1), " min | ",
           sum(d$suspeito, na.rm = TRUE), " suspeitos de ", nrow(d))
}

# --- relatorio nacional ----------------------------------------------------
d <- utils::read.csv(CATALOG)
log_line("=== fim ===")
cat("\n== relatorio nacional ==\n")
cat(sprintf("municipios processados : %d\n", nrow(d)))
cat(sprintf("com erro               : %d\n", sum(is.na(d$bytes))))
cat(sprintf("suspeitos              : %d\n", sum(d$suspeito, na.rm = TRUE)))
cat(sprintf("  por setor sem predio : %d\n", sum(d$n_setores_sem_predio > 0, na.rm = TRUE)))
cat(sprintf("  por cobertura < 85%%  : %d\n", sum(d$cobertura < 0.85, na.rm = TRUE)))
cat(sprintf("linhas totais          : %s\n", format(sum(d$n_rows, na.rm = TRUE), big.mark = ".")))
cat(sprintf("bytes totais           : %.2f GB\n", sum(d$bytes, na.rm = TRUE) / 1024^3))
cat(sprintf("cobertura nacional     : %.2f%%\n",
            100 * sum(d$dom_alocado, na.rm = TRUE) / sum(d$dom_oficial, na.rm = TRUE)))
cat("\ndistribuicao da cobertura por municipio:\n")
print(summary(d$cobertura))
cat("\n20 piores municipios por cobertura:\n")
print(head(d[order(d$cobertura), c("code_muni", "cobertura", "n_setores_sem_predio",
                                   "dom_oficial", "dom_alocado")], 20))
