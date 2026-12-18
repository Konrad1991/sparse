#!/usr/bin/env bash
# Build the static archive the same way the package does, list symbols that
# R CMD check flags (exit, printf, rand, ...), then compile and run a small
# CHOLMOD / CXSparse / KLU example against it. Run from the package root.
#   tools/check_linkage.sh            build + scan + run
#   KEEP=dir tools/check_linkage.sh   keep the objects in dir (faster reruns)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT/src"

CC="$(R CMD config CC)"
CFLAGS="$(R CMD config CFLAGS) $(R CMD config CPICFLAGS)"
LIBS="$(R CMD config LAPACK_LIBS) $(R CMD config BLAS_LIBS) $(R CMD config FLIBS)"
mapfile -t INCS < <(sed -n 's/^  \(-ISuiteSparse\/[^ ]*\).*/\1/p' Makevars)
CPPF="-I../inst/include ${INCS[*]} $(sed -n 's/^PKG_CPPFLAGS = .*) //p' Makevars)"

tmp="${KEEP:-$(mktemp -d)}"
[ -n "${KEEP:-}" ] || trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"

echo ">> compiling SuiteSparse objects"
mapfile -t OBJS < <(sed -n 's/^  \(SuiteSparse\/.*\)\.o.*/\1/p' Makevars)
for o in "${OBJS[@]}"; do
  if [ ! -f "$tmp/$o.o" ] || [ "$o.c" -nt "$tmp/$o.o" ]; then
    mkdir -p "$tmp/$(dirname "$o")"
    $CC $CFLAGS $CPPF -c "$o.c" -o "$tmp/$o.o"
  fi
done
rm -f "$tmp/libsparse.a"
ar rcs "$tmp/libsparse.a" $(printf "%s.o\n" "${OBJS[@]/#/$tmp/}")
ranlib "$tmp/libsparse.a"
echo ">> archive: $(du -h "$tmp/libsparse.a" | cut -f1)"

echo ">> symbols R CMD check complains about"
# the Linux C list of tools:::check_so_symbols in R's sotools.R, plus
# process-wide signal handling (not thread-safe, interferes with R's handlers)
bad='^(abort|__assert_fail|__assert_fail_base|_exit|exit|_Exit|printf|__printf_chk|putchar|puts|rand|random|rand_r|sprintf|__sprintf_chk|srand|srand48|srandom|srandom_r|stderr|stdout|vfprintf|vprintf|__vprintf_chk|vsprintf|__vsprintf_chk|signal|raise|sigaction)$'
found=0
for o in "${OBJS[@]}"; do
  syms="$(nm -u "$tmp/$o.o" | awk '{print $NF}' | grep -E "$bad" || true)"
  if [ -n "$syms" ]; then
    echo "   $o: $(echo $syms)"
    found=1
  fi
done
[ "$found" = 0 ] && echo "   none"

cat > "$tmp/ex.c" <<'C'
/* the same 1-D Laplacian solved by CHOLMOD, CXSparse (LU) and KLU */
#include <stdio.h>
#include <math.h>
#include <cholmod.h>
#include <cs.h>
#include <klu.h>

#define N 50

static double max_err(const double *x) {
  /* A x = 1 with A = tridiag(-1, 2, -1): x_i = i (N + 1 - i) / 2 */
  double e = 0;
  for (int i = 0; i < N; i++) {
    double want = 0.5 * (i + 1) * (N - i);
    e = fmax(e, fabs(x[i] - want) / want);
  }
  return e;
}

int main(void) {
  int Ap[N + 1], Ai[3 * N], k = 0;
  double Ax[3 * N], b[N], x[N];
  for (int j = 0; j < N; j++) {
    Ap[j] = k;
    if (j > 0) { Ai[k] = j - 1; Ax[k++] = -1; }
    Ai[k] = j; Ax[k++] = 2;
    if (j < N - 1) { Ai[k] = j + 1; Ax[k++] = -1; }
    b[j] = 1;
  }
  Ap[N] = k;
  int fail = 0;

  cholmod_common c;
  cholmod_start(&c);
  c.supernodal = CHOLMOD_SUPERNODAL;
  cholmod_sparse *A = cholmod_allocate_sparse(N, N, k, 1, 1, 1, CHOLMOD_REAL, &c);
  for (int j = 0; j <= N; j++) ((int *)A->p)[j] = Ap[j];
  for (int i = 0; i < k; i++) { ((int *)A->i)[i] = Ai[i]; ((double *)A->x)[i] = Ax[i]; }
  cholmod_dense *B = cholmod_ones(N, 1, CHOLMOD_REAL, &c);
  cholmod_factor *L = cholmod_analyze(A, &c);
  cholmod_factorize(A, L, &c);
  cholmod_dense *X = cholmod_solve(CHOLMOD_A, L, B, &c);
  double e1 = max_err((double *)X->x);
  printf("cholmod  ordering=%d supernodal=%d err=%.2e\n", c.selected, L->is_super, e1);
  fail |= !(e1 < 1e-10);
  cholmod_free_dense(&X, &c); cholmod_free_dense(&B, &c);
  cholmod_free_factor(&L, &c); cholmod_free_sparse(&A, &c);

  /* force METIS (nested dissection) to make sure Partition links and runs */
  cholmod_start(&c);
  c.nmethods = 1; c.method[0].ordering = CHOLMOD_METIS;
  A = cholmod_allocate_sparse(N, N, k, 1, 1, 1, CHOLMOD_REAL, &c);
  for (int j = 0; j <= N; j++) ((int *)A->p)[j] = Ap[j];
  for (int i = 0; i < k; i++) { ((int *)A->i)[i] = Ai[i]; ((double *)A->x)[i] = Ax[i]; }
  B = cholmod_ones(N, 1, CHOLMOD_REAL, &c);
  L = cholmod_analyze(A, &c);
  cholmod_factorize(A, L, &c);
  X = cholmod_solve(CHOLMOD_A, L, B, &c);
  double e2 = max_err((double *)X->x);
  printf("metis    ordering=%d status=%d err=%.2e\n", c.selected, c.status, e2);
  fail |= !(e2 < 1e-10) || c.method[c.selected].ordering != CHOLMOD_METIS;
  cholmod_free_dense(&X, &c); cholmod_free_dense(&B, &c);
  cholmod_free_factor(&L, &c); cholmod_free_sparse(&A, &c);
  cholmod_finish(&c);

  cs_di *C = cs_di_spalloc(N, N, k, 1, 0);
  for (int j = 0; j <= N; j++) C->p[j] = Ap[j];
  for (int i = 0; i < k; i++) { C->i[i] = Ai[i]; C->x[i] = Ax[i]; }
  for (int i = 0; i < N; i++) x[i] = b[i];
  int ok = cs_di_lusol(1, C, x, 1e-12);
  double e3 = max_err(x);
  printf("cxsparse ok=%d err=%.2e\n", ok, e3);
  fail |= !(ok && e3 < 1e-10);
  cs_di_spfree(C);

  klu_common kc;
  klu_defaults(&kc);
  klu_symbolic *S = klu_analyze(N, Ap, Ai, &kc);
  klu_numeric *Nu = klu_factor(Ap, Ai, Ax, S, &kc);
  for (int i = 0; i < N; i++) x[i] = b[i];
  klu_solve(S, Nu, N, 1, x, &kc);
  double e4 = max_err(x);
  printf("klu      status=%d err=%.2e\n", kc.status, e4);
  fail |= !(kc.status == KLU_OK && e4 < 1e-10);
  klu_free_numeric(&Nu, &kc); klu_free_symbolic(&S, &kc);

  return fail;
}
C

echo ">> linking + running example"
$CC $CFLAGS -I"$ROOT/inst/include" "$tmp/ex.c" "$tmp/libsparse.a" $LIBS -lm -o "$tmp/ex"
"$tmp/ex"

cat > "$tmp/threads.c" <<'C'
/* METIS orderings of the same 2-D Laplacian in 8 threads at once: all
   permutations must equal the single-threaded one */
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <cholmod.h>

#define M 40
#define N (M * M)
#define THREADS 8
#define REPEATS 20

static int ordering(int *perm) {
  cholmod_common c;
  cholmod_start(&c);
  c.nmethods = 1;
  c.method[0].ordering = CHOLMOD_METIS;
  c.postorder = 0;
  cholmod_sparse *A = cholmod_allocate_sparse(N, N, 5 * N, 1, 1, 1, CHOLMOD_REAL, &c);
  int *Ap = A->p, *Ai = A->i, k = 0;
  double *Ax = A->x;
  for (int j = 0; j < N; j++) {
    Ap[j] = k;
    int r = j % M, q = j / M;
    if (q > 0)     { Ai[k] = j - M; Ax[k++] = -1; }
    if (r > 0)     { Ai[k] = j - 1; Ax[k++] = -1; }
    Ai[k] = j; Ax[k++] = 4;
    if (r < M - 1) { Ai[k] = j + 1; Ax[k++] = -1; }
    if (q < M - 1) { Ai[k] = j + M; Ax[k++] = -1; }
  }
  Ap[N] = k;
  cholmod_factor *L = cholmod_analyze(A, &c);
  int ok = L != NULL && c.status == CHOLMOD_OK && c.method[c.selected].ordering == CHOLMOD_METIS;
  if (ok) memcpy(perm, L->Perm, N * sizeof(int));
  cholmod_free_factor(&L, &c);
  cholmod_free_sparse(&A, &c);
  cholmod_finish(&c);
  return ok;
}

static int reference[N];

static void *worker(void *arg) {
  int perm[N];
  long bad = 0;
  for (int r = 0; r < REPEATS; r++) {
    if (!ordering(perm) || memcmp(perm, reference, sizeof(perm)) != 0) bad++;
  }
  *(long *)arg = bad;
  return NULL;
}

int main(void) {
  if (!ordering(reference)) return 1;
  pthread_t t[THREADS];
  long bad[THREADS], total = 0;
  for (int i = 0; i < THREADS; i++) pthread_create(&t[i], NULL, worker, &bad[i]);
  for (int i = 0; i < THREADS; i++) { pthread_join(t[i], NULL); total += bad[i]; }
  printf("metis threads=%d runs=%d mismatches=%ld\n", THREADS, THREADS * REPEATS, total);
  return total != 0;
}
C
$CC $CFLAGS -pthread -I"$ROOT/inst/include" "$tmp/threads.c" "$tmp/libsparse.a" $LIBS -lm -o "$tmp/threads"
"$tmp/threads"
echo ">> OK"
