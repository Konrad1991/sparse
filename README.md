# sparse

Vendored [SuiteSparse](https://github.com/DrTimothyAldenDavis/SuiteSparse)
(AMD, CAMD, COLAMD, CCOLAMD, CHOLMOD incl. METIS and Supernodal, CXSparse,
KLU, BTF), built into a static library for other R packages, in the same
way as the `sundials` package.

## Use from a package

DESCRIPTION:

```
LinkingTo: sparse
Imports: sparse
```

src/Makevars and src/Makevars.win:

```make
PKG_LIBS = $(shell "$(R_HOME)/bin/Rscript" -e "sparse::LdFlags()") $(LAPACK_LIBS) $(BLAS_LIBS) $(FLIBS)
```

Headers are flat: `#include <cholmod.h>`, `<cs.h>`, `<klu.h>`, ...
SuiteSparse prints nothing by default; use
`SuiteSparse_config_printf_func_set()` to turn printing on.

With Rcpp: `// [[Rcpp::depends(sparse)]]`.

## Updating SuiteSparse

```sh
tools/vendor.sh 7.14.1      # download, cmake configure, copy, patch, fix warnings
tools/check_linkage.sh      # build archive, scan CRAN symbols, run solvers
```

Needs curl, cmake, python3, gcc and (optionally) clang.
