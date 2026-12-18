\name{inlineCxxPlugin}
\alias{inlineCxxPlugin}
\title{Rcpp plugin for the vendored SuiteSparse library}
\usage{
inlineCxxPlugin(...)
}
\arguments{
\item{...}{Ignored; present for compatibility with the plugin interface.}
}
\value{
A list with element \code{env} holding \code{PKG_CPPFLAGS} (the include
flag) and \code{PKG_LIBS} (the linker flags from \code{\link{LdFlags}}
followed by R's LAPACK and BLAS libraries).
}
\description{
Lets \code{Rcpp::sourceCpp} and \code{Rcpp::cppFunction} compile against the
SuiteSparse headers and static library shipped in this package. Not called
directly; it is picked up by the attribute
\preformatted{// [[Rcpp::depends(sparse)]]}
}
\seealso{\code{\link{LdFlags}}, \code{\link{CFlags}}}
\examples{
str(inlineCxxPlugin())
}
