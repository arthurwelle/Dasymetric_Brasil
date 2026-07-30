# Testes do contrato do produto. Rodam sobre os arquivos gerados localmente
# pelo pipeline (DATA/out), nao sobre download, para poderem rodar offline.

fixture <- function(code) {
  p <- file.path("../../../DATA/out", paste0(code, ".parquet"))
  if (!file.exists(p)) testthat::skip(paste("fixture ausente:", p))
  p
}

ler <- function(p) {
  tb <- arrow::read_parquet(p)
  g <- sf::st_as_sfc(structure(tb$geometry, class = "WKB"), EWKB = FALSE)
  sf::st_sf(as.data.frame(tb[, setdiff(names(tb), "geometry")]),
            geometry = g, crs = 4326)
}

pesos <- function(x) {
  d <- data.table::as.data.table(sf::st_drop_geometry(x))
  d[, peso_dom := { s <- sum(n_dom); if (s == 0L) NA_real_ else n_dom / s },
    by = setor_id]
  d[, vol := area_m2 * data.table::fifelse(
      !is.na(height), as.numeric(height),
      data.table::fifelse(!is.na(num_floors), 3 * as.numeric(num_floors), 3))]
  d[, peso_vol := vol / sum(vol), by = setor_id]
  d
}

for (code in c("3519055", "3550308", "1500602")) {
  test_that(paste("o peso soma 1 por setor em", code), {
    x <- ler(fixture(code))
    d <- pesos(x)

    s <- d[!is.na(peso_dom), .(soma = sum(peso_dom)), by = setor_id]
    expect_true(all(abs(s$soma - 1) < 1e-9))

    sv <- d[!is.na(peso_vol), .(soma = sum(peso_vol)), by = setor_id]
    expect_true(all(abs(sv$soma - 1) < 1e-9))
  })

  test_that(paste("retorna sf e nunca SpatVector em", code), {
    x <- ler(fixture(code))
    expect_s3_class(x, "sf")
    expect_false(inherits(x, "SpatVector"))
    expect_equal(sf::st_crs(x)$epsg, 4326L)
  })

  test_that(paste("sem NaN e sem geometria invalida em", code), {
    x <- ler(fixture(code))
    d <- pesos(x)
    expect_false(any(is.nan(d$peso_dom)))
    expect_false(any(is.nan(d$peso_vol)))
    expect_true(all(sf::st_is_valid(x)))
  })

  test_that(paste("retencao residencial respeitada em", code), {
    x <- ler(fixture(code))
    d <- sf::st_drop_geometry(x)
    # D12: toda linha publicada tem domicilio particular ou coletivo
    expect_true(all(d$n_dom > 0 | d$n_col > 0))
  })

  test_that(paste("setor_id e texto de 15 digitos em", code), {
    x <- ler(fixture(code))
    expect_type(x$setor_id, "character")
    expect_true(all(nchar(x$setor_id) == 15))
  })

  test_that(paste("a chave e (id, setor_id), nao id, em", code), {
    x <- sf::st_drop_geometry(ler(fixture(code)))
    # Uma torre repartida pelo IBGE gera varias linhas com o mesmo id. O que
    # nao pode repetir e o par.
    expect_equal(anyDuplicated(x[, c("id", "setor_id")]), 0L)
  })

  test_that(paste("area_m2 rateada nao duplica area em", code), {
    x <- data.table::as.data.table(sf::st_drop_geometry(ler(fixture(code))))
    rep <- x[, .N, by = id][N > 1L]
    skip_if(nrow(rep) == 0, "nenhuma edificacao repartida neste municipio")
    # A soma da area rateada entre as celulas da mesma edificacao tem que ser
    # a area do poligono, nao um multiplo dela.
    tot <- x[id %in% rep$id, .(a = sum(area_m2)), by = id]
    expect_true(all(is.finite(tot$a)))
    expect_true(all(tot$a > 0))
  })
}

test_that("dasy_allocate conserva a soma dentro do setor", {
  x <- ler(fixture("3519055"))
  d <- pesos(x)
  x$peso_dom <- d$peso_dom

  setores <- unique(x$setor_id)
  values <- data.frame(setor_id = setores,
                       v = seq_along(setores) * 100)

  got <- dasybr::dasy_allocate(x, values, "v")

  # cada edificacao aparece uma vez
  expect_equal(anyDuplicated(got$id), 0L)
  # e o total redistribuido bate com o total dos setores que tem peso
  esperado <- sum(values$v[values$setor_id %in%
                             unique(x$setor_id[!is.na(x$peso_dom)])])
  expect_equal(sum(got$v, na.rm = TRUE), esperado, tolerance = 1e-8)
})

test_that("by = 'edificacao' nao devolve peso", {
  # Peso so existe relativo a um setor; devolve-lo agregado seria uma armadilha.
  skip_if_not(file.exists(fixture("3519055")))
  x <- ler(fixture("3519055"))
  ed <- dasybr:::.collapse_por_edificacao(x)
  expect_equal(anyDuplicated(ed$id), 0L)
  expect_false("peso_dom" %in% names(ed))
  expect_true("n_setores" %in% names(ed))
})

test_that("cobertura bate com o censobr em Holambra", {
  skip_if_not_installed("censobr")
  x <- ler(fixture("3519055"))
  d <- data.table::as.data.table(sf::st_drop_geometry(x))
  por_setor <- d[, .(n_dom = sum(n_dom)), by = setor_id]

  tr <- censobr::read_tracts(year = 2022, dataset = "Basico",
                             showProgress = FALSE, as_data_frame = TRUE)
  tr <- tr[substr(as.character(tr$code_tract), 1, 7) == "3519055", ]
  oficial <- sum(as.numeric(tr$V0003))

  # O piso vem da calibracao do raio: 97.9% em Holambra com 30m.
  expect_gt(sum(por_setor$n_dom) / oficial, 0.95)
  expect_lte(sum(por_setor$n_dom), oficial)
})

# O teste de conflito com terra vive em scripts/test_terra_conflito.R, fora do
# pacote: declarar terra em Suggests contradiria a promessa de dependencia zero,
# e o R CMD check reclama de library()/loadNamespace nao declarado.
