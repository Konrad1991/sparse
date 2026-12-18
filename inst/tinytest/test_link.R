library(tinytest)

libdir <- system.file("lib", .Platform$r_arch, package = "sparse")
incdir <- system.file("include", package = "sparse")

# --- the shipped artefacts are where LdFlags()/LinkingTo expect them ---
expect_true(nzchar(libdir))
expect_true(file.exists(file.path(libdir, "libsparse.a")))
for (h in c("SuiteSparse_config.h", "amd.h", "camd.h", "colamd.h",
            "ccolamd.h", "cholmod.h", "cs.h", "btf.h", "klu.h")) {
  expect_true(file.exists(file.path(incdir, h)), info = h)
}

ld <- sparse::LdFlags()
expect_true(grepl("-lsparse", ld, fixed = TRUE))
expect_true(grepl("-L", ld, fixed = TRUE))

# --- link and run the solvers against the archive via inlineCxxPlugin ---
exit_if_not(requireNamespace("Rcpp", quietly = TRUE))

code <- '
// [[Rcpp::depends(sparse)]]
#include <Rcpp.h>
#include <cholmod.h>
#include <cs.h>
#include <klu.h>

// A is passed as dense column-major and packed to CSC here, so the R side
// needs no sparse matrix package
struct Csc {
  std::vector<int> p, i;
  std::vector<double> x;
};

static Csc to_csc(const Rcpp::NumericMatrix& A) {
  Csc C;
  C.p.push_back(0);
  for (int j = 0; j < A.ncol(); j++) {
    for (int i = 0; i < A.nrow(); i++) {
      if (A(i, j) != 0) { C.i.push_back(i); C.x.push_back(A(i, j)); }
    }
    C.p.push_back(C.i.size());
  }
  return C;
}

// [[Rcpp::export]]
Rcpp::NumericVector cholmod_solve_R(Rcpp::NumericMatrix A, Rcpp::NumericVector b,
                                    int ordering, bool supernodal) {
  Csc C = to_csc(A);
  const int n = A.nrow();
  cholmod_common c;
  cholmod_start(&c);
  c.nmethods = 1;
  c.method[0].ordering = ordering;
  c.supernodal = supernodal ? CHOLMOD_SUPERNODAL : CHOLMOD_SIMPLICIAL;
  cholmod_sparse* S = cholmod_allocate_sparse(n, n, C.x.size(), 1, 1, 1, CHOLMOD_REAL, &c);
  std::copy(C.p.begin(), C.p.end(), (int*)S->p);
  std::copy(C.i.begin(), C.i.end(), (int*)S->i);
  std::copy(C.x.begin(), C.x.end(), (double*)S->x);
  cholmod_dense* B = cholmod_allocate_dense(n, 1, n, CHOLMOD_REAL, &c);
  std::copy(b.begin(), b.end(), (double*)B->x);
  cholmod_factor* L = cholmod_analyze(S, &c);
  cholmod_factorize(S, L, &c);
  const int status = c.status;
  const bool is_super = L->is_super;
  cholmod_dense* X = cholmod_solve(CHOLMOD_A, L, B, &c);
  Rcpp::NumericVector x((double*)X->x, (double*)X->x + n);
  cholmod_free_dense(&X, &c);
  cholmod_free_dense(&B, &c);
  cholmod_free_factor(&L, &c);
  cholmod_free_sparse(&S, &c);
  cholmod_finish(&c);
  if (status != CHOLMOD_OK) Rcpp::stop("cholmod status %d", status);
  if (is_super != supernodal) Rcpp::stop("wrong factor type");
  return x;
}

// [[Rcpp::export]]
Rcpp::NumericVector cs_lusol_R(Rcpp::NumericMatrix A, Rcpp::NumericVector b) {
  Csc C = to_csc(A);
  cs_di M = {(int)C.x.size(), A.nrow(), A.ncol(), C.p.data(), C.i.data(), C.x.data(), -1};
  Rcpp::NumericVector x = Rcpp::clone(b);
  if (!cs_di_lusol(1, &M, x.begin(), 1.0)) Rcpp::stop("cs_lusol failed");
  return x;
}

// [[Rcpp::export]]
Rcpp::NumericVector klu_solve_R(Rcpp::NumericMatrix A, Rcpp::NumericVector b) {
  Csc C = to_csc(A);
  const int n = A.nrow();
  klu_common kc;
  klu_defaults(&kc);
  klu_symbolic* S = klu_analyze(n, C.p.data(), C.i.data(), &kc);
  klu_numeric* N = klu_factor(C.p.data(), C.i.data(), C.x.data(), S, &kc);
  Rcpp::NumericVector x = Rcpp::clone(b);
  if (N != NULL) klu_solve(S, N, n, 1, x.begin(), &kc);
  const int status = kc.status;
  klu_free_numeric(&N, &kc);
  klu_free_symbolic(&S, &kc);
  if (status != KLU_OK) Rcpp::stop("klu status %d", status);
  return x;
}
'

env <- new.env()
Rcpp::sourceCpp(code = code, env = env)

# SPD: 2-D Laplacian on a 12 x 12 grid (5-point stencil), large enough for
# supernodes and a non-trivial METIS separator
m <- 12L
T1 <- diag(2, m)
T1[cbind(1:(m - 1), 2:m)] <- -1
T1[cbind(2:m, 1:(m - 1))] <- -1
A <- kronecker(diag(m), T1) + kronecker(T1, diag(m))
set.seed(1)
b <- rnorm(nrow(A))
x_ref <- solve(A, b)

# ordering codes from cholmod.h: 0 natural, 2 AMD, 3 METIS, 4 NESDIS
for (ordering in c(0L, 2L, 3L, 4L)) {
  for (supernodal in c(FALSE, TRUE)) {
    expect_equal(env$cholmod_solve_R(A, b, ordering, supernodal), x_ref,
                 tolerance = 1e-10,
                 info = paste("ordering", ordering, "supernodal", supernodal))
  }
}

# unsymmetric: add convection to the Laplacian
U <- A
U[cbind(1:(nrow(U) - 1), 2:nrow(U))] <- U[cbind(1:(nrow(U) - 1), 2:nrow(U))] + 0.5
x_ref_u <- solve(U, b)
expect_equal(env$cs_lusol_R(U, b), x_ref_u, tolerance = 1e-10)
expect_equal(env$klu_solve_R(U, b), x_ref_u, tolerance = 1e-10)

# not positive definite: CHOLMOD reports it instead of printing or aborting
expect_error(env$cholmod_solve_R(-A, b, 2L, TRUE), "cholmod status")
