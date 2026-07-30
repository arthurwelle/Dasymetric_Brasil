# Funcao principal do pacote.
#
# Duas restricoes de dependencia, ambas com motivo medido:
#
#  1. O arquivo NAO e lido com sf::st_read(). O GDAL da maquina de referencia
#     (3.10.1) nao traz driver Parquet, e nao da para assumir que o GDAL do
#     usuario traga. A leitura e arrow::read_parquet() + sf::st_as_sfc() sobre
#     a coluna WKB, que nao passa pelo GDAL.
#
#  2. Zero dependencia de 'terra', nem em Suggests. Carregar terra junto com sf
#     produz conflito de assinatura de metodo (o classico
#     "unable to find an inherited method for function 'relate'") quando o
#     usuario faz suas proprias operacoes espaciais depois.

#' Diretorio de cache do pacote
#'
#' @param path caminho novo. Omitido, devolve o atual.
#' @export
dasy_cache_dir <- function(path = NULL) {
  if (!is.null(path)) {
    dir.create(path, recursive = TRUE, showWarnings = FALSE)
    options(dasybr.cache_dir = path)
  }
  d <- getOption("dasybr.cache_dir",
                 tools::R_user_dir("dasybr", which = "cache"))
  dir.create(d, recursive = TRUE, showWarnings = FALSE)
  d
}

#' Catalogo de municipios disponiveis
#'
#' Uma linha por municipio, com URL, tamanho e as metricas de qualidade que
#' determinam se o dado daquele municipio e confiavel.
#'
#' @export
list_dasymetric_munis <- function() {
  f <- system.file("extdata", "catalog.parquet", package = "dasybr")
  if (!nzchar(f)) stop("catalogo nao encontrado na instalacao do pacote")
  as.data.frame(arrow::read_parquet(f))
}

#' Edificacoes dasimetricas de um municipio
#'
#' @param code codigo IBGE de 7 digitos do municipio, como texto ou numero.
#' @param by unidade de retorno.
#'
#'   `"setor"` (default) devolve uma linha por (edificacao x setor), com as
#'   colunas de peso. E a unidade em que o arquivo e armazenado e a que voce
#'   precisa para redistribuir variavel censitaria — passe o resultado para
#'   [dasy_allocate()].
#'
#'   `"edificacao"` devolve uma linha por poligono, somando `n_dom` e
#'   `area_m2`, com a coluna extra `n_setores`. **Nao traz peso**: peso so
#'   existe relativo a um setor, e somar o peso de uma torre que pertence a
#'   quatro setores daria 4.0. Use este modo para perguntas sobre a edificacao
#'   em si ("quantos domicilios tem este predio"), nunca para redistribuir.
#'
#'   A distincao existe porque em predio vertical o IBGE reparte a torre em
#'   varios setores, e todas as unidades compartilham uma unica coordenada
#'   CNEFE. Um condominio de 857 domicilios pode pertencer a quatro setores ao
#'   mesmo tempo.
#' @param weight quais pesos calcular: `"dom"` (domicilios do CNEFE), `"vol"`
#'   (area x altura) ou `"both"`.
#' @param cache guardar o arquivo baixado para reuso.
#' @param quiet suprime as mensagens de qualidade.
#'
#' @return Um `sf` de poligonos em EPSG:4326, com as colunas de peso pedidas e
#'   um atributo `"dasy_meta"` com as metricas de qualidade do municipio.
#'
#'   O peso soma exatamente 1 dentro de cada setor censitario, porque o arquivo
#'   guarda numeradores inteiros e a normalizacao acontece aqui, na leitura.
#'   Setor sem nenhum domicilio casado devolve `peso_dom = NA`, nunca 0.
#'
#' @examples
#' \dontrun{
#' hol <- get_dasymetric_muni("3519055")
#'
#' # redistribuir populacao do setor para a edificacao
#' pop <- censobr::read_tracts(year = 2022, dataset = "Basico",
#'                             as_data_frame = TRUE)
#' pop <- data.frame(setor_id = as.character(pop$code_tract),
#'                   pop_setor = as.numeric(pop$V0001))
#'
#' mapa <- dasy_allocate(hol, pop, "pop_setor")
#'
#' # perguntas sobre a edificacao em si, sem redistribuir
#' predios <- get_dasymetric_muni("3519055", by = "edificacao")
#' sum(predios$n_setores > 1)   # quantas foram repartidas entre setores
#' }
#' @seealso [dasy_allocate()] para redistribuir uma variavel censitaria.
#' @export
get_dasymetric_muni <- function(code,
                                by = c("setor", "edificacao"),
                                weight = c("dom", "vol", "both"),
                                cache = TRUE,
                                quiet = FALSE) {
  by <- match.arg(by)
  weight <- match.arg(weight)
  code <- .check_code(code)

  cat_df <- list_dasymetric_munis()
  row <- cat_df[cat_df$code_muni == code, ]
  if (nrow(row) != 1) {
    stop("municipio ", code, " nao esta no catalogo. ",
         "Veja list_dasymetric_munis().")
  }

  path <- .fetch(row, cache = cache, quiet = quiet)

  tb <- arrow::read_parquet(path)
  geom <- sf::st_as_sfc(structure(tb$geometry, class = "WKB"), EWKB = FALSE)
  x <- sf::st_sf(as.data.frame(tb[, setdiff(names(tb), "geometry")]),
                 geometry = geom, crs = 4326)

  if (by == "setor") {
    x <- .add_weights(x, weight)
  } else {
    x <- .collapse_por_edificacao(x)
  }

  attr(x, "dasy_meta") <- as.list(row)
  if (!quiet) .warn_quality(row)
  x
}

#' Colapsa as linhas (edificacao x setor) numa linha por edificacao.
#'
#' As colunas de peso NAO sobrevivem a esta operacao, e isso e deliberado: peso
#' so existe relativo a um setor. Somar o peso de uma torre que pertence a
#' quatro setores daria 4.0, e multiplicar isso pela populacao de um setor so
#' esta errado. Para obter mapa por edificacao, use `dasy_allocate()`, que
#' multiplica antes de agregar.
#' @keywords internal
.collapse_por_edificacao <- function(x) {
  d <- data.table::as.data.table(sf::st_drop_geometry(x))
  d[, .row := .I]

  agg <- d[, list(n_dom = sum(n_dom), n_col = sum(n_col), n_nres = sum(n_nres),
                  area_m2 = sum(area_m2), height = height[1L],
                  num_floors = num_floors[1L], n_setores = .N,
                  .keep = .row[1L]), by = id]

  geom <- sf::st_geometry(x)[agg$.keep]
  agg[, .keep := NULL]
  sf::st_sf(as.data.frame(agg), geometry = geom, crs = sf::st_crs(x))
}

#' Redistribui variaveis do setor para a edificacao
#'
#' Faz o caminho completo numa chamada: junta a variavel pelo setor, multiplica
#' pelo peso e soma de volta por edificacao. E a forma correta de chegar a um
#' mapa por edificacao quando ha predio pertencendo a mais de um setor.
#'
#' @param x resultado de [get_dasymetric_muni()] com `by = "setor"`.
#' @param values `data.frame` com uma coluna `setor_id` e as variaveis a
#'   redistribuir.
#' @param cols nomes das colunas de `values` a redistribuir. Omitido, usa todas
#'   as numericas.
#' @param weight coluna de peso a usar: `"peso_dom"` (default) ou `"peso_vol"`.
#'
#' @return `sf` com uma linha por edificacao e as variaveis redistribuidas.
#'   A soma de cada variavel se conserva dentro do setor.
#'
#' @examples
#' \dontrun{
#' pop <- censobr::read_tracts(year = 2022, dataset = "Basico",
#'                             as_data_frame = TRUE)
#' pop <- data.frame(setor_id = as.character(pop$code_tract),
#'                   pop_setor = as.numeric(pop$V0001))
#'
#' x <- get_dasymetric_muni("3550308", by = "setor")
#' mapa <- dasy_allocate(x, pop, "pop_setor")
#' plot(mapa["pop_setor"])
#' }
#' @export
dasy_allocate <- function(x, values, cols = NULL, weight = "peso_dom") {
  stopifnot(inherits(x, "sf"), "setor_id" %in% names(x))
  if (!weight %in% names(x)) {
    stop("coluna de peso '", weight, "' ausente. ",
         "Chame get_dasymetric_muni() com weight = \"both\" ou o peso certo.")
  }
  if (!"setor_id" %in% names(values)) stop("`values` precisa de uma coluna setor_id")

  values <- as.data.frame(values)
  values$setor_id <- as.character(values$setor_id)
  if (is.null(cols)) {
    cols <- setdiff(names(values)[vapply(values, is.numeric, logical(1))], "setor_id")
  }
  if (!length(cols)) stop("nenhuma coluna numerica para redistribuir")

  d <- data.table::as.data.table(sf::st_drop_geometry(x))
  d[, .row := .I]
  d <- merge(d, data.table::as.data.table(values[, c("setor_id", cols)]),
             by = "setor_id", all.x = TRUE, sort = FALSE)

  w <- d[[weight]]
  for (cl in cols) data.table::set(d, j = cl, value = d[[cl]] * w)

  agg <- d[, c(lapply(.SD, sum, na.rm = TRUE), list(.keep = .row[1L])),
           by = id, .SDcols = cols]

  geom <- sf::st_geometry(x)[agg$.keep]
  agg[, .keep := NULL]
  sf::st_sf(as.data.frame(agg), geometry = geom, crs = sf::st_crs(x))
}

#' @keywords internal
.check_code <- function(code) {
  code <- as.character(code)
  if (length(code) != 1L || is.na(code) || !grepl("^[0-9]{7}$", code)) {
    stop("`code` tem que ser um codigo IBGE de 7 digitos, recebi: ",
         paste(code, collapse = ", "))
  }
  code
}

#' @keywords internal
.fetch <- function(row, cache, quiet) {
  dest <- file.path(dasy_cache_dir(), paste0(row$code_muni, ".parquet"))

  if (cache && file.exists(dest) && file.size(dest) == row$bytes) {
    return(dest)
  }

  if (!quiet) {
    message("baixando ", row$name_muni, " (",
            format(round(row$bytes / 1024^2, 1), nsmall = 1), " MB)")
  }

  tmp <- paste0(dest, ".part")
  resp <- httr2::request(row$url_release)
  resp <- httr2::req_progress(resp)
  httr2::req_perform(resp, path = tmp)

  if (!is.na(row$sha256) && nzchar(row$sha256)) {
    got <- .sha256(tmp)
    if (!identical(got, row$sha256)) {
      unlink(tmp)
      stop("sha256 do arquivo baixado nao confere para ", row$code_muni)
    }
  }
  file.rename(tmp, dest)
  dest
}

#' @keywords internal
.sha256 <- function(path) {
  if (requireNamespace("openssl", quietly = TRUE)) {
    return(as.character(openssl::sha256(file(path, "rb"))))
  }
  NA_character_
}

#' @keywords internal
.add_weights <- function(x, weight) {
  d <- data.table::as.data.table(sf::st_drop_geometry(x))

  if (weight %in% c("dom", "both")) {
    # Setor sem nenhum domicilio casado devolve NA explicito. Zero silencioso
    # faria a redistribuicao parecer valida e sumir com a populacao.
    d[, peso_dom := {
      s <- sum(n_dom)
      if (s == 0L) NA_real_ else n_dom / s
    }, by = setor_id]
    x$peso_dom <- d$peso_dom
  }

  if (weight %in% c("vol", "both")) {
    # height existe em ~2.7% das edificacoes do Brasil. O fallback de 3m por
    # pavimento e uma suposicao, nao uma medida - por isso peso_vol e a coluna
    # secundaria e peso_dom a primaria.
    d[, vol := area_m2 * data.table::fifelse(
        !is.na(height), as.numeric(height),
        data.table::fifelse(!is.na(num_floors), 3 * as.numeric(num_floors), 3))]
    d[, peso_vol := {
      s <- sum(vol)
      if (s == 0) NA_real_ else vol / s
    }, by = setor_id]
    x$peso_vol <- d$peso_vol
  }

  x
}

#' @keywords internal
.warn_quality <- function(row) {
  if (!is.na(row$n_setores_sem_predio) && row$n_setores_sem_predio > 0) {
    warning(row$n_setores_sem_predio, " setor(es) deste municipio tem domicilio ",
            "no Censo e nenhuma edificacao no arquivo. A variavel censitaria ",
            "desses setores nao tem onde ser alocada e sera perdida na ",
            "redistribuicao.", call. = FALSE)
  }
  if (!is.na(row$taxa_orfaos_dom) && row$taxa_orfaos_dom > 0.10) {
    warning(sprintf(
      "%.1f%% dos domicilios do CNEFE nao casaram com nenhuma edificacao neste municipio. As proporcoes internas de cada setor sao menos confiaveis que o usual (cobertura %.1f%%).",
      100 * row$taxa_orfaos_dom, 100 * row$cobertura), call. = FALSE)
  }
}


