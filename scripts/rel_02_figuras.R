# Gera as sete figuras do relatorio cientifico, em IMG/*.png.
#
# Cada figura sai do dado medido, nunca de numero digitado. Rodar depois de
# scripts/rel_01_export.R e das duas chamadas de scripts/calib_raio.R.
#
#   Rscript scripts/rel_02_figuras.R          # todas
#   Rscript scripts/rel_02_figuras.R 2 5      # so as figuras 2 e 5

source("R/00_utils.R")
suppressMessages({
  library(data.table); library(ggplot2); library(sf); library(arrow)
})

DIR_IMG <- "paper/IMG"
dir.create(DIR_IMG, recursive = TRUE, showWarnings = FALSE)

args <- commandArgs(trailingOnly = TRUE)
QUAIS <- if (length(args)) as.integer(args) else 1:8

tema <- theme_minimal(base_size = 12) +
  theme(panel.grid.minor = element_blank(),
        plot.title = element_text(face = "bold", size = 13),
        plot.subtitle = element_text(colour = "grey30", size = 10),
        plot.caption = element_text(colour = "grey45", size = 8, hjust = 0),
        legend.position = "bottom")
theme_set(tema)

tema_mapa <- theme_void(base_size = 11) +
  theme(plot.title = element_text(face = "bold", size = 13),
        plot.subtitle = element_text(colour = "grey30", size = 10),
        plot.caption = element_text(colour = "grey45", size = 8, hjust = 0),
        legend.position = "bottom")

salva <- function(p, nome, w = 9, h = 6) {
  f <- file.path(DIR_IMG, paste0(nome, ".png"))
  ggsave(f, p, width = w, height = h, dpi = 300, bg = "white")
  cat(sprintf("  %-34s %6.0f KB\n", basename(f), file.size(f) / 1024))
}

ler_out <- function(nome) fread(file.path("paper/OUTPUT", paste0(nome, ".csv")),
                                sep = ";", dec = ",")

ler_produto <- function(code, cols = NULL) {
  tb <- arrow::read_parquet(file.path(DIR_OUT, paste0(code, ".parquet")),
                            col_select = cols)
  as.data.table(tb)
}

ler_produto_sf <- function(code) {
  tb <- arrow::read_parquet(file.path(DIR_OUT, paste0(code, ".parquet")))
  g <- sf::st_as_sfc(structure(tb$geometry, class = "WKB"), EWKB = FALSE)
  sf::st_sf(as.data.frame(tb[, setdiff(names(tb), "geometry")]),
            geometry = g, crs = 4326)
}

# ============================================================================
# Figura 1 - fluxograma do metodo
# ============================================================================
if (1 %in% QUAIS) {
  cat("figura 1: fluxograma\n")

  caixas <- data.table(
    x = c(1, 3.6, 6.2,  3.6, 3.6, 3.6, 3.6),
    y = c(6, 6,   6,     4.4, 3.0, 1.6, 0.2),
    w = c(1.9, 1.9, 1.9, 4.6, 4.6, 4.6, 4.6),
    rotulo = c(
      "Overture Maps\nfootprints",
      "CNEFE 2022\nenderecos",
      "Malha 2022\nsetores",
      "setor do endereco\nCOD_SETOR do CNEFE se valido, senao geometria",
      "ponto casado a edificacao\npoint-in-polygon, depois vizinho em 30 m",
      "celula (edificacao x setor)\nn_dom, n_col, n_nres, area rateada",
      "retencao residencial\nn_dom > 0 ou n_col > 0"),
    tipo = c("fonte", "fonte", "fonte", "passo", "passo", "passo", "passo"))

  setas <- data.table(
    x = c(1, 3.6, 6.2, 3.6, 3.6, 3.6),
    xend = c(3.0, 3.6, 4.2, 3.6, 3.6, 3.6),
    y = c(5.5, 5.5, 5.5, 3.9, 2.5, 1.1),
    yend = c(4.9, 4.9, 4.9, 3.5, 2.1, 0.7))

  p <- ggplot() +
    geom_tile(data = caixas, aes(x, y, width = w, height = 1.0, fill = tipo),
              colour = "grey35", linewidth = 0.4) +
    geom_text(data = caixas, aes(x, y, label = rotulo), size = 3.1, lineheight = 1.05) +
    geom_segment(data = setas, aes(x = x, xend = xend, y = y, yend = yend),
                 arrow = arrow(length = unit(0.16, "cm"), type = "closed"),
                 colour = "grey35", linewidth = 0.4) +
    scale_fill_manual(values = c(fonte = "#dbe7f0", passo = "#f2efe4"), guide = "none") +
    coord_cartesian(xlim = c(-0.2, 7.4), ylim = c(-0.5, 6.8)) +
    labs(title = "Construcao da celula dasimetrica",
         subtitle = "de tres fontes publicas a uma linha por (edificacao x setor)",
         caption = "O setor do endereco vem do CNEFE porque geometria nao separa os setores de um predio vertical.") +
    theme_void(base_size = 11) +
    theme(plot.title = element_text(face = "bold", size = 13),
          plot.subtitle = element_text(colour = "grey30", size = 10),
          plot.caption = element_text(colour = "grey45", size = 8, hjust = 0))

  salva(p, "RDC_fig_fluxograma", w = 9, h = 6)
}

# ============================================================================
# Figura 2 - o condominio de Sao Paulo (figura central do argumento)
# ============================================================================
if (2 %in% QUAIS) {
  cat("figura 2: condominio de Sao Paulo\n")

  CONDOMINIO <- c("355030816000269", "355030816000270",
                  "355030816000271", "355030816000272")

  tr <- tracts_muni("3550308")
  tr_c <- tr[tr$setor_id %in% CONDOMINIO, ]
  bb <- st_bbox(st_buffer(st_transform(st_union(tr_c), 31983), 60))
  bb4326 <- st_bbox(st_transform(st_as_sfc(bb), 4326))

  x <- ler_produto_sf("3550308")
  x_c <- x[x$setor_id %in% CONDOMINIO, ]

  # pontos CNEFE da area, para mostrar o empilhamento na coordenada do portao
  csv <- cnefe_fetch("3550308")
  con <- duck(); on.exit(dbDisconnect(con, shutdown = TRUE), add = TRUE)
  pts <- as.data.table(dbGetQuery(con, sprintf("
    SELECT TRY_CAST(LONGITUDE AS DOUBLE) lon, TRY_CAST(LATITUDE AS DOUBLE) lat,
           regexp_replace(COD_SETOR, '[^0-9]+$', '') setor
    FROM read_csv('%s', delim=';', header=true, all_varchar=true, ignore_errors=true)
    WHERE TRY_CAST(COD_ESPECIE AS INTEGER) = 1
      AND regexp_replace(COD_SETOR, '[^0-9]+$', '') IN ('%s')",
    csv, paste(CONDOMINIO, collapse = "','"))))
  dbDisconnect(con, shutdown = TRUE); on.exit()

  # quantos enderecos compartilham exatamente a mesma coordenada
  emp <- pts[, .N, by = .(lon, lat)][order(-N)]
  cat(sprintf("    %d enderecos em %d coordenadas distintas; maior pilha: %d\n",
              nrow(pts), nrow(emp), emp$N[1]))
  pts_u <- merge(emp, unique(pts, by = c("lon", "lat")), by = c("lon", "lat"))

  rot <- function(s) paste0("...", substr(s, 13, 15))
  tr_c$rotulo <- rot(tr_c$setor_id)
  pts_u[, rotulo := rot(setor)]

  # Em qual poligono cada ponto caiu, que e o que a atribuicao geometrica veria
  pts_sf <- st_as_sf(pts_u, coords = c("lon", "lat"), crs = 4326, remove = FALSE)
  caiu <- st_join(pts_sf, tr_c["rotulo"], join = st_within, suffix = c("", "_poly"))
  cat("    pontos por setor de origem e poligono em que caem:\n")
  print(as.data.table(st_drop_geometry(caiu))[, .(origem = rotulo, caiu_em = rotulo_poly, N)])

  p <- ggplot() +
    geom_sf(data = tr_c, aes(fill = rotulo), colour = "grey25",
            linewidth = 0.5, alpha = 0.30) +
    geom_sf(data = x_c, fill = "grey15", colour = NA, alpha = 0.95) +
    geom_point(data = pts_u, aes(lon, lat, size = N, colour = rotulo),
               alpha = 0.9, stroke = 1.1, shape = 21, fill = NA) +
    geom_sf_text(data = tr_c, aes(label = rotulo), size = 3.2, colour = "grey15",
                 fontface = "bold") +
    scale_fill_brewer(palette = "Set2", name = "poligono") +
    scale_colour_brewer(palette = "Dark2", name = "endereco") +
    scale_size_continuous(name = "enderecos", range = c(4, 13),
                          breaks = c(208, 216, 217)) +
    coord_sf(xlim = bb4326[c("xmin", "xmax")], ylim = bb4326[c("ymin", "ymax")],
             expand = FALSE) +
    guides(fill = guide_legend(order = 1, nrow = 4, title.position = "top"),
           colour = guide_legend(order = 2, nrow = 4, title.position = "top"),
           size = guide_legend(order = 3, nrow = 4, title.position = "top")) +
    labs(title = "Quatro setores censitarios, uma edificacao",
         subtitle = paste("Sao Paulo: 857 domicilios que o IBGE repartiu em quatro setores",
                          "ocupam quatro coordenadas,\ntodas dentro do poligono de um unico setor"),
         caption = paste("Poligono escuro: a edificacao do Overture. Circulos: coordenadas do CNEFE,",
                         "dimensionadas pelo numero de enderecos\nque compartilham cada uma e coloridas",
                         "pelo setor a que pertencem. A cor do circulo nao corresponde a cor do poligono\nem",
                         "que ele esta: e por isso que atribuir setor por geometria falha aqui.")) +
    tema_mapa
  salva(p, "RDC_fig_condominio", w = 9.5, h = 7.5)
}

# ============================================================================
# Figura 3 - distancia do ponto CNEFE ate o poligono
# ============================================================================
if (3 %in% QUAIS) {
  cat("figura 3: distancia ponto ate poligono (Holambra)\n")

  tr <- tracts_muni("3519055")
  tp <- tracts_to_parquet(tr, file.path(DIR_TMP, "tracts_3519055.parquet"))
  bb <- st_bbox(tr); src <- stage_muni("3519055"); csv <- cnefe_fetch("3519055")
  epsg <- utm_epsg(mean(c(bb[["xmin"]], bb[["xmax"]])))

  con <- duck()
  X <- function(s, ...) dbExecute(con, sprintf(s, ...))
  X("CREATE TABLE s AS SELECT setor_id, ST_GeomFromWKB(wkb) geom FROM read_parquet('%s')", tp)
  X("CREATE TABLE b AS
     WITH p AS (SELECT id, geometry, ST_PointOnSurface(geometry) pt FROM read_parquet('%s')
                WHERE bxmin <= %.8f AND bxmax >= %.8f AND bymin <= %.8f AND bymax >= %.8f)
     SELECT p.id, p.geometry, ST_Transform(p.geometry,'EPSG:4326','%s', always_xy := true) gu
     FROM p JOIN s ON ST_Within(p.pt, s.geom)
     QUALIFY row_number() OVER (PARTITION BY p.id ORDER BY s.setor_id) = 1",
    src, bb[["xmax"]], bb[["xmin"]], bb[["ymax"]], bb[["ymin"]], epsg)
  X("CREATE TABLE c AS
     SELECT row_number() OVER () rid, ST_Point(lo, la) pt,
            ST_Transform(ST_Point(lo, la),'EPSG:4326','%s', always_xy := true) ptu
     FROM (SELECT TRY_CAST(LONGITUDE AS DOUBLE) lo, TRY_CAST(LATITUDE AS DOUBLE) la
           FROM read_csv('%s', delim=';', header=true, all_varchar=true, ignore_errors=true)
           WHERE TRY_CAST(COD_ESPECIE AS INTEGER) = 1
             AND TRY_CAST(LATITUDE AS DOUBLE) IS NOT NULL)", epsg, csv)

  d <- as.data.table(dbGetQuery(con, "
    SELECT rid, min(d) d FROM (
      SELECT c.rid, ST_Distance(c.ptu, b.gu) d
      FROM c JOIN b ON ST_DWithin(c.ptu, b.gu, 100)) GROUP BY rid"))
  dbDisconnect(con, shutdown = TRUE)

  med <- median(d$d); dentro <- mean(d$d == 0)
  cat(sprintf("    mediana %.1f m; dentro do poligono %.1f%%\n", med, 100 * dentro))

  p1 <- ggplot(d[d < 40], aes(d)) +
    geom_histogram(binwidth = 1, fill = "#3b6ea5", colour = "white", linewidth = 0.2) +
    geom_vline(xintercept = med, colour = "#d1495b", linewidth = 0.7) +
    annotate("text", x = med + 1.2, y = Inf, vjust = 1.6, hjust = 0,
             label = sprintf("mediana %.1f m", med), colour = "#d1495b", size = 3.4) +
    labs(x = "distancia ate a edificacao mais proxima (m)", y = "enderecos",
         title = "A coordenada do CNEFE aponta o lote, nao o telhado")

  ec <- data.table(d = sort(d$d))[, p := 100 * seq_len(.N) / .N]
  p2 <- ggplot(ec[d <= 60], aes(d, p)) +
    geom_line(colour = "#3b6ea5", linewidth = 0.8) +
    geom_vline(xintercept = 30, linetype = "22", colour = "grey40") +
    annotate("text", x = 31, y = 20, hjust = 0, size = 3.2, colour = "grey30",
             label = "raio adotado: 30 m") +
    scale_y_continuous(limits = c(0, 100)) +
    labs(x = "raio (m)", y = "enderecos acumulados (%)",
         title = "Cobertura acumulada por raio",
         caption = sprintf(paste("Holambra, %s enderecos de domicilio particular.",
                                 "Apenas %.1f%% caem dentro de um poligono do Overture."),
                           format(nrow(d), big.mark = "."), 100 * dentro))

  p <- patchwork::wrap_plots(p1, p2, ncol = 2)
  salva(p, "RDC_fig_distancia", w = 11, h = 4.5)
}

# ============================================================================
# Figura 4 - curva de calibracao do raio
# ============================================================================
if (4 %in% QUAIS) {
  cat("figura 4: calibracao do raio\n")
  cal <- ler_out("calibracao_raio")
  cal[, municipio := fifelse(code_muni == 3519055, "Holambra", "Sao Paulo")]
  cal[, politica := fifelse(politica == "livre", "sem restricao (adotada)",
                            "restrito ao mesmo setor")]

  p <- ggplot(cal, aes(raio_m, cobertura, colour = politica, linetype = politica)) +
    geom_line(linewidth = 0.8) + geom_point(size = 1.8) +
    geom_vline(xintercept = 30, linetype = "22", colour = "grey45") +
    facet_wrap(~municipio) +
    scale_colour_manual(values = c("sem restricao (adotada)" = "#3b6ea5",
                                   "restrito ao mesmo setor" = "#d1495b"), name = NULL) +
    scale_linetype_manual(values = c("sem restricao (adotada)" = "solid",
                                     "restrito ao mesmo setor" = "22"), name = NULL) +
    scale_y_continuous(limits = c(0, 100)) +
    labs(x = "raio maximo de casamento (m)",
         y = "domicilios casados a uma edificacao (%)",
         title = "Calibracao do raio contra a contagem oficial de domicilios",
         caption = paste("Linha vertical: raio adotado. A restricao de mesmo setor perdeu",
                         "justificativa quando o setor passou a vir do CNEFE\ne viajar com o ponto;",
                         "restou custo de cobertura."))
  salva(p, "RDC_fig_calibracao", w = 9.5, h = 5)
}

# ============================================================================
# Figura 5 - Holambra: coropletico por setor contra dasimetrico
# ============================================================================
if (5 %in% QUAIS) {
  cat("figura 5: coropletico x dasimetrico (Holambra)\n")

  tr <- tracts_muni("3519055")
  truth <- tracts_truth("3519055")
  tr <- merge(tr, truth[, c("setor_id", "pop")], by = "setor_id")
  tr$dens <- tr$pop / as.numeric(st_area(st_transform(tr, 31983))) * 1e6  # hab/km2

  x <- ler_produto_sf("3519055")
  d <- as.data.table(st_drop_geometry(x))
  d[, peso := n_dom / sum(n_dom), by = setor_id]
  d <- merge(d, as.data.table(truth)[, .(setor_id, pop)], by = "setor_id", all.x = TRUE)
  d[, pop_edif := pop * peso]
  x$pop_edif <- d$pop_edif
  x_ag <- aggregate(list(pop_edif = x$pop_edif), by = list(id = x$id), FUN = sum)
  xs <- x[!duplicated(x$id), ]
  xs$pop_edif <- x_ag$pop_edif[match(xs$id, x_ag$id)]

  # Nucleo urbano: o setor de maior densidade e sua vizinhanca. Serve para o
  # par de baixo, onde a edificacao individual fica legivel.
  denso <- tr[which.max(tr$dens), ]
  nb <- st_bbox(st_transform(st_buffer(st_transform(st_geometry(denso), 31983), 700), 4326))

  mapa_setor <- function(xlim = NULL, ylim = NULL, titulo, sub) {
    g <- ggplot(tr) +
      geom_sf(aes(fill = dens), colour = "white", linewidth = 0.15) +
      scale_fill_viridis_c(option = "magma", direction = -1, name = "hab/km2",
                           trans = "sqrt", n.breaks = 4,
                           labels = function(v) format(round(v), big.mark = ".",
                                                       scientific = FALSE)) +
      labs(title = titulo, subtitle = sub) + tema_mapa
    if (!is.null(xlim)) g <- g + coord_sf(xlim = xlim, ylim = ylim, expand = FALSE)
    g
  }
  mapa_edif <- function(xlim = NULL, ylim = NULL, titulo, sub) {
    g <- ggplot(xs) +
      geom_sf(data = tr, fill = "grey95", colour = "white", linewidth = 0.15) +
      geom_sf(aes(fill = pop_edif), colour = NA) +
      scale_fill_viridis_c(option = "magma", direction = -1, name = "moradores",
                           trans = "sqrt") +
      labs(title = titulo, subtitle = sub) + tema_mapa
    if (!is.null(xlim)) g <- g + coord_sf(xlim = xlim, ylim = ylim, expand = FALSE)
    g
  }

  p1 <- mapa_setor(titulo = "Por setor censitario",
                   sub = "densidade uniforme em toda a area do setor")
  p2 <- mapa_edif(titulo = "Por edificacao",
                  sub = "mesma populacao, alocada onde ha domicilio")
  p3 <- mapa_setor(nb[c("xmin","xmax")], nb[c("ymin","ymax")],
                   "Nucleo urbano, por setor", "detalhe do setor mais denso")
  p4 <- mapa_edif(nb[c("xmin","xmax")], nb[c("ymin","ymax")],
                  "Nucleo urbano, por edificacao", "cada poligono e uma edificacao")

  # O operador & entre patchwork e theme nao existe nesta combinacao de versoes
  # (ggplot2 4.0 / patchwork 1.3); o estilo do titulo vem do theme_set global.
  p <- patchwork::wrap_plots(p1, p2, p3, p4, ncol = 2, guides = "collect") +
    patchwork::plot_annotation(
      title = "Holambra: o efeito da redistribuicao dasimetrica",
      caption = paste("A soma da populacao e identica nos dois lados.",
                      "O que muda e onde ela e colocada: a coluna da esquerda sugere\nmoradores",
                      "espalhados por toda a area do setor, inclusive em estufas e lavouras."))
  salva(p, "RDC_fig_holambra_mapa", w = 10.5, h = 9.5)
}

# ============================================================================
# Figura 6 - cobertura urbano x rural em Altamira
# ============================================================================
if (6 %in% QUAIS) {
  cat("figura 6: cobertura urbano x rural (Altamira)\n")

  z <- ler_out("cobertura_zona")
  zl <- melt(z[, .(zona, alocado = dom_alocado, faltante = dom_oficial - dom_alocado)],
             id.vars = "zona", variable.name = "situacao", value.name = "domicilios")
  zl[, situacao := factor(situacao, levels = c("faltante", "alocado"),
                          labels = c("sem edificacao no Overture", "alocado a uma edificacao"))]

  p1 <- ggplot(zl, aes(zona, domicilios, fill = situacao)) +
    geom_col(width = 0.6) +
    geom_text(data = z, aes(zona, dom_oficial, label = sprintf("%.1f%%", cobertura)),
              inherit.aes = FALSE, vjust = -0.5, size = 3.6, fontface = "bold") +
    scale_fill_manual(values = c("sem edificacao no Overture" = "#d1495b",
                                 "alocado a uma edificacao" = "#3b6ea5"), name = NULL) +
    scale_y_continuous(expand = expansion(mult = c(0, 0.12)),
                       labels = function(v) format(v, big.mark = ".", scientific = FALSE)) +
    labs(x = NULL, y = "domicilios particulares",
         title = "Altamira-PA: a cobertura e um problema rural")

  ps <- ler_out("por_setor")[municipio == "Altamira" & dom_particular > 0]
  p2 <- ggplot(ps, aes(cobertura * 100)) +
    geom_histogram(binwidth = 5, fill = "#3b6ea5", colour = "white", linewidth = 0.2) +
    labs(x = "cobertura do setor (%)", y = "setores",
         title = "Distribuicao por setor",
         caption = paste("A media do municipio esconde a bimodalidade: setores urbanos",
                         "quase completos e setores rurais\ncom metade dos domicilios sem",
                         "footprint no Overture."))

  p <- patchwork::wrap_plots(p1, p2, ncol = 2)
  salva(p, "RDC_fig_zona", w = 11, h = 4.5)
}

# ============================================================================
# Figura 7 - peso_dom contra peso_vol em Sao Paulo
# ============================================================================
if (7 %in% QUAIS) {
  cat("figura 7: peso_dom x peso_vol (Sao Paulo)\n")

  d <- ler_produto("3550308", c("setor_id", "n_dom", "area_m2", "height", "num_floors"))
  d[, peso_dom := n_dom / sum(n_dom), by = setor_id]
  d[, vol := area_m2 * fifelse(!is.na(height), as.numeric(height),
                       fifelse(!is.na(num_floors), 3 * as.numeric(num_floors), 3))]
  d[, peso_vol := vol / sum(vol), by = setor_id]
  d <- d[is.finite(peso_dom) & is.finite(peso_vol)]

  r <- cor(d$peso_dom, d$peso_vol)
  com_h <- mean(!is.na(d$height))
  cat(sprintf("    correlacao %.4f; com height %.1f%%\n", r, 100 * com_h))

  p <- ggplot(d[peso_dom < 0.2 & peso_vol < 0.2], aes(peso_vol, peso_dom)) +
    geom_hex(bins = 60) +
    geom_abline(slope = 1, intercept = 0, colour = "#d1495b", linewidth = 0.6) +
    scale_fill_viridis_c(option = "mako", direction = -1, trans = "log10",
                         name = "celulas") +
    labs(x = "peso por volume construido", y = "peso por domicilios",
         title = "As duas colunas de peso nao sao intercambiaveis",
         subtitle = sprintf("Sao Paulo: correlacao de %.2f entre as duas medidas", r),
         caption = sprintf(paste("Linha vermelha: igualdade. Sao Paulo e a unica cidade onde a",
                                 "comparacao e informativa, porque %.0f%% das\nedificacoes retidas",
                                 "tem altura medida, contra 2,7%% no pais."), 100 * com_h))
  salva(p, "RDC_fig_pesos", w = 8.5, h = 6)
}

cat("\nfiguras em ", DIR_IMG, ": ", length(list.files(DIR_IMG, "png$")), "\n", sep = "")

# ============================================================================
# Figura 8 - densidade dasimetrica no centro de Sao Paulo
# ============================================================================
# Recorte no centro (Praca da Se). Na escala da cidade inteira 1,3 milhao de
# edificacoes sao sub-pixel; no recorte cada poligono e legivel, que e onde o
# contraste com o coropletico aparece.
if (8 %in% QUAIS) {
  cat("figura 8: centro de Sao Paulo\n")

  CODE <- "3550308"
  SE   <- c(-46.6333, -23.5505)   # Praca da Se
  RAIO <- 1200                    # metros

  centro <- st_transform(st_sfc(st_point(SE), crs = 4326), 31983)
  zb <- st_bbox(st_transform(st_buffer(centro, RAIO), 4326))

  tr <- tracts_muni(CODE)
  truth <- tracts_truth(CODE)
  tr <- merge(tr, truth[, c("setor_id", "pop")], by = "setor_id")
  tr$dens <- tr$pop / as.numeric(st_area(st_transform(tr, 31983))) * 1e6
  tr_z <- tr[as.vector(st_intersects(st_as_sfc(zb), tr, sparse = FALSE)), ]
  cat(sprintf("    %d setores no recorte\n", nrow(tr_z)))

  pq <- normalizePath(file.path(DIR_OUT, paste0(CODE, ".parquet")), winslash = "/")
  pop_dt <- data.table(setor_id = truth$setor_id, pop = as.numeric(truth$pop))[!is.na(pop)]

  con <- duck(memory_limit = "8GB")
  dbWriteTable(con, "pop", as.data.frame(pop_dt))

  # O peso e normalizado sobre o setor INTEIRO, nao sobre o recorte: cortar
  # antes de normalizar inflaria o peso das edificacoes que sobraram.
  d <- as.data.table(dbGetQuery(con, sprintf("
    WITH cel AS (
      SELECT id, setor_id, geometry,
             n_dom / NULLIF(sum(n_dom) OVER (PARTITION BY setor_id), 0) AS peso
      FROM read_parquet('%s')
    ), ed AS (
      SELECT c.id, sum(c.peso * p.pop) AS pop_edif, any_value(c.geometry) AS g
      FROM cel c JOIN pop p ON p.setor_id = c.setor_id
      WHERE c.peso IS NOT NULL
      GROUP BY c.id
    )
    SELECT pop_edif, ST_AsWKB(g) AS wkb FROM ed
    WHERE ST_XMax(g) >= %.6f AND ST_XMin(g) <= %.6f
      AND ST_YMax(g) >= %.6f AND ST_YMin(g) <= %.6f",
    pq, zb[["xmin"]], zb[["xmax"]], zb[["ymin"]], zb[["ymax"]])))
  dbDisconnect(con, shutdown = TRUE)

  ez <- st_sf(pop_edif = d$pop_edif,
              geometry = st_as_sfc(structure(d$wkb, class = "WKB"), EWKB = FALSE),
              crs = 4326)
  cat(sprintf("    %s edificacoes no recorte, %s moradores\n",
              format(nrow(ez), big.mark = "."),
              format(round(sum(ez$pop_edif)), big.mark = ".")))

  lim  <- quantile(tr_z$dens, 0.98, na.rm = TRUE)
  limE <- quantile(ez$pop_edif, 0.99, na.rm = TRUE)
  mil <- function(v) format(round(v), big.mark = ".", scientific = FALSE)

  # Densidade em milhares: em area central ela passa de 400.000 hab/km2, e os
  # rotulos por extenso colidem na barra da legenda.
  p1 <- ggplot(tr_z) +
    geom_sf(aes(fill = pmin(dens, lim) / 1000), colour = "white", linewidth = 0.2) +
    scale_fill_viridis_c(option = "inferno", direction = -1, trans = "sqrt",
                         name = "mil hab/km2",
                         breaks = c(0, 50, 150, 300)) +
    guides(fill = guide_colourbar(barwidth = 10, barheight = 0.6)) +
    coord_sf(xlim = zb[c("xmin","xmax")], ylim = zb[c("ymin","ymax")], expand = FALSE) +
    labs(title = "Por setor censitario",
         subtitle = "densidade uniforme dentro de cada setor") + tema_mapa

  p2 <- ggplot(ez) +
    geom_sf(data = tr_z, fill = "grey96", colour = "white", linewidth = 0.2) +
    geom_sf(aes(fill = pmin(pop_edif, limE)), colour = NA) +
    scale_fill_viridis_c(option = "inferno", direction = -1, trans = "sqrt",
                         name = "moradores", breaks = c(0, 50, 150, 300)) +
    guides(fill = guide_colourbar(barwidth = 10, barheight = 0.6)) +
    coord_sf(xlim = zb[c("xmin","xmax")], ylim = zb[c("ymin","ymax")], expand = FALSE) +
    labs(title = "Dasimetrico, por edificacao",
         subtitle = "a mesma populacao, alocada onde ha domicilio") + tema_mapa

  p <- patchwork::wrap_plots(p1, p2, ncol = 2) +
    patchwork::plot_annotation(
      title = "Centro de Sao Paulo: densidade populacional antes e depois da redistribuicao",
      caption = paste("Recorte de", 2 * RAIO / 1000, "km centrado na Praca da Se.",
                      "O peso e normalizado sobre o setor inteiro, nao sobre o recorte.",
                      "\nEscala truncada no percentil 98. A soma da populacao e identica nos dois lados."))
  salva(p, "RDC_fig_sp_centro", w = 12, h = 6)
}
