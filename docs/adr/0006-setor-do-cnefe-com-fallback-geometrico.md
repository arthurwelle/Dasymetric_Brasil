# 6. Setor do CNEFE com fallback geométrico, e célula (edificação × setor)

Data: 2026-07-30

## Status

Aceito. Supera a [ADR 0001](0001-ignorar-cod-setor-do-cnefe.md) e revisa a
[ADR 0003](0003-match-restrito-ao-mesmo-setor.md).

## Contexto

T2 (São Paulo) passou nos agregados e falhou no detalhe: cobertura global de
98,57%, mas **19.218 de 27.301 setores divergindo mais de 5%** e **423 setores
com domicílio oficial e nenhuma edificação**. Havia setores recebendo 857
domicílios onde o `censobr` registra 216.

Três hipóteses foram medidas e **todas refutadas**:

| hipótese | medição | veredito |
|---|---|---|
| `rid` duplicado inflando contagem | 5.689.391 linhas = 5.689.391 rids | refutada |
| vazamento entre setores no match | PIP cruza setor em 2,21%; proximidade em 0% | refutada |
| malha de setores se sobrepõe | 0 de 27.301 setores com sobreposição | refutada |

O destrinchamento do pior caso deu a resposta: os 857 domicílios vieram
**todos do próprio setor**. E os setores vizinhos são um condomínio fatiado:

```
355030816000269   216 dom    4.294 m²
355030816000270   216 dom   12.427 m²   <- recebeu os 857
355030816000271   208 dom    2.497 m²
355030816000272   217 dom    3.120 m²
                  857 dom
```

216 + 216 + 208 + 217 = 857. Exato.

**A causa é que num prédio vertical todas as unidades compartilham uma única
coordenada CNEFE** — o portão do condomínio. O IBGE reparte a torre em setores
administrativamente, por bloco ou andar. Geometricamente os pontos estão
empilhados num ponto só: nenhuma operação espacial separa os quatro setores.

Ou seja, a premissa implícita de que setor censitário é uma partição do espaço
2D **útil para atribuir domicílios** é falsa em área vertical. A malha é uma
partição válida do plano, mas os domicílios não se distribuem nela pelo plano.

O `COD_SETOR` do CNEFE sabe separar, porque foi o IBGE que atribuiu. Medido em
São Paulo, com o sufixo removido:

- **97,03%** dos endereços têm código que existe na malha definitiva
- entre os setores casados, **99,33% batem exatamente com V0003**
- erro absoluto total em toda a cidade: **1.619 domicílios** de 4,99 milhões
- o condomínio problemático: 216/216, 216/216, 208/208, 217/217

## Decisão

**1. Origem do `setor_id`.** O setor de um endereço CNEFE é o `COD_SETOR` do
próprio CNEFE, sem o sufixo, **quando esse código existe na malha definitiva do
município**. Quando não existe (~3% em SP, ~6% em Holambra), cai para o setor
geométrico do ponto.

O `setor_id` publicado é, portanto, sempre um código da malha definitiva — o
join com `censobr` e `geobr` continua garantido, que era a preocupação legítima
da ADR 0001.

**2. A célula passa a ser (edificação × setor).** Uma torre repartida em quatro
setores gera quatro linhas com a mesma geometria e `n_dom` diferente. A chave do
arquivo é `(id, setor_id)`, não `id`.

`area_m2` é rateada entre as linhas da mesma edificação proporcionalmente a
`n_dom + n_col`, para que `peso_vol` não conte a mesma área em vários setores.

**3. O pacote R agrega por padrão.** `get_dasymetric_muni()` ganha
`by = c("edificacao", "setor")`. No default `"edificacao"` devolve uma linha por
polígono com a variável já somada, pronto para mapa. Quem precisa do detalhe por
setor pede `by = "setor"`.

**4. A restrição de mesmo setor no match por proximidade perde o motivo.** A
ADR 0003 a justificou dizendo que errar o setor corrompe o join censitário. Isso
deixou de ser possível: o setor agora viaja com o ponto, não com a edificação.
A restrição passa a ser puramente espacial e é comparada contra o setor
**geométrico** do ponto.

## Consequências

- Holambra: 3.695 edificações em 3.723 linhas (**+0,8%**). Setores exatos
  subiram de 5 para 10, com a mesma cobertura de 97,90%.
- O usuário que plotar `by = "setor"` sem agregar desenha polígonos sobrepostos
  e vê só o último. É por isso que o default do pacote agrega — o caso comum não
  pode ter armadilha.
- Sem esta decisão, o condomínio do exemplo apareceria no mapa com 518 moradores
  em vez de 2.119, e 1.601 pessoas sumiriam junto com os setores sem geometria.
- Passa a existir uma dependência do `COD_SETOR` do CNEFE que a ADR 0001 tinha
  eliminado. O risco que ela apontava continua real e é contido pela validação
  contra a malha: código inválido nunca entra no arquivo.
- A taxa "quanto do setor veio do CNEFE" é reportada por município e vira
  metadado de qualidade.
