# Diagnostico T2, terceira rodada. Reabre a ADR 0001.
#
# Achado ate aqui: num predio vertical todas as unidades compartilham uma
# unica coordenada CNEFE (o portao). O IBGE reparte a torre em varios setores,
# mas geometricamente os pontos estao empilhados. Geometria nao separa.
#
# O COD_SETOR do CNEFE sabe separar - foi o proprio IBGE que atribuiu. A ADR
# 0001 o descartou porque usa a malha preliminar, que divergia em 12.5% dos
# setores de Holambra.
#
# Pergunta: em Sao Paulo, qual a taxa de casamento do COD_SETOR do CNEFE com a
# malha definitiva? Se for alta, a regra certa e usar o codigo quando ele
# existe na malha e cair para geometria so quando nao existe.

source("R/00_utils.R")
suppressMessages(library(duckdb))

CODE <- "3550308"
csv <- cnefe_fetch(CODE)
truth <- tracts_truth(CODE)

con <- duck()
X <- function(s, ...) dbExecute(con, sprintf(s, ...))
Q <- function(s, ...) dbGetQuery(con, sprintf(s, ...))

X("CREATE TABLE cn AS
   SELECT regexp_replace(COD_SETOR, '[^0-9]+$', '') AS setor_cnefe,
          TRY_CAST(COD_ESPECIE AS INTEGER) especie
   FROM read_csv('%s', delim=';', header=true, all_varchar=true, ignore_errors=true)", csv)

X("CREATE TABLE def AS SELECT * FROM (VALUES %s) t(setor_id, dom_oficial)",
  paste(sprintf("('%s',%d)", truth$setor_id, as.integer(truth$dom_particular)),
        collapse = ","))

cat("== taxa de casamento COD_SETOR do CNEFE x malha definitiva ==\n")
print(Q("SELECT
    count(*) enderecos,
    count(DISTINCT setor_cnefe) setores_cnefe,
    sum(CASE WHEN d.setor_id IS NOT NULL THEN 1 ELSE 0 END) casam,
    round(100.0*sum(CASE WHEN d.setor_id IS NOT NULL THEN 1 ELSE 0 END)/count(*),2) pct
  FROM cn LEFT JOIN def d ON d.setor_id = cn.setor_cnefe"))

cat("\n== e considerando so domicilio particular ==\n")
print(Q("SELECT
    count(*) dom,
    sum(CASE WHEN d.setor_id IS NOT NULL THEN 1 ELSE 0 END) casam,
    round(100.0*sum(CASE WHEN d.setor_id IS NOT NULL THEN 1 ELSE 0 END)/count(*),2) pct
  FROM cn LEFT JOIN def d ON d.setor_id = cn.setor_cnefe
  WHERE cn.especie = 1"))

cat("\n== o teste decisivo: contagem por COD_SETOR bate com V0003? ==\n")
print(Q("
  WITH x AS (
    SELECT setor_cnefe, count(*) n_cnefe FROM cn WHERE especie = 1 GROUP BY 1
  )
  SELECT
    count(*) setores_casados,
    sum(CASE WHEN x.n_cnefe = d.dom_oficial THEN 1 ELSE 0 END) exatos,
    round(100.0*sum(CASE WHEN x.n_cnefe = d.dom_oficial THEN 1 ELSE 0 END)/count(*),2) pct_exatos,
    sum(abs(x.n_cnefe - d.dom_oficial)) erro_absoluto_total
  FROM x JOIN def d ON d.setor_id = x.setor_cnefe"))

cat("\n== o condominio problematico, pelo COD_SETOR do CNEFE ==\n")
print(Q("
  SELECT cn.setor_cnefe, count(*) n_cnefe, d.dom_oficial
  FROM cn LEFT JOIN def d ON d.setor_id = cn.setor_cnefe
  WHERE cn.especie = 1 AND cn.setor_cnefe IN
    ('355030816000269','355030816000270','355030816000271','355030816000272')
  GROUP BY 1,3 ORDER BY 1"))

dbDisconnect(con, shutdown = TRUE)
