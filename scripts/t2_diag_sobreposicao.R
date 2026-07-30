# Diagnostico T2, segunda rodada.
#
# A primeira refutou vazamento entre setores (2.21% via PIP, 0% via
# proximidade) e mostrou que os 857 domicilios do pior setor vieram TODOS do
# proprio setor. Logo o erro nao esta no match.
#
# Hipotese nova: em area vertical densa, setor censitario nao e particao do
# espaco 2D. O IBGE dimensiona setor por contagem de domicilios (~300); uma
# torre de 800 apartamentos precisa ser dividida em varios setores, e esses
# setores ocupam a MESMA pegada no chao. Geometricamente o ponto so cai num
# deles; os outros ficam vazios.
#
# Se for isso, os poligonos da malha se sobrepoem, ou os setores "GRAVES" sao
# geometricamente minusculos/coincidentes com vizinhos.

source("R/00_utils.R")
suppressMessages(library(sf))

CODE <- "3550308"
tr <- tracts_muni(CODE)
truth <- tracts_truth(CODE)

tr <- merge(tr, truth, by = "setor_id", all.x = TRUE)
tr$area_m2 <- as.numeric(sf::st_area(sf::st_transform(tr, 31983)))

cat("== setores de SP ==\n")
cat(sprintf("  n = %d\n", nrow(tr)))
cat(sprintf("  area mediana = %.0f m2 | minima = %.1f m2\n",
            median(tr$area_m2), min(tr$area_m2)))
cat(sprintf("  domicilios medianos por setor = %.0f\n",
            median(tr$dom_particular, na.rm = TRUE)))

cat("\n== a malha se sobrepoe? ==\n")
# Sobreposicao real (nao so toque de borda): area de interseccao > 1 m2
suppressWarnings({
  ov <- sf::st_overlaps(tr, sparse = TRUE)
})
n_ov <- lengths(ov)
cat(sprintf("  setores com sobreposicao topologica: %d de %d\n",
            sum(n_ov > 0), nrow(tr)))

if (sum(n_ov > 0) > 0) {
  idx <- which(n_ov > 0)[1:min(200, sum(n_ov > 0))]
  areas <- vapply(idx, function(i) {
    j <- ov[[i]]
    suppressWarnings({
      inter <- sf::st_intersection(sf::st_geometry(tr)[i], sf::st_union(sf::st_geometry(tr)[j]))
    })
    if (length(inter) == 0) return(0)
    sum(as.numeric(sf::st_area(sf::st_transform(inter, 31983))))
  }, numeric(1))
  cat(sprintf("  area de sobreposicao (amostra de %d): mediana %.0f m2, max %.0f m2\n",
              length(idx), median(areas), max(areas)))
}

cat("\n== o setor problematico e seus vizinhos geometricos ==\n")
alvo <- "355030816000270"
i <- which(tr$setor_id == alvo)
if (length(i) == 1) {
  viz <- unlist(sf::st_intersects(tr[i, ], tr))
  d <- sf::st_drop_geometry(tr[viz, c("setor_id", "dom_particular", "pop", "area_m2")])
  d$dom_por_m2 <- round(d$dom_particular / d$area_m2, 4)
  cat("  alvo e vizinhos que encostam nele:\n")
  print(d[order(-d$dom_por_m2), ], row.names = FALSE)
}

cat("\n== densidade: domicilios por m2 de setor ==\n")
tr$dens <- tr$dom_particular / tr$area_m2
cat("  distribuicao (domicilios/m2):\n")
print(round(quantile(tr$dens, c(.5, .9, .99, .999, 1), na.rm = TRUE), 4))
cat(sprintf("\n  setores com mais de 0.05 dom/m2 (predio vertical puro): %d\n",
            sum(tr$dens > 0.05, na.rm = TRUE)))
cat(sprintf("  setores com area < 2000 m2: %d\n", sum(tr$area_m2 < 2000)))

saveRDS(sf::st_drop_geometry(tr), file.path(DIR_TMP, "t2_setores_sp.rds"))
