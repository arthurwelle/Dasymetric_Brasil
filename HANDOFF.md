# Estado do projeto — retomar daqui

Atualizado: 2026-07-30, com T1, T2 e T3 fechados na configuracao final.

## Onde está

| etapa | estado |
|---|---|
| Passo 0 (probes de ambiente) | ✅ 3 incógnitas resolvidas + 3 armadilhas achadas |
| T1 Holambra (corretude) | ✅ **passa** — 98,54%, 15 setores exatos, 0 GRAVES |
| Calibração do raio | ✅ 30m sem restrição de setor, medido em Holambra e SP |
| T2 São Paulo (escala) | ✅ **passa** — 491s, 105 MB, 91,1% dos setores exatos ou ≤5% |
| T3 Altamira (falha rural) | ✅ **passa** — expõe rural 69,38% vs urbano 99,73% |
| Pacote R `dasybr` | ✅ **`R CMD check` limpo** — 0 errors, 0 warnings, 1 note ambiental |
| Run nacional | ⬜ script pronto, não rodado |
| Publicação | ⬜ script pronto, precisa do `gh` CLI (não instalado aqui) |

## Primeiro comando ao voltar

**Tudo o que podia ser validado nesta máquina foi validado.** O que resta é o
run nacional, que precisa da máquina Linux:

```bash
# copiar o projeto para a Linux, depois:
Rscript scripts/run_nacional.R --workers 6
```

## Resultados de T1 e T2

```
T1 Holambra   3.709 predios / 3.736 linhas   0,24 MB    26s
              cobertura 98,54%  |  15 exatos, 10 ate 5%, 7 divergentes
              0 setores GRAVES  |  94,1% do setor veio do CNEFE

T2 Sao Paulo  1.299.657 predios / 1.523.786 linhas   105 MB   491s
              cobertura 99,80%  |  23.125 exatos, 1.735 ate 5%, 2.096 divergentes
              32 setores GRAVES  |  97,0% do setor veio do CNEFE
              RAM 5,9 GB (o R nunca materializa feicao)

T3 Altamira  32.183 predios / 32.774 linhas   1,77 MB   30s
              cobertura 93,77%  |  148 exatos, 81 ate 5%
              35 setores GRAVES  |  79,6% do setor veio do CNEFE
              urbano 99,73%  x  rural 69,38%   <- limite do Overture, nao do pipeline
```

Configuracao final: raio 30 m **sem** restricao de setor, `setor_id` do CNEFE
com fallback geometrico, celula (edificacao x setor).

Contrato de leitura em SP: erro máximo da soma dos pesos **3,55e-15**, 31
setores com `peso_dom = NA` explícito, zero `NaN`, classe `sf`.

Verificação end-to-end com população real do `censobr`, conservação exata:

```
Holambra      15.094 moradores redistribuidos   erro relativo 0,00e+00
Sao Paulo  11.439.278 moradores                 erro relativo 0,00e+00
Altamira      124.815 moradores                 erro relativo 0,00e+00
```

A edificacao mais populosa de SP tem **2.281 moradores e atravessa 4 setores** —
o condominio do diagnostico, funcionando. Com o esquema de um `setor_id` por
edificacao ela apareceria com ~570 e 1.700 pessoas sumiriam do mapa.

Suite `testthat`: 49 assercoes, zero falhas. `R CMD check`: 0 errors, 0
warnings, 1 note ambiental. Teste de conflito com `terra`: passa.

## As três correções grandes desta sessão

### 1. Join espacial travava São Paulo (ADR 0005)

Pré-filtros de bbox que escrevi "para ajudar" impediam o DuckDB de reconhecer o
operador `SPATIAL_JOIN`, derrubando o plano para IEJoin. Invisível em Holambra,
travava SP por mais de uma hora. **A correção foi apagar código.**
`match_pip`: 2,2s → 0,0s em Holambra; de "nunca termina" para 8,1s em SP.

Não reintroduzir pré-filtro de bbox nesses joins.

### 2. Atribuição de setor por geometria estava errada (ADR 0006)

T2 revelou 19.218 setores divergindo e 423 perdendo população. Três hipóteses
foram medidas e refutadas (rid duplicado, vazamento entre setores, malha
sobreposta). A causa: **num prédio vertical todas as unidades compartilham uma
coordenada CNEFE** (o portão), e o IBGE reparte a torre em vários setores.
Geometria não separa.

Correção: `setor_id` vem do `COD_SETOR` do CNEFE quando o código existe na malha
definitiva (97% em SP, 99,33% batendo exato com V0003), com fallback geométrico.
E a unidade de linha passou a ser a **célula (edificação × setor)**.

Efeito: setores exatos ou dentro de 5% foram de **27,5% para 86,4%** em SP.

### 3. A restrição de mesmo setor virou custo puro (ADR 0003 revertida)

A ADR 0003, escrita nesta mesma sessão, restringia o match por proximidade a
prédios do mesmo setor, argumentando que errar o setor corromperia o join
censitário. Verdade — enquanto o setor vinha da edificação. Com a ADR 0006 o
setor passou a vir do CNEFE e viajar com o ponto, então `sum(n_dom)` por setor
ficou idêntico nas duas políticas e o benefício evaporou.

Medido em São Paulo (amostra de 505.856 domicílios), a restrição custava
**1,25 pp** de cobertura. Desligada.

Efeito em SP: cobertura 98,57% → **99,80%**, setores GRAVES 113 → **32**,
setores exatos 18.573 → **23.125**. Custa 44% mais tempo (342s → 491s).

## Próximos passos

1. **Run nacional**, na máquina Linux (32 GB, >100 GB, R+DuckDB):
   ```bash
   Rscript scripts/run_nacional.R --workers 6
   ```
   Retomável: município já processado com o release corrente é pulado.
3. **Publicar**: instalar `gh`, `gh auth login`, depois
   `Rscript scripts/publish.R --repo usuario/dasybr`. Ativar a integração Zenodo
   antes da primeira Release para ganhar DOI.

## Como verificar que continua funcionando

```bash
Rscript scripts/verifica_e2e.R          # redistribui populacao real, confere conservacao
Rscript scripts/test_terra_conflito.R   # sf sobrevive a terra carregado antes
Rscript -e 'devtools::check("dasybr")'  # 0 errors, 0 warnings, 1 note ambiental
```

`verifica_e2e.R` é o teste que vale mais: lê os três parquet pelo mesmo caminho
que o pacote usa, junta população real do `censobr`, redistribui com
`dasy_allocate()` e falha se a soma não se conservar.

## Estimativa do run nacional (medida, não chutada)

Custo por município com os setores da UF pré-carregados: **1,15 s** de custo fixo
mais 3,1e-04 s por linha. Domicílios particulares no Brasil pelo `censobr`:
**90.600.065**.

| | valor |
|---|---|
| linhas estimadas | 38 a 54 milhões (central ~45 M) |
| **tamanho total** | **2,1 a 3,4 GB** (central ~2,9 GB) |
| CPU total | 5,1 a 6,5 h |
| processamento com 4 workers | ~1,4 h |
| staging do Overture (27 UFs, rede) | ~2,4 h |
| download do CNEFE (paralelo entre workers) | ~1 h |
| **relógio, nesta máquina** | **~4 a 6 h** |

O gargalo é rede, não CPU. Pico de disco ~8 GB, contra 21,6 GB livres em C:.

### Duas otimizações aplicadas

1. **CNEFE apagado após processar cada município** (`limpar_cnefe = TRUE`). Sem
   isso o cadastro do país acumula ~11 GB e o pico ia a ~19 GB, perto demais do
   limite da máquina. Esta é a que importa.
2. **Conexão DuckDB reusada por worker** (`con =`, com `CREATE OR REPLACE` em
   todas as tabelas). Medido: ganho de **3%**, não os 50% que eu havia estimado.
   A estimativa errada vinha de ajustar o modelo aos testes standalone, que
   chamam `geobr` por município; o `run_nacional.R` nunca pagou esse custo,
   porque já recebia os setores prontos por UF.

## Em disco (não refazer)

```
DATA/staging/muni_3519055.parquet     1,7 MB
DATA/staging/muni_3550308.parquet     491 MB
DATA/staging/muni_1500602.parquet     26 MB
DATA/out/1500602.parquet              1,77 MB   ✅
DATA/cnefe/3519055 + 3550308 + 1500602   ~1,1 GB
DATA/out/3519055.parquet              0,24 MB   ✅
DATA/out/3550308.parquet              101 MB    ✅
DATA/tmp/t1_*.rds, t2_*.rds                     build + validacao
DATA/tmp/*.log                                  logs das rodadas
```

Caches de `geobr` e `censobr` ficam no diretório de usuário do R e sobrevivem.
`DATA/` está no `.gitignore`.

## Decisões travadas

[docs/adr/](docs/adr/), uma por decisão, com o que foi medido:

- **0001** — ignorar `COD_SETOR` do CNEFE · **superada pela 0006**
- **0002** — reter só edificação residencial
- **0003** — match por proximidade restrito ao mesmo setor · revisada pela 0006
- **0004** — área e distância em UTM local, **nunca** `ST_Area_Spheroid`
- **0005** — predicado espacial sozinho no join
- **0006** — setor do CNEFE com fallback geométrico, célula (edificação × setor)

Glossário em [CONTEXT.md](CONTEXT.md). Números medidos em [README.md](README.md).

`plan.txt` é o plano original e está superado em vários pontos. Registro
histórico, não especificação.

## Armadilhas que vão te morder de novo

- **Pré-filtro de bbox em join espacial derruba o `SPATIAL_JOIN`.** Parece
  otimização, é o contrário.
- **`ST_Area_Spheroid` erra 26%** e `ST_Transform` sem `always_xy := true` erra
  8%. Nenhum avisa: devolvem número plausível.
- **Peso é da célula, não da edificação.** Somar `peso_dom` de uma torre
  repartida dá 4,0. Multiplica pela variável do setor primeiro, agrega depois.
- **`geobr` devolve `code_tract` como `numeric`** — virar texto com
  `format(scientific = FALSE)`.
- **GDAL 3.10.1 não tem driver Parquet**: nunca `st_read()` no GeoParquet.
- **`curl` do Git Bash falha no FTP do IBGE** (exit 60); o R baixa normal com
  `download.file(method = "libcurl")`.
- **R em background usa buffer de bloco no stderr** — sem saída até terminar não
  é travamento. Rodar com `nohup ... > log 2>&1` e acompanhar o log.
