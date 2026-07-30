# CONTEXT

Glossário do domínio dasimétrico. Só termos e o que eles significam neste
projeto — nada de decisão de implementação (essas vivem em `docs/adr/`).

## Setor censitário

Unidade territorial do Censo IBGE e o **denominador de toda normalização** deste
projeto. Identificado por `setor_id`, código de **15 dígitos como texto**.

Existem duas malhas de 2022 e elas não são intercambiáveis:

- **malha definitiva** — usada por `geobr` e `censobr`. É a canônica aqui.
- **malha preliminar** — usada pelo CNEFE 2022, códigos com sufixo `P`
  (`351905505000028P`). Diverge da definitiva em ~12% dos setores de Holambra.

Quando este projeto diz "setor", é sempre a **definitiva**: o `setor_id`
publicado é sempre um código que existe na malha definitiva.

O código do CNEFE é usado como *fonte de atribuição* — ele diz a que setor o
IBGE atribuiu cada endereço — mas só quando esse código existe na definitiva
(97% em São Paulo). Quando não existe, cai para o setor geométrico do ponto.

**Setor não é uma partição útil do espaço 2D.** A malha é uma partição válida do
plano, mas os domicílios não se distribuem nela pelo plano: num prédio vertical
o IBGE reparte a torre em vários setores por bloco ou andar, e todas as unidades
compartilham uma única coordenada CNEFE. Nenhuma operação espacial separa esses
setores.

## Edificação

Polígono de footprint vindo do Overture Maps, identificado pelo **GERS id**. Não
é sinônimo de domicílio: uma edificação pode conter zero, um ou muitos
domicílios. A maioria das edificações do Overture no Brasil não contém nenhum.

Uma edificação **pode pertencer a vários setores** — ver *célula*.

## Célula (edificação × setor)

A unidade de linha do arquivo publicado, e a unidade dasimétrica correta. Chave
`(id, setor_id)`.

Uma torre repartida pelo IBGE em quatro setores gera quatro células com a mesma
geometria e `n_dom` diferente. `area_m2` é rateada entre as células da mesma
edificação, proporcional a `n_dom + n_col`, para que `peso_vol` não conte a
mesma área em vários setores.

Custo medido: +0,8% de linhas em Holambra, **+18% em São Paulo**.

## Peso é relativo a um setor

Consequência da célula que vale enunciar sozinha: **peso não é propriedade da
edificação**, é da célula. Somar `peso_dom` das quatro células de uma torre dá
4,0 e não significa nada.

Para chegar a um valor por edificação, multiplica-se primeiro pela variável do
setor e só então se agrega por `id`. Nunca o contrário.

## Domicílio

Unidade de moradia como o Censo a define. Vem do CNEFE por `COD_ESPECIE`:

- **domicílio particular** — espécie 1. Corresponde a `V0003` do `censobr`.
- **domicílio coletivo** — espécie 2. Corresponde a `V0004`.

O CNEFE **não é amostra nem cadastro parcial**: é o frame de endereços do
próprio Censo. Em Holambra o casamento é exato (5.964 = 5.964, 14 = 14). É essa
propriedade que torna a retenção residencial uma medida, não uma aposta.

## Endereço órfão

Ponto CNEFE que não foi casado a nenhuma edificação. Não é erro do pipeline: é a
distância entre onde o IBGE mediu a coordenada e onde o Overture desenhou o
telhado.

Órfão **não perde população**. Como a normalização é por setor, a variável
censitária continua inteiramente redistribuída; o órfão só distorce as
*proporções* internas do setor.

Distinguir de:

## Setor sem edificação

Setor com `V0003 > 0` e nenhuma edificação retida. **Este sim perde população** —
há domicílios oficiais e nenhum lugar onde alocá-los. É o modo de falha central
do produto e tem que aparecer no metadado, nunca ser silenciado.

Não confundir com setor de `V0003 = 0`, que é benigno: não há nada a
redistribuir.

## Peso dasimétrico

Fração de uma variável de setor atribuída a uma edificação. Soma 1 dentro do
setor **por construção**, porque o arquivo publicado guarda **numeradores**
(`n_dom`, `area_m2`, `height`) e o peso é derivado na leitura. Duas variantes:

- **peso_dom** — proporcional à contagem de domicílios. `NA` quando o setor não
  tem nenhum domicílio casado; nunca 0 silencioso.
- **peso_vol** — proporcional a área × altura. `height` existe em só 2,7% das
  edificações do país (42% em São Paulo capital), então na prática é
  proporcional à área na maior parte do Brasil.

## Retenção residencial

Regra que define o que entra no arquivo publicado: edificação com
`n_dom > 0` ou `n_col > 0`. Tudo o mais sai — inclusive o não-residencial
confirmado (loja, galpão, estufa) e o sem evidência nenhuma.

Edificação retida **mantém `n_nres`**, então uso misto (casa com loja) continua
identificável. O que sai é o *puramente* não-residencial.

## Match por proximidade

Regra de casamento entre ponto CNEFE e edificação, em duas etapas:

1. **point-in-polygon** — evidência mais forte, sem restrição
2. **vizinho mais próximo dentro do raio, restrito ao mesmo setor**

A restrição de setor existe porque os dois erros não são equivalentes: errar a
edificação dentro do setor só mexe na distribuição interna, que é justamente o
que está sendo estimado; errar o setor corrompe o join censitário, que é a
promessa do produto.

## Cobertura

`sum(n_dom)` do arquivo dividido por `V0003` do `censobr`, por setor. É a métrica
de qualidade primária — testa bbox, point-in-polygon, match e agregação de uma
vez, contra um número que não veio de nós.
