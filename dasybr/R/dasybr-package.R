#' @keywords internal
"_PACKAGE"

#' @importFrom data.table := .N .I .SD data.table
#' @importFrom stats aggregate
#' @importFrom utils globalVariables unzip
NULL

utils::globalVariables(c(
  "n_dom", "n_col", "n_nres", "setor_id", "area_m2", "height", "num_floors",
  "vol", "peso_dom", "peso_vol", "id", ".row", ".keep", "n_setores"))
