# Utilitarios compartilhados do pipeline dasimetrico.
#
# Constantes e helpers de I/O. Nenhuma logica de peso aqui.

OVERTURE_RELEASE <- "2026-06-17.0"
OVERTURE_PATH <- sprintf(
  "s3://overturemaps-us-west-2/release/%s/theme=buildings/type=building/*",
  OVERTURE_RELEASE)

CNEFE_BASE <- paste0(
  "https://ftp.ibge.gov.br/Cadastro_Nacional_de_Enderecos_para_Fins_Estatisticos/",
  "Censo_Demografico_2022/Arquivos_CNEFE/CSV/Municipio")

# Grade de quantizacao de coordenada, em graus. 1e-6 ~ 11cm.
# Medido no passo 0: 49.2 bytes/predio com ZSTD 19, zero geometria invalida,
# erro medio de area 0.30 m2.
PRECISION_GRID <- 0.000001
ZSTD_LEVEL <- 19

# CNEFE COD_ESPECIE -> bucket. Espécie 1 e 2 definem retencao (D12).
ESPECIE_DOM_PARTICULAR <- 1L
ESPECIE_DOM_COLETIVO <- 2L

DIR_TMP <- "DATA/tmp"
DIR_OUT <- "DATA/out"
DIR_CNEFE <- "DATA/cnefe"
DIR_STAGING <- "DATA/staging"

for (d in c(DIR_TMP, DIR_OUT, DIR_CNEFE, DIR_STAGING)) {
  dir.create(d, recursive = TRUE, showWarnings = FALSE)
}

UF_SIGLA <- c(
  "11" = "RO", "12" = "AC", "13" = "AM", "14" = "RR", "15" = "PA", "16" = "AP",
  "17" = "TO", "21" = "MA", "22" = "PI", "23" = "CE", "24" = "RN", "25" = "PB",
  "26" = "PE", "27" = "AL", "28" = "SE", "29" = "BA", "31" = "MG", "32" = "ES",
  "33" = "RJ", "35" = "SP", "41" = "PR", "42" = "SC", "43" = "RS", "50" = "MS",
  "51" = "MT", "52" = "GO", "53" = "DF")

#' Diretorio CNEFE de uma UF, no formato "35_SP"
cnefe_uf_dir <- function(code_muni) {
  uf <- substr(as.character(code_muni), 1, 2)
  sigla <- UF_SIGLA[[uf]]
  if (is.null(sigla)) stop("UF desconhecida para o municipio ", code_muni)
  sprintf("%s_%s", uf, sigla)
}

#' Resolve a URL do zip CNEFE de um municipio.
#'
#' O nome do arquivo inclui o nome do municipio em maiusculas sem acento
#' (3519055_HOLAMBRA.zip), que nao da para reconstruir com seguranca a partir
#' do codigo. Entao lista o diretorio da UF e casa pelo prefixo do codigo.
#' A listagem e cacheada por UF, porque o run nacional faz isso 5570 vezes.
cnefe_url <- function(code_muni) {
  code <- as.character(code_muni)
  ufdir <- cnefe_uf_dir(code)
  cache <- file.path(DIR_TMP, sprintf("cnefe_listing_%s.rds", ufdir))

  if (file.exists(cache)) {
    files <- readRDS(cache)
  } else {
    html <- paste(readLines(sprintf("%s/%s/", CNEFE_BASE, ufdir),
                            warn = FALSE, encoding = "latin1"),
                  collapse = "\n")
    files <- regmatches(html, gregexpr('href="[0-9]{7}_[^"]*\\.zip"', html))[[1]]
    files <- sub('^href="', "", sub('"$', "", files))
    if (length(files) == 0) stop("listagem CNEFE vazia para ", ufdir)
    saveRDS(files, cache)
  }

  hit <- files[startsWith(files, paste0(code, "_"))]
  if (length(hit) != 1) {
    stop("esperava 1 arquivo CNEFE para ", code, ", achei ", length(hit))
  }
  sprintf("%s/%s/%s", CNEFE_BASE, ufdir, hit)
}

#' Baixa e descompacta o CNEFE de um municipio, devolvendo o caminho do CSV.
#'
#' Usa libcurl: o certificado do FTP do IBGE nao e aceito pelo curl do Git Bash,
#' mas o R resolve sem workaround (verificado no passo 0).
cnefe_fetch <- function(code_muni, force = FALSE) {
  code <- as.character(code_muni)
  zipf <- file.path(DIR_CNEFE, paste0(code, ".zip"))
  csvdir <- file.path(DIR_CNEFE, code)

  if (force) unlink(c(zipf, csvdir), recursive = TRUE)

  if (!file.exists(zipf)) {
    url <- cnefe_url(code)
    message("CNEFE: baixando ", basename(url))
    download.file(url, zipf, mode = "wb", quiet = TRUE, method = "libcurl")
  }

  if (!dir.exists(csvdir)) {
    dir.create(csvdir, recursive = TRUE, showWarnings = FALSE)
    utils::unzip(zipf, exdir = csvdir)
  }

  csv <- list.files(csvdir, pattern = "\\.(csv|CSV)$", full.names = TRUE)
  if (length(csv) != 1) stop("esperava 1 CSV no zip de ", code, ", achei ", length(csv))
  normalizePath(csv, winslash = "/")
}

#' Apaga o CNEFE de um municipio depois de processado.
#'
#' O cadastro completo do pais ocupa ~11 GB. Nos testes o cache e desejavel,
#' para iterar sem rebaixar; no run nacional ele enche o disco.
cnefe_limpar <- function(code_muni) {
  code <- as.character(code_muni)
  unlink(file.path(DIR_CNEFE, paste0(code, ".zip")))
  unlink(file.path(DIR_CNEFE, code), recursive = TRUE)
  invisible(TRUE)
}

#' Setores censitarios 2022 de um municipio, como sf em EPSG:4326.
#'
#' Duas correcoes obrigatorias sobre o retorno do geobr:
#'  - code_tract vem como numeric; convertido para character sem notacao
#'    cientifica, porque e a chave de join do produto final
#'  - reprojetado de 4674 (SIRGAS 2000) para 4326, o CRS do Overture
tracts_muni <- function(code_muni) {
  .tracts_read(as.numeric(code_muni))
}

#' Setores de uma UF inteira. Usado pelo run nacional para nao bater no geobr
#' uma vez por municipio.
#' @param uf codigo de 2 digitos ("35") ou sigla ("SP")
tracts_uf <- function(uf) {
  .tracts_read(uf)
}

#' @keywords internal
.tracts_read <- function(code_tract) {
  suppressMessages(library(geobr))
  suppressMessages(library(sf))

  tr <- geobr::read_census_tract(code_tract = code_tract, year = 2022,
                                 simplified = FALSE, showProgress = FALSE)
  # geobr devolve code_tract como numeric; a chave do produto e texto de 15
  # digitos e precisa sobreviver sem notacao cientifica.
  tr$setor_id <- format(tr$code_tract, scientific = FALSE, trim = TRUE)
  stopifnot(all(nchar(tr$setor_id) == 15), !anyDuplicated(tr$setor_id))

  tr <- sf::st_transform(tr, 4326)
  tr[, c("setor_id", "code_situacao", "area_km2")]
}

#' Grava setores num parquet WKB para o DuckDB ler sem passar pelo GDAL.
tracts_to_parquet <- function(tr, path) {
  suppressMessages(library(arrow))
  suppressMessages(library(sf))

  bb <- t(vapply(sf::st_geometry(tr), sf::st_bbox, numeric(4)))
  df <- data.frame(
    setor_id = tr$setor_id,
    code_situacao = as.integer(tr$code_situacao),
    s_xmin = bb[, "xmin"], s_ymin = bb[, "ymin"],
    s_xmax = bb[, "xmax"], s_ymax = bb[, "ymax"],
    stringsAsFactors = FALSE)
  # st_as_binary devolve uma lista com classe WKB, que o arrow nao consegue
  # inferir. Tipo binario explicito resolve.
  wkb <- unclass(sf::st_as_binary(sf::st_geometry(tr), EWKB = FALSE))
  tbl <- arrow::arrow_table(
    setor_id = df$setor_id,
    code_situacao = df$code_situacao,
    s_xmin = df$s_xmin, s_ymin = df$s_ymin,
    s_xmax = df$s_xmax, s_ymax = df$s_ymax,
    wkb = arrow::Array$create(wkb, type = arrow::binary()))

  arrow::write_parquet(tbl, path)
  normalizePath(path, winslash = "/")
}

#' Conexao DuckDB com spatial + httpfs carregados.
duck <- function(memory_limit = "10GB", threads = NULL) {
  suppressMessages(library(duckdb))
  con <- dbConnect(duckdb())
  for (x in c("INSTALL spatial", "LOAD spatial", "INSTALL httpfs", "LOAD httpfs",
              "SET s3_region='us-west-2'")) dbExecute(con, x)
  dbExecute(con, sprintf("SET memory_limit='%s'", memory_limit))
  if (!is.null(threads)) dbExecute(con, sprintf("SET threads=%d", threads))
  dbExecute(con, sprintf("SET temp_directory='%s'", normalizePath(DIR_TMP, winslash = "/")))
  con
}

#' EPSG do fuso UTM SIRGAS 2000 que cobre uma longitude.
#'
#' Brasil vai do fuso 18 (31978) ao 25 (31985). Toda metrica do pipeline (area
#' de footprint e distancia do match) sai desta projecao, nunca de
#' ST_Area_Spheroid, que erra 26% por ler as coordenadas como (lat, lon).
utm_epsg <- function(lon) {
  zone <- floor((lon + 180) / 6) + 1
  if (zone < 18 || zone > 25) stop("fuso UTM fora do Brasil: ", zone)
  sprintf("EPSG:%d", 31960 + zone)
}

#' Baixa os predios do Overture de um bbox para um parquet local.
#'
#' Serve para dois casos: iterar num municipio sem repagar os ~150s de metadata
#' scan do S3, e o staging por UF do run nacional. Grava as colunas de bbox
#' explodidas (bxmin..bymax) porque o parquet local nao tem o struct bbox.
stage_bbox <- function(bbox, path, con = NULL, force = FALSE) {
  if (file.exists(path) && !force) return(normalizePath(path, winslash = "/"))
  own <- is.null(con)
  if (own) { con <- duck(); on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE) }

  dbExecute(con, sprintf("
    COPY (
      SELECT id, geometry, height, num_floors,
             bbox.xmin AS bxmin, bbox.ymin AS bymin,
             bbox.xmax AS bxmax, bbox.ymax AS bymax
      FROM read_parquet('%s')
      WHERE bbox.xmin <= %.8f AND bbox.xmax >= %.8f
        AND bbox.ymin <= %.8f AND bbox.ymax >= %.8f
    ) TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD)",
    OVERTURE_PATH, bbox[["xmax"]], bbox[["xmin"]], bbox[["ymax"]], bbox[["ymin"]],
    normalizePath(path, winslash = "/", mustWork = FALSE)))

  normalizePath(path, winslash = "/")
}

#' Staging de um municipio, cacheado em disco.
stage_muni <- function(code_muni, force = FALSE) {
  code <- as.character(code_muni)
  path <- file.path(DIR_STAGING, paste0("muni_", code, ".parquet"))
  if (file.exists(path) && !force) return(normalizePath(path, winslash = "/"))
  tr <- tracts_muni(code)
  stage_bbox(sf::st_bbox(tr), path, force = force)
}

#' Contagem oficial de domicilios por setor, do censobr. E o ground truth
#' contra o qual o pipeline e validado (V0003 particulares, V0004 coletivos).
tracts_truth <- function(code_muni) {
  suppressMessages(library(censobr))
  suppressMessages(library(dplyr))

  tr <- censobr::read_tracts(year = 2022, dataset = "Basico",
                             showProgress = FALSE, as_data_frame = FALSE)
  d <- tr |>
    dplyr::select(code_tract, V0001, V0002, V0003, V0004) |>
    dplyr::collect()
  d$setor_id <- as.character(d$code_tract)
  d <- d[substr(d$setor_id, 1, 7) == as.character(code_muni), ]
  data.frame(
    setor_id = d$setor_id,
    pop = suppressWarnings(as.numeric(d$V0001)),
    dom_total = suppressWarnings(as.numeric(d$V0002)),
    dom_particular = suppressWarnings(as.numeric(d$V0003)),
    dom_coletivo = suppressWarnings(as.numeric(d$V0004)),
    stringsAsFactors = FALSE)
}
