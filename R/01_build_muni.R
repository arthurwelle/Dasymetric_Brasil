# Pipeline dasimetrico: um municipio -> um GeoParquet de edificacoes
# residenciais com os numeradores necessarios para derivar peso por setor.
#
# Todo o trabalho pesado acontece dentro do DuckDB. O R so orquestra e le
# estatisticas agregadas, nunca as feicoes. E o que permite Sao Paulo
# (4.9M poligonos x 4M pontos CNEFE) rodar em 16GB.
#
# Duas armadilhas de geodesia do DuckDB spatial, ambas medidas e contornadas:
#   ST_Transform inverte os eixos sem always_xy := true  -> distancia 8% errada
#   ST_Area_Spheroid le as coordenadas como (lat, lon)   -> area 26% errada
# Por isso area e distancia saem ambas de uma projecao UTM local explicita.

source("R/00_utils.R")

#' Constroi o arquivo dasimetrico de um municipio.
#'
#' @param code_muni codigo IBGE de 7 digitos
#' @param radius_m raio maximo para casar ponto CNEFE orfao ao predio mais
#'   proximo. 0 desliga o passo de proximidade (so point-in-polygon).
#'   Calibrado contra V0003 em Holambra e Sao Paulo. Em SP o ganho marginal
#'   cai de 22.4pp (5->10m) para 1.34pp (20->30m) e 0.74pp (30->50m); 30m fica
#'   em 99.78% de cobertura.
#' @param same_setor restringe o match por proximidade a predios cujo setor
#'   GEOMETRICO bate com o do ponto. Default FALSE.
#'
#'   A restricao existia para impedir que um domicilio fosse parar no setor
#'   errado. Depois da ADR 0006 isso deixou de ser possivel: o setor vem do
#'   COD_SETOR do CNEFE e viaja com o ponto, entao casar com um predio vizinho
#'   nao muda o setor do domicilio e sum(n_dom) por setor e identico nas duas
#'   politicas. Restou custo puro: 1.25pp de cobertura em Sao Paulo, 0.6pp em
#'   Holambra. O unico efeito de desligar e o domicilio poder ficar num predio
#'   ate `radius_m` metros do seu, o que e erro espacial pequeno e limitado.
#' @param buildings_src caminho de um parquet local de predios (staging por UF).
#'   NULL le direto do S3 do Overture, pagando ~150s de metadata scan.
#' @param keep_all TRUE desliga a retencao D12 e mantem todo poligono. Usado
#'   so para diagnostico, nunca para publicar.
#' @param con conexao DuckDB ja aberta, para reuso entre municipios.
#'
#'   Medido: em Holambra, 1 s de 28 s e processamento e o resto e setup, do qual
#'   a inicializacao do DuckDB com INSTALL/LOAD das extensoes e boa parte. No run
#'   nacional isso se repetiria 5.570 vezes. Passando uma conexao viva, o custo
#'   e pago uma vez por worker. Todas as tabelas usam CREATE OR REPLACE, entao
#'   nao ha residuo entre municipios.
#'
#'   Quando `con` e fornecida, quem a criou e responsavel por fecha-la.
#' @param limpar_cnefe apaga o zip e o CSV do CNEFE do municipio depois de
#'   processar. Necessario no run nacional: sao ~11 GB para o pais inteiro.
build_muni <- function(code_muni,
                       radius_m = 30,
                       same_setor = FALSE,
                       buildings_src = NULL,
                       tracts = NULL,
                       out_dir = DIR_OUT,
                       keep_all = FALSE,
                       memory_limit = "10GB",
                       con = NULL,
                       limpar_cnefe = FALSE,
                       verbose = TRUE) {

  code <- as.character(code_muni)
  t_start <- Sys.time()
  say <- function(...) if (verbose) message("[", code, "] ", ...)

  # --- setores da malha definitiva -----------------------------------------
  # No run nacional os setores da UF inteira chegam prontos por `tracts`, para
  # nao bater no geobr 5570 vezes.
  if (is.null(tracts)) {
    say("lendo setores 2022")
    tr <- tracts_muni(code)
  } else {
    tr <- tracts[substr(tracts$setor_id, 1, 7) == code, ]
    if (nrow(tr) == 0) stop("nenhum setor para ", code, " nos setores fornecidos")
  }
  tracts_pq <- tracts_to_parquet(tr, file.path(DIR_TMP, paste0("tracts_", code, ".parquet")))

  bb <- sf::st_bbox(tr)
  ctr_lon <- mean(c(bb[["xmin"]], bb[["xmax"]]))
  epsg_utm <- utm_epsg(ctr_lon)
  say(nrow(tr), " setores, ", epsg_utm)

  # --- CNEFE ----------------------------------------------------------------
  csv <- cnefe_fetch(code)
  if (limpar_cnefe) on.exit(cnefe_limpar(code), add = TRUE)

  # Conexao propria so quando nenhuma e fornecida. Ver o parametro `con`.
  con_proprio <- is.null(con)
  if (con_proprio) {
    con <- duck(memory_limit = memory_limit)
    on.exit(try(dbDisconnect(con, shutdown = TRUE), silent = TRUE), add = TRUE)
  }

  # Tempo por etapa. Sao Paulo levou horas onde Holambra leva 24s, e sem isso
  # nao da para saber qual CREATE OR REPLACE TABLE e o culpado.
  passos <- list()
  cron <- function(nome, expr) {
    t <- Sys.time()
    force(expr)
    dt <- as.numeric(difftime(Sys.time(), t, units = "secs"))
    passos[[nome]] <<- round(dt, 1)
    if (verbose && dt > 5) say("  ", nome, ": ", round(dt, 1), "s")
    invisible(NULL)
  }

  X <- function(sql, ...) dbExecute(con, sprintf(sql, ...))
  Q <- function(sql, ...) dbGetQuery(con, sprintf(sql, ...))

  X("CREATE OR REPLACE TABLE s AS
     SELECT setor_id, code_situacao, s_xmin, s_ymin, s_xmax, s_ymax,
            ST_GeomFromWKB(wkb) AS geom
     FROM read_parquet('%s')", tracts_pq)

  # --- predios --------------------------------------------------------------
  # Filtro de bbox por interseccao real (nao so xmin dentro da faixa), senao
  # perde predio que comeca fora e entra no municipio. As comparacoes com
  # bbox.xmin/ymin continuam permitindo poda de row group no parquet remoto.
  if (is.null(buildings_src)) {
    src <- OVERTURE_PATH
    where <- sprintf(
      "bbox.xmin <= %.8f AND bbox.xmax >= %.8f AND bbox.ymin <= %.8f AND bbox.ymax >= %.8f",
      bb[["xmax"]], bb[["xmin"]], bb[["ymax"]], bb[["ymin"]])
    say("lendo Overture do S3 (~150s de metadata scan)")
  } else {
    src <- buildings_src
    where <- sprintf(
      "bxmin <= %.8f AND bxmax >= %.8f AND bymin <= %.8f AND bymax >= %.8f",
      bb[["xmax"]], bb[["xmin"]], bb[["ymax"]], bb[["ymin"]])
    say("lendo Overture do staging local")
  }

  t0 <- Sys.time()
  cron("read_overture", X("CREATE OR REPLACE TABLE b_raw AS
     SELECT id, geometry, height, num_floors
     FROM read_parquet('%s') WHERE %s", src, where))
  n_bbox <- Q("SELECT count(*) n FROM b_raw")$n
  say(n_bbox, " predios no bbox (", round(as.numeric(difftime(Sys.time(), t0, units = "secs")), 1), "s)")

  # Setor pelo ponto na superficie: ST_PointOnSurface e garantidamente interno
  # ao poligono, ao contrario do centroide em predio em L ou U.
  # QUALIFY resolve empate se dois setores se sobrepuserem por erro topologico.
  cron("setor_do_predio", X("CREATE OR REPLACE TABLE b AS
     WITH p AS (
       SELECT id, geometry, height, num_floors, ST_PointOnSurface(geometry) AS pt
       FROM b_raw
     )
     SELECT p.id, p.geometry, p.height, p.num_floors, s.setor_id,
            ST_Transform(p.geometry, 'EPSG:4326', '%s', always_xy := true) AS geom_utm,
            ST_XMin(p.geometry) AS bxmin, ST_YMin(p.geometry) AS bymin,
            ST_XMax(p.geometry) AS bxmax, ST_YMax(p.geometry) AS bymax
     FROM p JOIN s ON ST_Within(p.pt, s.geom)
     QUALIFY row_number() OVER (PARTITION BY p.id ORDER BY s.setor_id) = 1",
    epsg_utm))

  X("ALTER TABLE b ADD COLUMN uxmin DOUBLE")
  X("ALTER TABLE b ADD COLUMN uymin DOUBLE")
  X("ALTER TABLE b ADD COLUMN uxmax DOUBLE")
  X("ALTER TABLE b ADD COLUMN uymax DOUBLE")
  X("UPDATE b SET uxmin = ST_XMin(geom_utm), uymin = ST_YMin(geom_utm),
                  uxmax = ST_XMax(geom_utm), uymax = ST_YMax(geom_utm)")

  n_muni <- Q("SELECT count(*) n FROM b")$n
  say(n_muni, " predios dentro do municipio")

  # --- pontos CNEFE ---------------------------------------------------------
  # O COD_SETOR do CNEFE usa a malha preliminar, entao nao serve como chave
  # cega. Mas ele e a atribuicao do proprio IBGE, e em Sao Paulo 97% dos
  # codigos existem na malha definitiva e 99,3% dos setores casados batem
  # EXATAMENTE com V0003. Geometria nao chega perto disso, e em predio
  # vertical nem pode: todas as unidades de uma torre compartilham uma unica
  # coordenada (o portao), entao os varios setores da torre sao
  # geometricamente indistinguiveis.
  #
  # Regra: usa o codigo do CNEFE quando ele existe na malha definitiva; cai
  # para o setor geometrico do ponto quando nao existe.
  X("CREATE OR REPLACE TABLE cn AS
     SELECT row_number() OVER () AS rid,
            TRY_CAST(COD_ESPECIE AS INTEGER)   AS especie,
            TRY_CAST(NV_GEO_COORD AS INTEGER)  AS nv,
            TRY_CAST(LONGITUDE AS DOUBLE)      AS lon,
            TRY_CAST(LATITUDE  AS DOUBLE)      AS lat,
            regexp_replace(COD_SETOR, '[^0-9]+$', '') AS setor_cnefe
     FROM read_csv('%s', delim=';', header=true, all_varchar=true,
                   ignore_errors=true)
     WHERE TRY_CAST(LATITUDE AS DOUBLE) IS NOT NULL
       AND TRY_CAST(LONGITUDE AS DOUBLE) IS NOT NULL", csv)

  # O setor do ponto sai de PIP na malha definitiva, igual ao do predio.
  # E o que permite restringir o match por proximidade ao mesmo setor.
  # O ponto e materializado antes do join para que ST_Within receba uma coluna
  # e nao uma expressao, condicao para o SPATIAL_JOIN entrar.
  X("CREATE OR REPLACE TABLE cp AS
     SELECT rid, especie, nv, lon, lat, setor_cnefe,
            ST_Point(lon, lat) AS pt FROM cn")

  cron("setor_do_ponto", X("CREATE OR REPLACE TABLE cg AS
     SELECT cp.rid, cp.especie, cp.nv, cp.lon, cp.lat, cp.setor_cnefe,
            s.setor_id AS setor_geo,
            cp.pt,
            ST_Transform(cp.pt, 'EPSG:4326', '%s', always_xy := true) AS pt_utm
     FROM cp LEFT JOIN s ON ST_Within(cp.pt, s.geom)
     QUALIFY row_number() OVER (PARTITION BY cp.rid ORDER BY s.setor_id) = 1",
    epsg_utm))

  # setor_pt: codigo do CNEFE quando ele existe na malha definitiva, senao o
  # setor geometrico. `valid` e so a lista de codigos validos do municipio.
  X("CREATE OR REPLACE TABLE valid AS SELECT DISTINCT setor_id FROM s")
  X("CREATE OR REPLACE TABLE c AS
     SELECT cg.rid, cg.especie, cg.nv, cg.lon, cg.lat, cg.pt, cg.pt_utm,
            cg.setor_geo,
            COALESCE(v.setor_id, cg.setor_geo) AS setor_pt,
            (v.setor_id IS NOT NULL)           AS setor_veio_do_cnefe
     FROM cg LEFT JOIN valid v ON v.setor_id = cg.setor_cnefe")

  fonte_setor <- Q("SELECT
      sum(CASE WHEN setor_veio_do_cnefe THEN 1 ELSE 0 END) do_cnefe,
      sum(CASE WHEN NOT setor_veio_do_cnefe AND setor_pt IS NOT NULL
               THEN 1 ELSE 0 END) da_geometria,
      sum(CASE WHEN setor_pt IS NULL THEN 1 ELSE 0 END) sem_setor
    FROM c")
  say("setor do ponto: ", fonte_setor$do_cnefe, " do CNEFE, ",
      fonte_setor$da_geometria, " da geometria, ",
      fonte_setor$sem_setor, " sem setor")
  X("ALTER TABLE c ADD COLUMN ux DOUBLE")
  X("ALTER TABLE c ADD COLUMN uy DOUBLE")
  X("UPDATE c SET ux = ST_X(pt_utm), uy = ST_Y(pt_utm)")

  cn_stats <- Q("SELECT count(*) n,
                        sum(CASE WHEN especie = 1 THEN 1 ELSE 0 END) n_dom,
                        sum(CASE WHEN especie = 2 THEN 1 ELSE 0 END) n_col,
                        sum(CASE WHEN nv = 1 THEN 1 ELSE 0 END) n_nv1
                 FROM c")
  say(cn_stats$n, " enderecos CNEFE (", cn_stats$n_dom, " domicilios particulares)")

  # --- match ponto -> predio -----------------------------------------------
  # Passo 1: point-in-polygon estrito.
  #
  # O predicado espacial fica SOZINHO na condicao do join, de proposito. O
  # DuckDB tem um operador SPATIAL_JOIN nativo que so e reconhecido assim;
  # acrescentar comparacoes de bbox "para ajudar" derruba o plano para IEJoin.
  # Em Holambra isso nao aparece (7 mil pontos), em Sao Paulo trava o pipeline.
  cron("match_pip", X("CREATE OR REPLACE TABLE m_pip AS
     SELECT rid, bid FROM (
       SELECT c.rid, b.id AS bid,
              row_number() OVER (PARTITION BY c.rid ORDER BY b.id) rn
       FROM c JOIN b ON ST_Within(c.pt, b.geometry)
     ) WHERE rn = 1"))
  n_pip <- Q("SELECT count(*) n FROM m_pip")$n

  # Passo 2: orfaos vao para o predio mais proximo dentro do raio, em metros
  # reais (UTM local). ANTI JOIN em vez de NOT IN, que degrada em SP.
  if (radius_m > 0) {
    # A restricao de mesmo setor perdeu o motivo original: como o setor agora
    # viaja com o ponto, casar com um predio vizinho nao troca mais o setor do
    # domicilio, e o join censitario nao corre risco. Pior: em predio vertical
    # ela atrapalha, porque a torre tem um unico setor geometrico e os pontos
    # tem quatro. Comparacao contra setor_geo (espacial), nao setor_pt.
    filtro_setor <- if (same_setor) "AND o.setor_geo = b.setor_id" else ""
    # Mesma logica do match_pip: ST_DWithin sozinho no ON, para o otimizador
    # poder usar SPATIAL_JOIN. A restricao de setor entra como igualdade, que
    # o planejador combina bem; o ranking por distancia fica na window function.
    cron("match_near", X("CREATE OR REPLACE TABLE m_near AS
       SELECT rid, bid FROM (
         SELECT o.rid, b.id AS bid,
                row_number() OVER (PARTITION BY o.rid
                                   ORDER BY ST_Distance(o.pt_utm, b.geom_utm), b.id) rn
         FROM (SELECT c.* FROM c ANTI JOIN m_pip USING (rid)) o
         JOIN b ON ST_DWithin(o.pt_utm, b.geom_utm, %f) %s
       ) WHERE rn = 1",
      radius_m, filtro_setor))
  } else {
    X("CREATE OR REPLACE TABLE m_near (rid BIGINT, bid VARCHAR)")
  }
  n_near <- Q("SELECT count(*) n FROM m_near")$n
  say("match: ", n_pip, " por PIP + ", n_near, " por proximidade (<= ", radius_m, "m)")

  # --- contagem por predio --------------------------------------------------
  # A celula e (edificacao x setor), nao a edificacao. Uma torre repartida pelo
  # IBGE em quatro setores gera quatro linhas com a mesma geometria. E o unico
  # jeito de sum(n_dom) por setor fechar com V0003 em area vertical.
  cron("agrega_por_predio", X("CREATE OR REPLACE TABLE agg AS
     SELECT m.bid, c.setor_pt AS setor_id,
            sum(CASE WHEN c.especie = 1 THEN 1 ELSE 0 END) AS n_dom,
            sum(CASE WHEN c.especie = 2 THEN 1 ELSE 0 END) AS n_col,
            sum(CASE WHEN c.especie NOT IN (1, 2) THEN 1 ELSE 0 END) AS n_nres
     FROM (SELECT * FROM m_pip UNION ALL SELECT * FROM m_near) m
     JOIN c ON c.rid = m.rid
     WHERE c.setor_pt IS NOT NULL
     GROUP BY m.bid, c.setor_pt"))

  # --- retencao D12 e escrita ----------------------------------------------
  keep <- if (keep_all) "TRUE" else "(a.n_dom > 0 OR a.n_col > 0)"

  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  out <- normalizePath(file.path(out_dir, paste0(code, ".parquet")),
                       winslash = "/", mustWork = FALSE)

  # area_m2 e rateada entre as linhas da mesma edificacao, proporcional a
  # domicilios, para que peso_vol nao conte a mesma area em varios setores.
  cron("monta_final", X("CREATE OR REPLACE TABLE final AS
     SELECT b.id,
            a.setor_id,
            CAST(a.n_dom  AS USMALLINT) AS n_dom,
            CAST(a.n_col  AS USMALLINT) AS n_col,
            CAST(a.n_nres AS USMALLINT) AS n_nres,
            CAST(ST_Area(b.geom_utm) *
                 (a.n_dom + a.n_col) /
                 NULLIF(sum(a.n_dom + a.n_col) OVER (PARTITION BY b.id), 0)
                 AS FLOAT)                        AS area_m2,
            CAST(b.height AS FLOAT)               AS height,
            CAST(b.num_floors AS UTINYINT)        AS num_floors,
            ST_ReducePrecision(b.geometry, %.8f)  AS geometry
     FROM b JOIN agg a ON a.bid = b.id
     WHERE %s", PRECISION_GRID, keep))

  cron("escreve_parquet", X("COPY final TO '%s' (FORMAT PARQUET, COMPRESSION ZSTD, COMPRESSION_LEVEL %d)",
    out, ZSTD_LEVEL))

  # --- estatisticas de qualidade -------------------------------------------
  linhas <- Q("SELECT count(*) linhas, count(DISTINCT id) predios FROM final")
  n_out <- linhas$linhas
  n_orf <- cn_stats$n - n_pip - n_near
  orf_dom <- Q("SELECT count(*) n FROM (
                  SELECT c.rid FROM c
                  ANTI JOIN m_pip USING (rid)
                  ANTI JOIN m_near USING (rid)
                  WHERE c.especie = 1)")$n

  por_setor <- Q("SELECT setor_id,
                         sum(n_dom) AS n_dom, sum(n_col) AS n_col,
                         count(*) AS n_predios
                  FROM final GROUP BY setor_id")

  stats <- list(
    code_muni = code,
    overture_release = OVERTURE_RELEASE,
    radius_m = radius_m,
    same_setor = same_setor,
    epsg_utm = epsg_utm,
    n_setores = nrow(tr),
    n_predios_bbox = n_bbox,
    n_predios_muni = n_muni,
    n_predios_retidos = linhas$predios,
    n_linhas = n_out,
    setor_do_cnefe = fonte_setor$do_cnefe,
    setor_da_geometria = fonte_setor$da_geometria,
    setor_ausente = fonte_setor$sem_setor,
    n_cnefe = cn_stats$n,
    n_cnefe_dom = cn_stats$n_dom,
    n_cnefe_col = cn_stats$n_col,
    n_cnefe_nv1 = cn_stats$n_nv1,
    n_match_pip = n_pip,
    n_match_near = n_near,
    n_orfaos = n_orf,
    n_orfaos_dom = orf_dom,
    taxa_orfaos = if (cn_stats$n > 0) n_orf / cn_stats$n else NA_real_,
    taxa_orfaos_dom = if (cn_stats$n_dom > 0) orf_dom / cn_stats$n_dom else NA_real_,
    bytes = file.size(out),
    segundos = as.numeric(difftime(Sys.time(), t_start, units = "secs")),
    passos = passos,
    path = out)

  say("retidos ", linhas$predios, " de ", n_muni, " predios em ", n_out,
      " linhas | ", round(file.size(out) / 1024^2, 2), " MB | ",
      round(stats$segundos, 1), "s")

  list(stats = stats, por_setor = por_setor, tracts = tr)
}
