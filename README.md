# Dados dasimétricos de edificações — Brasil

Pipeline que gera, para cada município brasileiro, um GeoParquet de edificações
residenciais com os numeradores necessários para redistribuir variáveis do Censo
2022 do setor censitário para a edificação. Mais o pacote R `dasybr`, que
entrega isso como objeto `sf`.

**Fontes:** Overture Maps (footprints) · CNEFE 2022 do IBGE (endereços e
espécie) · malha de setores definitiva 2022 (`geobr`) · agregados por setor
(`censobr`, usado como ground truth).

Glossário do domínio em [CONTEXT.md](CONTEXT.md). Decisões de arquitetura em
[docs/adr/](docs/adr/).

## Como rodar

```bash
# Passo 0 - verificacoes de ambiente (uma vez)
Rscript scripts/00_probe_write.R     # GeoParquet, quantizacao, ZSTD
Rscript scripts/00b_probe_size.R     # alavancas de tamanho em dado real
Rscript scripts/00c_probe_area.R     # armadilhas de geodesia do DuckDB

# Testes, em ordem crescente de dificuldade
Rscript scripts/t1_holambra.R        # corretude   (3519055)
Rscript scripts/t2_saopaulo.R        # escala      (3550308)
Rscript scripts/t3_altamira.R        # falha rural (1500602)

# Calibracao do raio de match, em qualquer municipio
Rscript scripts/calib_raio.R 3550308 --amostra 0.1

# Verificacao end-to-end: redistribui populacao real e confere a conservacao
Rscript scripts/verifica_e2e.R
Rscript scripts/test_terra_conflito.R

# Run nacional (rodar na maquina com mais RAM/disco)
Rscript scripts/run_nacional.R --workers 6
Rscript scripts/run_nacional.R 35 31           # so algumas UFs

# Publicacao
Rscript scripts/publish.R --repo usuario/dasybr
```

## O que o pipeline faz

```
malha de setores 2022 (geobr, definitiva)
        │
        ├─ bbox ──► Overture Maps no S3 ──► staging local
        │                                      │
        │           ST_PointOnSurface ─────────┤ mantem so predio do municipio
        │                                      │
CNEFE 2022 do municipio ──► pontos             │
        │                                      │
        ├─ COD_SETOR valido na malha? ─────────┤ setor do ponto
        │    sim (97%) -> usa o codigo         │   <- ADR 0006
        │    nao  (3%) -> usa a geometria      │
                                               │
                        point-in-polygon ──────┤ casa ponto a predio
                        vizinho mais proximo ──┤ 30m, sem restricao de setor
                                               │
                    celula (edificacao x setor)┤ agrega por (predio, setor)
                        retencao residencial ──┤ n_dom>0 ou n_col>0
                                               │
                                               ▼
                              NNNNNNN.parquet (GeoParquet ZSTD)
                                               │
                        validacao ◄────────────┤ sum(n_dom) vs V0003
                                                 do censobr
```

## Esquema do arquivo

Uma linha por **célula (edificação × setor)** residencial retida. Uma torre
repartida pelo IBGE em quatro setores gera quatro linhas de mesma geometria.

| coluna | tipo | o que é |
|---|---|---|
| `id` | string | GERS id do Overture |
| `setor_id` | string(15) | código do setor, malha definitiva |
| | | **a chave é `(id, setor_id)`** — ver célula em CONTEXT.md |
| `n_dom` | uint16 | domicílios particulares do CNEFE (espécie 1) |
| `n_col` | uint16 | domicílios coletivos (espécie 2) |
| `n_nres` | uint16 | endereços não-residenciais na mesma edificação → uso misto |
| `area_m2` | float32 | área do footprint, em UTM local |
| `height` | float32 | nullable, existe em ~2,7% do país |
| `num_floors` | uint8 | nullable |
| `geometry` | polygon | EPSG:4326, coordenadas quantizadas a ~11 cm |

**O arquivo guarda numeradores, não pesos.** O peso é derivado na leitura, o que
faz a soma dar exatamente 1 dentro do setor por construção, e faz `n_dom`
comprimir muito melhor que um float normalizado.

## Números medidos

Tudo abaixo foi medido nesta base, não estimado.

| | valor |
|---|---|
| Overture release | `2026-06-17.0` |
| edificações no Brasil | 148.105.846 |
| com `height` | 3.988.095 (**2,7%**) — 42% em SP capital, 0,4% em Holambra |
| `subtype` preenchido | **0,7%** — só o que vem do OSM |
| vértices por edificação | 5,56 (Holambra), 7,33 (SP) — já é retângulo |
| custo de query no S3 | **~150s fixo**, independente do bbox |
| tamanho final | 49,2 bytes/edificação com `ST_ReducePrecision(1e-6)` + ZSTD-19 |
| CNEFE com coordenada | 100%, sendo 99% em `NV_GEO_COORD=1` |
| CNEFE vs `censobr` | 5.964 = V0003 e 14 = V0004, **exato** |
| ponto CNEFE dentro do polígono | **8,9%** — a coordenada é do lote, não do telhado |
| distância mediana ponto→polígono | 5,6 m |
| cobertura com raio 30m | **98,54%** Holambra, **99,78%** São Paulo (amostra) |
| `COD_SETOR` do CNEFE que existe na malha definitiva | **97,0%** em SP |
| setores em que a contagem do CNEFE bate exatamente com V0003 | **99,33%** dos casados |
| custo da célula (edificação × setor) | +0,8% de linhas em Holambra, **+18% em SP** |
| ganho marginal do raio em SP | 22,4 pp (5→10m) · 2,2 pp (15→20m) · 1,3 pp (20→30m) · 0,7 pp (30→50m) |
| custo da restrição de mesmo setor | 1,25 pp em SP, 0,6 pp em Holambra — desligada |
| Altamira-PA, cobertura urbano vs rural | **99,73% vs 69,38%** — o Overture não tem footprint rural |

## Resultado dos tres testes

Configuracao final: raio 30 m sem restricao de setor, `setor_id` do CNEFE com
fallback geometrico, celula (edificacao x setor).

| | Holambra | Sao Paulo | Altamira |
|---|---|---|---|
| predios / linhas | 3.709 / 3.736 | 1.299.657 / 1.523.786 | 32.183 / 32.774 |
| arquivo | 0,24 MB | 105 MB | 1,77 MB |
| tempo | 26 s | 491 s | 30 s |
| **cobertura vs V0003** | **98,54%** | **99,80%** | **93,77%** |
| orfaos que sao domicilio | 1,46% | 0,20% | 6,23% |
| setores exatos | 15 / 32 | 23.125 / 27.301 | 148 / 395 |
| exatos ou ate 5% | 25 / 32 | **91,1%** | 229 / 395 |
| **setores GRAVES** (perdem populacao) | **0** | 32 | 35 |
| setor vindo do CNEFE | 94,1% | 97,0% | 79,6% |

O contraste entre os tres e o proprio resultado: o produto e muito bom em area
urbana consolidada, bom em cidade pequena, e limitado em area rural — onde o
Overture simplesmente nao tem o footprint.

## Armadilhas que custaram tempo

Documentadas para não serem "simplificadas" de volta:

- **Pré-filtro de bbox em join espacial é pessimização, não otimização.** O
  DuckDB tem `SPATIAL_JOIN` nativo, mas só o reconhece quando o predicado
  espacial está sozinho no `ON`. Acrescentar `BETWEEN` de bounding box derruba
  o plano para IEJoin — invisível em município pequeno, trava São Paulo. Custou
  uma hora de execução até ser diagnosticado. Ver
  [ADR 0005](docs/adr/0005-predicado-espacial-sozinho-no-join.md).
- **`ST_Area_Spheroid` erra 26%** e `ST_Transform` sem `always_xy := true` erra
  8% — ambos leem as coordenadas como (lat, lon). Nenhum dos dois avisa: devolvem
  um número plausível. Ver [ADR 0004](docs/adr/0004-metrica-em-utm-local.md).
- **Geometria não separa os setores de um prédio vertical.** Todas as unidades de
  uma torre têm a mesma coordenada CNEFE (o portão), e o IBGE reparte a torre em
  vários setores por bloco. Atribuir setor por point-in-polygon dava 857
  domicílios a um setor de 216 e esvaziava os três vizinhos. Só o `COD_SETOR` do
  CNEFE separa. Ver [ADR 0006](docs/adr/0006-setor-do-cnefe-com-fallback-geometrico.md).
- **O `COD_SETOR` do CNEFE não serve como chave cega** — é da malha preliminar e
  ~3% dos códigos não existem na definitiva. Serve como *fonte de atribuição*,
  validado contra a malha. Ver [ADR 0001](docs/adr/0001-ignorar-cod-setor-do-cnefe.md)
  (superada).
- **Peso não é propriedade da edificação, é da célula.** Somar `peso_dom` das
  quatro linhas de uma torre dá 4,0. Multiplica-se pela variável do setor
  primeiro, agrega por `id` depois — é o que `dasy_allocate()` faz.
- **`geobr` devolve `code_tract` como `numeric`** — tem que virar texto com
  `format(scientific = FALSE)` antes de qualquer join.
- **O GDAL 3.10.1 não traz driver Parquet**, então nem o pipeline nem o pacote R
  podem usar `st_read()` no GeoParquet. A leitura é `arrow` + `st_as_sfc` no WKB.
- **O certificado do FTP do IBGE não é aceito pelo `curl` do Git Bash** (exit 60),
  mas o R baixa sem problema com `download.file(method = "libcurl")`.

## Estrutura

```
R/00_utils.R          constantes, download CNEFE, setores, conexao DuckDB
R/01_build_muni.R     o pipeline de um municipio
R/02_validate.R       validacao contra V0003/V0004 e relatorio
scripts/              probes do passo 0, testes T1-T3, run nacional, publish
dasybr/               o pacote R
docs/adr/             decisoes de arquitetura
DATA/                 staging, cnefe, out (nao versionado)
```
