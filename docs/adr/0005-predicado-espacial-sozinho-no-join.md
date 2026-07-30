# 5. Deixar o predicado espacial sozinho na condição do join

Data: 2026-07-30

## Status

Aceito

## Contexto

O pipeline tem quatro joins espaciais: setor da edificação, setor do ponto
CNEFE, point-in-polygon ponto→edificação e vizinho mais próximo.

Todos foram escritos com um pré-filtro manual de bounding box, na crença de que
ajudariam o otimizador a evitar comparar geometria contra geometria:

```sql
FROM c JOIN b
  ON c.lon BETWEEN b.bxmin AND b.bxmax
 AND c.lat BETWEEN b.bymin AND b.bymax
 AND ST_Within(c.pt, b.geometry)
```

Em Holambra (7,4 mil pontos × 13 mil edificações) o pipeline roda em 24 s e nada
chama atenção. Em São Paulo (4 milhões × 4,9 milhões) rodou **mais de uma hora
de relógio e 3,2 CPU-horas sem terminar**, com RAM estável em 4,3 GB — ou seja,
não era pressão de memória, era plano de execução.

A instrumentação de tempo por etapa apontou o `match_pip` como responsável por
62,9% do tempo mesmo em Holambra. O `EXPLAIN` mostrou a causa: o DuckDB tem um
operador **`SPATIAL_JOIN`** nativo, e ele só é reconhecido quando o predicado
espacial está sozinho na condição. Com as comparações de range junto, o plano
cai para IEJoin, que é quadrático no pior caso.

O pré-filtro que deveria acelerar era exatamente o que impedia a aceleração.

## Decisão

Nos joins espaciais, a condição do `ON` contém **apenas** o predicado espacial
(`ST_Within`, `ST_DWithin`), mais chaves de igualdade quando fizerem parte da
semântica — como a restrição de mesmo setor da ADR 0003.

Nenhum pré-filtro manual de bounding box.

Corolário: a geometria comparada tem que ser uma **coluna**, não uma expressão.
Por isso o ponto CNEFE é materializado numa tabela intermediária antes do join,
em vez de `ST_Point(lon, lat)` inline.

## Consequências

- `match_pip` em Holambra: 2,2 s → 0,0 s, com resultado idêntico
  (3.695 linhas retidas, 97,90% de cobertura, mesmos 656 casamentos por
  point-in-polygon e 6.542 por proximidade).
- As colunas `bxmin/bymin/bxmax/bymax` e `uxmin/uymin/uxmax/uymax` da tabela de
  edificações deixaram de ser usadas nos joins. Ainda são calculadas; podem ser
  removidas numa limpeza futura.
- **Risco de regressão:** adicionar pré-filtro de bbox parece uma otimização
  óbvia e é o que muita documentação de PostGIS antiga recomenda. Aqui é o
  oposto: derruba o plano e o custo só aparece em município grande, muito depois
  de os testes pequenos passarem. Daí este ADR existir.
- Vale reconferir com `EXPLAIN` que `SPATIAL_JOIN` aparece no plano sempre que
  esses joins forem mexidos.
