# Publicacao: GitHub Releases (1 release por UF, 1 asset por municipio) e
# catalogo do pacote R.
#
# Releases e nao arquivos no repositorio porque a saida nacional estimada e
# 5-7GB: nao cabe em repo git, e o asset de Release aceita ate 2GB e fica fora
# do clone. O espelho no Zenodo da DOI para citacao.
#
#   Rscript scripts/publish.R --repo usuario/dasybr            # tudo
#   Rscript scripts/publish.R --repo usuario/dasybr --uf 35    # so SP
#   Rscript scripts/publish.R --dry-run
#
# Requer o gh CLI autenticado (gh auth login). O Zenodo e feito a parte, pela
# integracao GitHub-Zenodo, que arquiva a Release automaticamente.

source("R/00_utils.R")

`%||%` <- function(a, b) if (is.null(a)) b else a

args <- commandArgs(trailingOnly = TRUE)
arg_val <- function(flag, default = NULL) {
  i <- which(args == flag)
  if (length(i)) args[i + 1] else default
}
REPO <- arg_val("--repo")
UF_ONLY <- arg_val("--uf")
DRY <- "--dry-run" %in% args

CATALOG_CSV <- file.path(DIR_OUT, "catalog.csv")
stopifnot(file.exists(CATALOG_CSV))
if (is.null(REPO) && !DRY) stop("passe --repo usuario/repositorio")

if (!DRY && !nzchar(Sys.which("gh"))) {
  stop("gh CLI nao encontrado. Instale de https://cli.github.com e rode `gh auth login`.")
}

d <- utils::read.csv(CATALOG_CSV, colClasses = c(code_muni = "character"))
d <- d[!is.na(d$bytes), ]
d$uf <- substr(d$code_muni, 1, 2)
if (!is.null(UF_ONLY)) d <- d[d$uf == UF_ONLY, ]
stopifnot(nrow(d) > 0)

sha256 <- function(p) {
  if (requireNamespace("openssl", quietly = TRUE)) {
    as.character(openssl::sha256(file(p, "rb")))
  } else NA_character_
}

tag_uf <- function(uf) {
  sprintf("data-%s-uf%s", gsub("[^0-9]", "-", OVERTURE_RELEASE), uf)
}

linhas <- list()
for (uf in sort(unique(d$uf))) {
  sub <- d[d$uf == uf, ]
  tag <- tag_uf(uf)
  message("UF ", uf, " (", UF_SIGLA[[uf]], "): ", nrow(sub), " municipios -> ", tag)

  if (!DRY) {
    existe <- system2("gh", c("release", "view", tag, "--repo", REPO),
                      stdout = FALSE, stderr = FALSE) == 0
    if (!existe) {
      notas <- sprintf(
        "Dados dasimetricos de %s. Overture Maps %s, CNEFE 2022, malha de setores definitiva 2022.",
        UF_SIGLA[[uf]], OVERTURE_RELEASE)
      system2("gh", c("release", "create", tag, "--repo", REPO,
                      "--title", shQuote(paste("Dados", UF_SIGLA[[uf]], OVERTURE_RELEASE)),
                      "--notes", shQuote(notas)))
    }
  }

  for (i in seq_len(nrow(sub))) {
    code <- sub$code_muni[i]
    f <- file.path(DIR_OUT, paste0(code, ".parquet"))
    if (!file.exists(f)) { warning("faltando ", f); next }

    if (file.size(f) > 2 * 1024^3) {
      stop("asset acima de 2GB, limite do GitHub Release: ", f)
    }
    if (!DRY) {
      system2("gh", c("release", "upload", tag, f, "--repo", REPO, "--clobber"))
    }

    linhas[[length(linhas) + 1]] <- data.frame(
      sub[i, ],
      url_release = sprintf("https://github.com/%s/releases/download/%s/%s.parquet",
                            REPO %||% "OWNER/REPO", tag, code),
      sha256 = sha256(f),
      stringsAsFactors = FALSE)
  }
}

`%||%` <- function(a, b) if (is.null(a)) b else a

cat_df <- do.call(rbind, linhas)

# name_muni entra pelo nome do arquivo CNEFE, que ja foi baixado
cat_df$name_muni <- vapply(cat_df$code_muni, function(c) {
  z <- file.path(DIR_CNEFE, paste0(c, ".zip"))
  if (!file.exists(z)) return(NA_character_)
  tryCatch(sub("\\.zip$", "", sub("^[0-9]+_", "", basename(cnefe_url(c)))),
           error = function(e) NA_character_)
}, character(1))

cat_df$url_zenodo <- NA_character_

dest <- "dasybr/inst/extdata/catalog.parquet"
dir.create(dirname(dest), recursive = TRUE, showWarnings = FALSE)
suppressMessages(library(arrow))
arrow::write_parquet(arrow::as_arrow_table(cat_df), dest)

message("catalogo escrito: ", dest, " (", nrow(cat_df), " municipios)")
if (DRY) message("DRY RUN - nada foi enviado ao GitHub")

cat("\nProximo passo para o DOI:\n")
cat("  1. ative o repositorio em https://zenodo.org/account/settings/github/\n")
cat("  2. a proxima Release e arquivada automaticamente e ganha DOI\n")
cat("  3. rode este script de novo para gravar url_zenodo no catalogo\n")
