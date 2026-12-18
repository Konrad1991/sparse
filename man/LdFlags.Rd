\name{LdFlags}
\alias{LdFlags}
\alias{CFlags}
\title{Build flags for the vendored SuiteSparse library}
\usage{
LdFlags()

CFlags()
}
\value{
The flag string, returned invisibly and also printed to \code{stdout} so it can
be captured by \code{$(shell ...)} in a Makevars file.
}
\description{
\code{LdFlags} prints \code{-L<libdir> -lsparse} for linking against the
static SuiteSparse library shipped in this package. \code{CFlags} prints
\code{-I<includedir>} for its headers; this is only needed outside the
\code{LinkingTo} mechanism.
}
\details{
In the dependent package's \code{DESCRIPTION}:
\preformatted{LinkingTo: sparse}

In its \code{src/Makevars} and \code{src/Makevars.win}:
\preformatted{PKG_LIBS = $(shell "$(R_HOME)/bin/Rscript" -e "sparse::LdFlags()") $(LAPACK_LIBS) $(BLAS_LIBS) $(FLIBS)}

CHOLMOD calls BLAS and LAPACK; R's libraries have to follow \code{-lsparse}.

The headers are flat in the include directory (\code{#include <cholmod.h>},
\code{<cs.h>}, \code{<klu.h>}, \code{<amd.h>}, ...). BLAS integers are 32 bit,
as in R; CHOLMOD's \code{cholmod_l_*} and CXSparse's \code{cs_dl_*} routines
use 64-bit indices. No OpenMP, CUDA or Fortran code is included.

SuiteSparse prints nothing by default. A dependent can install a printing
function with \code{SuiteSparse_config_printf_func_set()}.
}
\examples{
LdFlags()
CFlags()
}
