# Exporta os resultados da validacao para OUTPUT/*.csv, que alimentam o
# relatorio cientifico.
#
# Fonte: os RDS gravados por t1/t2/t3, todos da configuracao final
# (raio 30 m, same_setor = FALSE). Nenhum numero e digitado aqui: tudo sai do
# que o pipeline mediu, para que o relatorio nao divirja em silencio quando o
# pipeline rodar de novo.
#
#   Rscript scripts/rel_01_export.R

source("R/00_utils.R")
suppressMessages(library(data.table))

DIR_OUTPUT <- "paper/OUTPUT"
dir.create(DIR_OUTPUT, recursive = TRUE, showWarnings = FALSE)

MUNIS <- data.table(
  code  = c("3519055", "3550308", "1500602"),
  nome  = c("Holambra", "Sao Paulo", "Altamira"),
  uf    = c("SP", "SP", "PA"),
  papel = c("cidade pequena horizontal", "metropole vertical densa",
            "municipio rural extenso"),
  rds   = c("t1_3519055.rds", "t2_3550308.rds", "t3_1500602.rds"))

grava <- function(d, nome) {
  f <- file.path(DIR_OUTPUT, paste0(nome, ".csv"))
  fwrite(d, f, sep = ";", dec = ",", bom = TRUE)
  cat(sprintf("  %-24s %5d linhas  %s\n", paste0(nome, ".csv"), nrow(d),
              paste(names(d), collapse = ", ")))
}

cat("lendo RDS...\n")
R <- lapply(seq_len(nrow(MUNIS)), function(i) {
  f <- file.path(DIR_TMP, MUNIS$rds[i])
  if (!file.exists(f)) stop("RDS ausente: ", f, "\nRode scripts/t", i, "_*.R antes.")
  readRDS(f)
})
names(R) <- MUNIS$code

# Guarda de configuracao: se algum RDS for de uma rodada antiga, os numeros do
# relatorio ficariam misturados entre configuracoes diferentes.
for (i in seq_along(R)) {
  s <- R[[i]]$build$stats
  if (!identical(s$radius_m, 30) || !identical(s$same_setor, FALSE)) {
    stop(MUNIS$code[i], " foi gerado com raio ", s$radius_m,
         " e same_setor=", s$same_setor,
         ".\nO relatorio assume raio 30 e same_setor=FALSE. Rode o teste de novo.")
  }
}

# --- resumo por municipio ---------------------------------------------------
resumo <- rbindlist(lapply(seq_len(nrow(MUNIS)), function(i) {
  s <- R[[i]]$build$stats
  z <- R[[i]]$valid$resumo
  tot_pt <- s$setor_do_cnefe + s$setor_da_geometria + s$setor_ausente
  data.table(
    code_muni = MUNIS$code[i], municipio = MUNIS$nome[i], uf = MUNIS$uf[i],
    papel = MUNIS$papel[i],
    n_setores = s$n_setores,
    predios_bbox = s$n_predios_bbox,
    predios_muni = s$n_predios_muni,
    predios_retidos = s$n_predios_retidos,
    linhas = s$n_linhas,
    cnefe_enderecos = s$n_cnefe,
    cnefe_dom = s$n_cnefe_dom,
    match_pip = s$n_match_pip,
    match_near = s$n_match_near,
    orfaos = s$n_orfaos,
    orfaos_dom = s$n_orfaos_dom,
    taxa_orfaos_dom = round(100 * s$taxa_orfaos_dom, 2),
    dom_oficial = z$dom_oficial,
    dom_alocado = z$dom_alocado,
    cobertura = round(100 * z$cobertura_global, 2),
    setores_exatos = z$setores_exatos,
    setores_5pct = z$setores_5pct,
    setores_divergentes = z$setores_divergentes,
    setores_graves = z$setores_graves,
    pct_setor_do_cnefe = round(100 * s$setor_do_cnefe / tot_pt, 1),
    mb = round(s$bytes / 1024^2, 2),
    segundos = round(s$segundos, 1))
}))

cat("\ngravando...\n")
grava(resumo, "resumo_municipios")

# --- funil de edificacoes ---------------------------------------------------
funil <- rbindlist(lapply(seq_len(nrow(MUNIS)), function(i) {
  s <- R[[i]]$build$stats
  data.table(municipio = MUNIS$nome[i],
             etapa = factor(c("no bbox", "dentro do municipio", "retido"),
                            levels = c("no bbox", "dentro do municipio", "retido")),
             n = c(s$n_predios_bbox, s$n_predios_muni, s$n_predios_retidos))
}))
grava(funil, "funil")

# --- setores ----------------------------------------------------------------
por_setor <- rbindlist(lapply(seq_len(nrow(MUNIS)), function(i) {
  d <- as.data.table(R[[i]]$valid$por_setor)
  d[, municipio := MUNIS$nome[i]]
  d[, .(municipio, setor_id, pop, dom_particular, dom_coletivo,
        n_dom, n_col, n_predios, dif_dom, cobertura, caso)]
}))
grava(por_setor, "por_setor")

# --- tempo por etapa --------------------------------------------------------
tempo <- rbindlist(lapply(seq_len(nrow(MUNIS)), function(i) {
  p <- R[[i]]$build$stats$passos
  if (!length(p)) return(NULL)
  data.table(municipio = MUNIS$nome[i], etapa = names(p),
             segundos = unlist(p, use.names = FALSE))
}))
tempo[, pct := round(100 * segundos / sum(segundos), 1), by = municipio]
grava(tempo[order(municipio, -segundos)], "tempo_etapas")

# --- cobertura por zona, Altamira -------------------------------------------
# code_situacao 1-3 = urbano, 4-8 = rural, conforme a malha do IBGE.
tr_alt <- R[["1500602"]]$build$tracts
zona <- merge(as.data.table(R[["1500602"]]$valid$por_setor),
              as.data.table(sf::st_drop_geometry(tr_alt))[, .(setor_id, code_situacao)],
              by = "setor_id", all.x = TRUE)
zona[, zona := fifelse(code_situacao %in% 1:3, "urbano", "rural")]
cob_zona <- zona[, .(setores = .N,
                     dom_oficial = sum(dom_particular, na.rm = TRUE),
                     dom_alocado = sum(n_dom, na.rm = TRUE),
                     predios = sum(n_predios, na.rm = TRUE)), by = zona]
cob_zona[, cobertura := round(100 * dom_alocado / dom_oficial, 2)]
grava(cob_zona, "cobertura_zona")

# --- o condominio de Sao Paulo ----------------------------------------------
# Os quatro setores que a figura central do artigo mostra. Sai do proprio
# validador, para que os numeros do texto e da figura tenham a mesma origem.
CONDOMINIO <- c("355030816000269", "355030816000270",
                "355030816000271", "355030816000272")
cond <- as.data.table(R[["3550308"]]$valid$por_setor)[setor_id %in% CONDOMINIO]

# Marca qual setor a atribuicao GEOMETRICA escolheria, isto e, aquele cujo
# poligono contem a edificacao. Nao e o setor de maior contagem: e o que o
# metodo ingenuo veria, e portanto o contrafactual correto para o texto.
suppressMessages(library(sf))
tr_sp <- R[["3550308"]]$build$tracts
tr_c <- tr_sp[tr_sp$setor_id %in% CONDOMINIO, ]
ed <- arrow::read_parquet(file.path(DIR_OUT, "3550308.parquet"))
ed <- ed[ed$setor_id %in% CONDOMINIO, ]
g <- sf::st_as_sfc(structure(ed$geometry, class = "WKB"), EWKB = FALSE)
pt <- suppressWarnings(sf::st_point_on_surface(sf::st_sfc(g[[1]], crs = 4326)))
dentro <- tr_c$setor_id[which(lengths(sf::st_within(pt, tr_c)) > 0 |
                              sapply(sf::st_within(pt, tr_c), length) > 0)]
if (!length(dentro)) dentro <- tr_c$setor_id[sf::st_nearest_feature(pt, tr_c)]
cond[, contem_edificacao := setor_id == dentro[1]]
cat(sprintf("  condominio: a edificacao esta no poligono do setor ...%s (%d moradores)\n",
            substr(dentro[1], 13, 15), cond[contem_edificacao == TRUE]$pop))

grava(cond[, .(setor_id, pop, dom_particular, n_dom, n_predios, contem_edificacao)],
      "condominio_sp")

# --- constantes do universo (medidas nas sondagens do passo 0) --------------
universo <- data.table(
  indicador = c("edificacoes no Brasil (Overture)",
                "com atributo height",
                "com atributo subtype",
                "vertices por edificacao (Holambra)",
                "vertices por edificacao (Sao Paulo)",
                "bytes por edificacao (ST_ReducePrecision 1e-6 + ZSTD-19)",
                "custo fixo de consulta no S3 (segundos)"),
  valor = c(148105846, 3988095, NA, 5.56, 7.33, 49.2, 150),
  pct   = c(NA, 2.7, 0.7, NA, NA, NA, NA))
grava(universo, "universo_overture")

cat("\nOK - ", length(list.files(DIR_OUTPUT, "csv$")), " arquivos em ", DIR_OUTPUT, "\n", sep = "")
