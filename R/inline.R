# Lets other packages / sourceCpp pull in the vendored SuiteSparse with
#   // [[Rcpp::depends(sparse)]]
# Rcpp merges env$PKG_CPPFLAGS and env$PKG_LIBS from this plugin into the compile.
# The $(...) are expanded by make, as in RcppArmadillo's plugin.

inlineCxxPlugin <- function(...) {
  inc <- system.file("include", package = "sparse", mustWork = TRUE)
  list(
    env = list(
      PKG_CPPFLAGS = paste0("-I", quoted_path(inc)),
      PKG_LIBS = paste(ld_flags(), "$(LAPACK_LIBS) $(BLAS_LIBS) $(FLIBS)")
    )
  )
}
