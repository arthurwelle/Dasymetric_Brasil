# Validacao do arquivo de um municipio contra o ground truth oficial.
#
# O criterio forte do plano: sum(n_dom) agregado por setor tem que igualar
# V0003 do censobr naquele setor. Isso testa bbox, point-in-polygon, match
# CNEFE e agregacao de uma vez so, contra um numero que nao veio de nos.

source("R/00_utils.R")

#' Compara o arquivo gerado com V0003/V0004 do censobr, setor a setor.
validate_muni <- function(code_muni, por_setor, tracts, stats) {
  code <- as.character(code_muni)
  truth <- tracts_truth(code)

  d <- merge(truth, por_setor, by = "setor_id", all = TRUE)
  d$n_dom[is.na(d$n_dom)] <- 0
  d$n_col[is.na(d$n_col)] <- 0
  d$n_predios[is.na(d$n_predios)] <- 0
  d$dom_particular[is.na(d$dom_particular)] <- 0
  d$dom_coletivo[is.na(d$dom_coletivo)] <- 0

  d$dif_dom <- d$n_dom - d$dom_particular
  d$cobertura <- ifelse(d$dom_particular > 0, d$n_dom / d$dom_particular, NA_real_)

  # Os dois casos degenerados sao diferentes e nao podem ser confundidos:
  # setor sem domicilio oficial e benigno; setor com domicilio e sem predio
  # significa populacao que nao tem onde ser alocada.
  d$caso <- ifelse(
    d$dom_particular == 0 & d$n_predios == 0, "sem domicilio oficial (benigno)",
    ifelse(d$dom_particular > 0 & d$n_predios == 0, "GRAVE: domicilio sem predio",
           ifelse(abs(d$dif_dom) == 0, "exato",
                  ifelse(abs(d$dif_dom) / pmax(d$dom_particular, 1) <= 0.05,
                         "dentro de 5%", "divergente"))))

  resumo <- list(
    setores_censobr = nrow(truth),
    setores_no_arquivo = sum(d$n_predios > 0),
    dom_oficial = sum(d$dom_particular),
    dom_alocado = sum(d$n_dom),
    col_oficial = sum(d$dom_coletivo),
    col_alocado = sum(d$n_col),
    cobertura_global = sum(d$n_dom) / max(sum(d$dom_particular), 1),
    setores_exatos = sum(d$caso == "exato"),
    setores_5pct = sum(d$caso == "dentro de 5%"),
    setores_divergentes = sum(d$caso == "divergente"),
    setores_graves = sum(d$caso == "GRAVE: domicilio sem predio"),
    setores_benignos = sum(d$caso == "sem domicilio oficial (benigno)"))

  list(por_setor = d, resumo = resumo, stats = stats)
}

#' Imprime o relatorio de qualidade de um municipio.
report_muni <- function(v) {
  s <- v$stats
  r <- v$resumo
  d <- v$por_setor

  cat("\n================ ", s$code_muni, " ================\n", sep = "")
  cat(sprintf("Overture %s | raio %gm (%s) | %s\n", s$overture_release, s$radius_m,
              if (isTRUE(s$same_setor)) "restrito ao mesmo setor" else "livre",
              s$epsg_utm))
  cat(sprintf("tempo %.1fs | arquivo %.2f MB | %d linhas / %d predios (%.1f bytes/linha)\n",
              s$segundos, s$bytes / 1024^2, s$n_linhas, s$n_predios_retidos,
              s$bytes / max(s$n_linhas, 1)))
  if (!is.null(s$setor_do_cnefe)) {
    tot <- s$setor_do_cnefe + s$setor_da_geometria + s$setor_ausente
    cat(sprintf("setor do ponto: %.1f%% do COD_SETOR do CNEFE, %.1f%% da geometria, %.1f%% sem setor\n",
                100 * s$setor_do_cnefe / tot, 100 * s$setor_da_geometria / tot,
                100 * s$setor_ausente / tot))
  }

  if (length(s$passos)) {
    cat("\n-- tempo por etapa (s) --\n")
    p <- unlist(s$passos)
    for (nm in names(sort(p, decreasing = TRUE))) {
      cat(sprintf("  %-20s %8.1f  %5.1f%%\n", nm, p[[nm]], 100 * p[[nm]] / sum(p)))
    }
  }

  cat("\n-- funil de predios --\n")
  cat(sprintf("  %8d no bbox\n", s$n_predios_bbox))
  cat(sprintf("  %8d dentro do municipio\n", s$n_predios_muni))
  cat(sprintf("  %8d retidos por D12 (%.1f%% do municipio) em %d linhas\n",
              s$n_predios_retidos,
              100 * s$n_predios_retidos / max(s$n_predios_muni, 1), s$n_linhas))

  cat("\n-- match CNEFE --\n")
  cat(sprintf("  %8d enderecos (%d dom. particulares, %.1f%% em NV_GEO_COORD=1)\n",
              s$n_cnefe, s$n_cnefe_dom, 100 * s$n_cnefe_nv1 / max(s$n_cnefe, 1)))
  cat(sprintf("  %8d casados por point-in-polygon\n", s$n_match_pip))
  cat(sprintf("  %8d casados por proximidade\n", s$n_match_near))
  cat(sprintf("  %8d orfaos (%.2f%%) | %d orfaos que sao domicilio (%.2f%%)\n",
              s$n_orfaos, 100 * s$taxa_orfaos, s$n_orfaos_dom, 100 * s$taxa_orfaos_dom))

  cat("\n-- contra o ground truth do censobr --\n")
  cat(sprintf("  domicilios particulares: oficial %d | alocado %d | cobertura %.2f%%\n",
              r$dom_oficial, r$dom_alocado, 100 * r$cobertura_global))
  cat(sprintf("  domicilios coletivos   : oficial %d | alocado %d\n",
              r$col_oficial, r$col_alocado))
  cat(sprintf("  setores: %d no censobr | %d com predio no arquivo\n",
              r$setores_censobr, r$setores_no_arquivo))
  cat(sprintf("    exatos              %4d\n", r$setores_exatos))
  cat(sprintf("    dentro de 5%%        %4d\n", r$setores_5pct))
  cat(sprintf("    divergentes         %4d\n", r$setores_divergentes))
  cat(sprintf("    GRAVES (dom s/ predio) %4d\n", r$setores_graves))
  cat(sprintf("    benignos (sem dom.) %4d\n", r$setores_benignos))

  piores <- d[order(-abs(d$dif_dom)), ]
  piores <- piores[piores$dom_particular > 0, ]
  if (nrow(piores) > 0) {
    cat("\n-- piores setores por diferenca absoluta --\n")
    print(head(piores[, c("setor_id", "dom_particular", "n_dom", "dif_dom",
                          "n_predios", "caso")], 8), row.names = FALSE)
  }
  invisible(v)
}

#' Le o arquivo publicado pelo mesmo caminho que o pacote R vai usar
#' (arrow + sf, sem driver Parquet do GDAL) e confere o contrato do peso.
check_read_contract <- function(path) {
  suppressMessages(library(arrow)); suppressMessages(library(sf))
  suppressMessages(library(data.table))

  tb <- arrow::read_parquet(path)
  g <- sf::st_as_sfc(structure(tb$geometry, class = "WKB"), EWKB = FALSE)
  x <- sf::st_sf(tb[, setdiff(names(tb), "geometry")], geometry = g, crs = 4326)

  dt <- as.data.table(sf::st_drop_geometry(x))
  dt[, peso_dom := {
    s <- sum(n_dom)
    if (s == 0) NA_real_ else n_dom / s
  }, by = setor_id]
  dt[, vol := area_m2 * fifelse(!is.na(height), height,
                        fifelse(!is.na(num_floors), 3 * as.numeric(num_floors), 3))]
  dt[, peso_vol := vol / sum(vol), by = setor_id]

  somas <- dt[!is.na(peso_dom), .(s = sum(peso_dom)), by = setor_id]
  somas_v <- dt[!is.na(peso_vol), .(s = sum(peso_vol)), by = setor_id]

  list(
    classe = paste(class(x), collapse = "/"),
    n = nrow(x),
    crs = sf::st_crs(x)$epsg,
    setores_com_peso_dom = nrow(somas),
    max_erro_soma_dom = if (nrow(somas)) max(abs(somas$s - 1)) else NA_real_,
    max_erro_soma_vol = if (nrow(somas_v)) max(abs(somas_v$s - 1)) else NA_real_,
    setores_peso_dom_NA = dt[, uniqueN(setor_id)] - nrow(somas),
    tem_NaN = any(is.nan(dt$peso_dom), na.rm = TRUE) || any(is.nan(dt$peso_vol), na.rm = TRUE))
}
