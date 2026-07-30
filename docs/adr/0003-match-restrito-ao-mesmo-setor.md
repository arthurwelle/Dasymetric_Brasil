# 3. Restringir o match por proximidade ao mesmo setor

Data: 2026-07-30

## Status

**Parcialmente revertida** em 2026-07-30. O raio de 30 m continua valendo e foi
reconfirmado em São Paulo. A **restrição de mesmo setor foi desligada**
(`same_setor = FALSE` por default).

O motivo dado abaixo — "errar o setor corrompe o join censitário" — deixou de
existir com a [ADR 0006](0006-setor-do-cnefe-com-fallback-geometrico.md): o
setor passou a vir do `COD_SETOR` do CNEFE e **viaja com o ponto**, não com a
edificação. Casar um ponto a um prédio vizinho não muda mais o setor do
domicílio, e `sum(n_dom)` por setor é idêntico nas duas políticas.

Sem esse benefício, restou só o custo, medido:

| raio | livre | mesmo setor | custo |
|------|-------|-------------|-------|
| 15 m | 97,89% | 94,98% | 2,91 pp |
| 20 m | 99,21% | 97,19% | 2,02 pp |
| **30 m** | **99,78%** | 98,53% | **1,25 pp** |
| 50 m | 99,98% | 99,27% | 0,71 pp |

(São Paulo, amostra de 505.856 domicílios. Em Holambra o custo era 0,6 pp.)

Efeito de desligar, em Holambra: cobertura 97,90% → **98,54%**, órfãos 2,68% →
1,93%, setores exatos 10 → **15**. E `match_near` ficou mais rápido.

O único efeito colateral é espacial e limitado: um domicílio pode ficar num
prédio a até `radius_m` metros do seu.

### Confirmação do raio

A curva de São Paulo confirma 30 m como o ponto de inflexão. Ganho marginal:
43,66 pp (0→5 m), 22,41 pp (5→10 m), 6,54 pp (10→15 m), 2,21 pp (15→20 m),
1,34 pp (20→30 m), 0,74 pp (30→50 m).

---

_Texto original abaixo._

## Status original

Aceito

## Contexto

Só **8,9%** dos pontos CNEFE de Holambra caem dentro de algum polígono do
Overture, apesar de 99% terem coordenada em `NV_GEO_COORD = 1`. O diagnóstico
descartou deslocamento sistemático (vetor médio `dx = -0,19 m`,
`dy = -0,02 m`) e descartou ausência de cobertura (edificação que recebe
domicílio tem área mediana 147,8 m² contra 99,1 m² das demais).

O que sobra: a coordenada CNEFE de nível 1 aponta o **lote/entrada, não o
telhado**. Distância ao polígono mais próximo: p25 = 2,7 m, p50 = 5,6 m,
p75 = 9,1 m.

Ou seja, point-in-polygon estrito é insuficiente e o raio de proximidade é a
única alavanca de cobertura. Isso levanta a questão de para onde o ponto órfão
pode ir.

Curva medida em Holambra, cobertura de domicílios contra `V0003`:

| raio | livre | cruza setor | mesmo setor |
|------|-------|-------------|-------------|
| 15 m | 93,04% | 40 | 92,61% |
| 30 m | 98,54% | 63 | 97,90% |
| 50 m | 99,68% | 72 | 99,16% |
| 100 m | 99,95% | 73 | 99,53% |

## Decisão

O match por proximidade é restrito a edificações do **mesmo setor** do ponto.
Raio default de **30 m**.

O point-in-polygon da etapa 1 permanece **sem** restrição: se o ponto está
genuinamente dentro da edificação, o setor da edificação vence.

## Consequências

- Vazamento entre setores vai a zero, ao custo de ~0,6 pp de cobertura.
- Os dois erros não são equivalentes, e é isso que justifica a assimetria:
  errar a edificação **dentro** do setor só mexe na distribuição interna, que é
  justamente a grandeza sendo estimada. Errar o **setor** corrompe o join
  censitário, que é a promessa do produto.
- Depende de o ponto ter setor geométrico próprio, o que só existe por causa da
  ADR 0001.
- O raio de 30 m foi calibrado em município de baixa densidade. São Paulo pode
  pedir outro valor — a curva é remedida em T2 antes do run nacional.
