# 2. Reter só edificação residencial no arquivo publicado

Data: 2026-07-30

## Status

Aceito

## Contexto

O plano original mandava não descartar polígono nenhum, para que `peso_vol`
(área × altura) existisse para todas as edificações. Isso levava a números
ruins: 71.990 polígonos em Holambra para 5.964 domicílios, e ~4,9M polígonos em
São Paulo. A maioria é estufa, galpão e anexo rural.

Duas medições mudaram o quadro:

1. **`subtype` do Overture é NULL em 99,3% das edificações.** Só o que vem do
   OSM tem atributo; footprint derivado de ML não tem nada. Não dá para
   identificar "estufa" pelo dado do Overture.
2. **O CNEFE é o frame de endereços do próprio Censo.** Em Holambra,
   `censobr` V0003 = 5.964 = CNEFE espécie 1, e V0004 = 14 = espécie 2.
   Casamento exato.

A segunda medição é a que decide. Se o CNEFE enumera o universo censitário
completo, então polígono sem ponto CNEFE **não contém domicílio por
construção** — não é incerteza, é medida. O único erro residual é
geocodificação, capturado pela taxa de órfãos.

## Alternativas consideradas

- **Manter tudo e deixar o usuário filtrar.** Arquivo ~4x maior sem informação
  adicional real, e `peso_vol` distribuindo população em estufa por default —
  um default errado é pior que ausência de dado.
- **Publicar os não-residenciais num asset `_nres` separado.** Preservaria a
  informação de estabelecimento a custo baixo (1.418 linhas em Holambra).
  Levantado explicitamente e recusado, em favor da simplicidade de um arquivo
  por município.

## Decisão

O arquivo publicado retém edificação com `n_dom > 0` ou `n_col > 0`. Todo o
resto é descartado.

Edificação retida mantém `n_nres`, então uso misto segue identificável. O que
sai é o *puramente* não-residencial.

## Consequências

- Holambra: 12.945 → 3.695 linhas retidas. São Paulo esperado ~4,9M → ~1,5M.
- `peso_vol` passa a ser calculado só sobre o conjunto residencial. As duas
  colunas continuam distintas (domicílios vs área×altura entre residências), mas
  param de divergir por causa de galpão.
- **Irreversível sem reprocessar o Brasil inteiro** (8-16h). Se surgir demanda
  por dado de estabelecimento ou emprego, o custo é uma passada completa nova.
- A regra de corte por área mínima (`< 20 m²`) do plano original deixa de
  existir: edificação retida tem endereço, então barraco de 15 m² fica.
