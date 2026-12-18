\name{sparse-package}
\alias{sparse-package}
\alias{sparse}
\docType{package}
\title{Vendored SuiteSparse sparse solvers for linking by other packages}
\description{
Bundles parts of SuiteSparse and builds them into a static library,
\file{libsparse.a}, under the package's \file{lib} directory:
\itemize{
\item orderings: AMD, CAMD, COLAMD, CCOLAMD;
\item CHOLMOD with all modules (Check, Cholesky, MatrixOps, Modify,
  Partition with METIS, Supernodal);
\item CXSparse (LU, QR, triangular solves, sparse matrix operations);
\item KLU with BTF (sparse LU, e.g. for circuit and ODE Jacobians).
}
Other packages link it with \code{LinkingTo: sparse} (for the headers) and
\code{\link{LdFlags}()} in their \file{Makevars}.
}
\references{
Davis, T. A. (2006). \emph{Direct Methods for Sparse Linear Systems}. SIAM.
\doi{10.1137/1.9780898718881}

Chen, Y., Davis, T. A., Hager, W. W., Rajamanickam, S. (2008). Algorithm 887:
CHOLMOD, Supernodal Sparse Cholesky Factorization and Update/Downdate.
\emph{ACM Transactions on Mathematical Software}, 35(3), 1-14.
\doi{10.1145/1391989.1391995}

\url{https://github.com/DrTimothyAldenDavis/SuiteSparse}
}
\seealso{\code{\link{LdFlags}}}
\keyword{package}
