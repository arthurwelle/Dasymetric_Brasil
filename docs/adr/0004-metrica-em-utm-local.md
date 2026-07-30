# 4. Área e distância em UTM local, nunca em ST_Area_Spheroid

Data: 2026-07-30

## Status

Aceito

## Contexto

O plano original mandava usar `ST_Area_Spheroid()` do DuckDB para área, por ser
geodésico e dispensar escolha de projeção.

Testado contra o `sf` num polígono de referência:

| método | resultado | verdade |
|--------|-----------|---------|
| `ST_Area_Spheroid(g)` | **8.447,3 m²** | 11.412,4 m² (sf s2) |
| `ST_Area_Spheroid(ST_FlipCoordinates(g))` | 11.383,9 m² | |
| `ST_Area(ST_Transform(g, ..., always_xy := true))` UTM | **11.387,3 m²** | 11.387,3 m² (sf UTM) |

**`ST_Area_Spheroid` erra 26%** — lê as coordenadas como (lat, lon). O mesmo
vale para `ST_Transform` sem `always_xy := true`, que produziu distância 8%
errada (111,5 m contra 120,9 m).

Nenhum dos dois erra alto: não lança exceção, não emite aviso, devolve um número
plausível. Área de 8.447 m² parece perfeitamente razoável para quem não está
conferindo.

`ST_Distance_Spheroid` e `ST_Distance_Sphere` não resolvem o caso: só aceitam
POINT, e precisamos de distância ponto→polígono.

## Decisão

Toda métrica — área de footprint e distância do match por proximidade — sai de
uma **projeção UTM SIRGAS 2000 local ao município**
(`EPSG = 31960 + fuso`, fusos 18 a 25 no Brasil), transformada com
`always_xy := true` explícito.

`ST_Area_Spheroid` não é usado em lugar nenhum do pipeline.

## Consequências

- Uma projeção só serve área e distância, sem duas geodésias divergentes no
  mesmo arquivo.
- A geometria publicada continua em EPSG:4326; a UTM é interna.
- Custa uma coluna transformada a mais em memória por município. Em São Paulo
  isso é ~4,9M geometrias projetadas — medido em T2.
- **Risco de regressão:** `ST_Area_Spheroid(geometry)` parece mais simples e
  mais correto que projetar. Quem "simplificar" o código nessa direção quebra
  todas as áreas em 26% sem nenhum sinal de erro. Daí este ADR existir.
