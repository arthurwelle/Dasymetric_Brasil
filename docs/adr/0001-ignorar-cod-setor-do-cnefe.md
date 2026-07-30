# 1. Ignorar COD_SETOR do CNEFE e atribuir setor por point-in-polygon

Data: 2026-07-30

## Status

**Superada pela [ADR 0006](0006-setor-do-cnefe-com-fallback-geometrico.md)**
em 2026-07-30.

O diagnóstico desta ADR continua correto: os códigos do CNEFE são da malha
preliminar e não podem ser usados como chave cega. A **conclusão** estava
errada. Descartar o código por inteiro custou caro: em área vertical todas as
unidades de uma torre compartilham uma única coordenada, então a geometria não
consegue separar os setores em que o IBGE repartiu o prédio — e o código do
CNEFE consegue, porque foi o próprio IBGE que o atribuiu.

Medido em São Paulo: 97% dos códigos do CNEFE existem na malha definitiva, e
entre os setores casados **99,33% batem exatamente com V0003**. A regra certa é
usar o código quando ele é válido e cair para geometria quando não é.

## Contexto

O CNEFE 2022 traz `COD_SETOR` em cada endereço. O caminho óbvio seria joinar por
esse código: é barato, exato e não depende de geometria.

Ao comparar os códigos de Holambra, eles não batem com a malha do `geobr`:

```
só no geobr/censobr: ...046 ...049 ...050 ...051
só no CNEFE:         ...024 ...037 ...038 ...045
```

4 de 32 setores, **12,5%**. O CNEFE foi publicado em 2024-05 com códigos
preliminares (sufixo `P`); `geobr` e `censobr` carregam a malha definitiva, onde
setores foram renumerados.

Verificação decisiva: o `censobr` contém **4/4** dos códigos do `geobr` e **0/4**
dos do CNEFE. Como é contra o `censobr` que o usuário final vai joinar sua
variável censitária, é a malha definitiva que manda.

## Alternativas consideradas

- **Usar a malha preliminar em todo o pipeline.** Casaria o CNEFE perfeitamente,
  mas o produto ficaria injoinável com `censobr`/`geobr` — ou seja, inútil para
  o caso de uso que motiva o projeto.
- **Construir um crosswalk preliminar→definitiva.** O IBGE não publica um que
  tenhamos encontrado. Reconstruir por sobreposição geométrica é exatamente o
  point-in-polygon que a opção escolhida já faz, só que com um passo a mais e um
  artefato a manter.

## Decisão

O `COD_SETOR` do CNEFE é descartado. O `setor_id` de **ponto e edificação** sai
de point-in-polygon contra a malha definitiva.

## Consequências

- O pipeline passa a depender de geometria de setor para toda atribuição, o que
  custa um join espacial a mais por município.
- Ganha-se coerência garantida com `censobr`: o `setor_id` do arquivo é o mesmo
  contra o qual o usuário vai joinar, por construção.
- Surge a possibilidade de restringir o match por proximidade ao mesmo setor
  (ver ADR 0003), que só existe porque o ponto tem setor geométrico próprio.
- 14 pontos de Holambra caem fora de qualquer setor da malha definitiva e nunca
  casam. É o piso de cobertura, e é medido.
