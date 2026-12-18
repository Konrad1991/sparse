"""CRAN patches for the vendored SuiteSparse.

R CMD check rejects compiled code that can terminate R, writes to the console
(exit, printf, stdout, ...) or uses the C RNG. Each patch names its file, an
anchor and how often the anchor must occur, so a SuiteSparse update that moves
the code fails loudly instead of silently shipping unpatched sources.

METIS gets its own Mersenne Twister via -DUSE_GKRAND (set in
cholmod_metis_wrapper.h and Makevars); only RandomInRange still calls rand()
and is redefined on top of it (gk_randint32 returns [0, 2^31)).

Usage: python3 -I tools/patch.py <src/SuiteSparse> <inst/include>
"""
import os
import sys

src_root, include_root = sys.argv[1], sys.argv[2]

MARK = "/* R package sparse: "

PATCHES = [
    # Dependents running in threads must not print through R by default, so
    # the default is no printing; SuiteSparse_config_printf_func_set() turns
    # it back on.
    ("SuiteSparse_config/SuiteSparse_config.c",
     "            /* standard ANSI C: */\n            printf,\n",
     "            " + MARK + "no printing to stdout by default */\n"
     "            NULL,\n",
     1),
    ("SuiteSparse_config/SuiteSparse_config.c",
     "            /* standard ANSI C: */\n"
     "            SuiteSparse_config.printf_func = printf ;\n",
     "            " + MARK + "no printing to stdout by default */\n"
     "            SuiteSparse_config.printf_func = NULL ;\n",
     1),

    ("CHOLMOD/Check/cholmod_write.c",
     '        sprintf (s, "%.*g", width, x) ;\n',
     '        snprintf (s, MAXLINE, "%.*g", width, x) ;\n',
     1),

    ("CAMD/Source/camd_2.c",
     "    fflush (stdout) ;\n    ASSERT (k + ndense_or_null == n) ;\n",
     "    ASSERT (k + ndense_or_null == n) ;\n",
     1),
    ("CAMD/Source/camd_2.c",
     "\t\tfflush (stdout) ;\n",
     "",
     1),

    ("CHOLMOD/Utility/t_cholmod_error.c",
     "    printf_function (\"\\n\") ;                                    \\\n"
     "    fflush (stdout) ;                                           \\\n"
     "    fflush (stderr) ;                                           \\\n",
     "    printf_function (\"\\n\") ;                                    \\\n",
     1),

    # cs_print writes with printf; route it through the SuiteSparse hook
    ("CXSparse/Source/cs_print.c",
     '#include "cs.h"\n',
     '#include "cs.h"\n'
     + MARK + "print through the SuiteSparse printf hook, not stdout */\n"
     "static int cs_print_printf (const char *format, ...)\n"
     "{\n"
     "    int (*printf_func) (const char *, ...) ;\n"
     "    char buffer [512] ;\n"
     "    va_list args ;\n"
     "    printf_func = SuiteSparse_config_printf_func_get ( ) ;\n"
     "    if (printf_func == NULL) return (0) ;\n"
     "    va_start (args, format) ;\n"
     "    vsnprintf (buffer, sizeof (buffer), format, args) ;\n"
     "    va_end (args) ;\n"
     "    return (printf_func (\"%s\", buffer)) ;\n"
     "}\n"
     "#undef printf\n"
     "#define printf cs_print_printf\n",
     1),

    # same permutation idea (Fisher-Yates), but C rand() is not allowed
    ("CXSparse/Source/cs_randperm.c",
     "    srand (seed) ;                      /* get new random number seed */\n"
     "    for (k = 0 ; k < n ; k++)\n"
     "    {\n"
     "        j = k + (rand ( ) % (n-k)) ;    /* j = rand integer in range k to n-1 */\n",
     "    " + MARK + "own 64-bit LCG instead of C rand() */\n"
     "    uint64_t state = (uint64_t) seed ;\n"
     "    for (k = 0 ; k < n ; k++)\n"
     "    {\n"
     "        state = state * 6364136223846793005ULL + 1442695040888963407ULL ;\n"
     "        j = k + (CS_INT) ((state >> 33) % (uint64_t) (n-k)) ;\n",
     1),

    # METIS only prints debug output and error messages, and exits on
    # internal errors. The macros are defined after GKlib.h, so the system
    # headers already declared the real functions.
    ("CHOLMOD/Partition/cholmod_metis_wrapper.c",
     '#include "cholmod_metis_wrapper.h"\n',
     '#include "cholmod_metis_wrapper.h"\n\n'
     + MARK + "no console output and no exit() from METIS */\n"
     "static int SuiteSparse_metis_printf (const char *format, ...)\n"
     "{\n"
     "    (void) format ;\n"
     "    return (0) ;\n"
     "}\n"
     "static int SuiteSparse_metis_fprintf (void *stream, const char *format, ...)\n"
     "{\n"
     "    (void) stream ; (void) format ;\n"
     "    return (0) ;\n"
     "}\n"
     "#undef printf\n"
     "#undef fprintf\n"
     "#undef vfprintf\n"
     "#undef fflush\n"
     "#undef stderr\n"
     "#define printf SuiteSparse_metis_printf\n"
     "#define fprintf SuiteSparse_metis_fprintf\n"
     "#define vfprintf(stream, format, args) ((void) 0)\n"
     "#define fflush(stream) ((void) 0)\n"
     "#define stderr NULL\n"
     "#define exit(status) do { if (gk_cur_jbufs >= 0) gk_sigthrow (SIGERR) ; } while (0)\n"
     "#undef RandomInRange\n"
     "#define RandomInRange(u) ((int) (((double) gk_randint32 ( ) / 2147483648.0) * (u)))\n",
     1),

    # METIS reports errors by raise()-ing SIGABRT/SIGTERM, caught by handlers
    # that longjmp to the METIS entry point. signal() handlers are process-wide,
    # so concurrent METIS calls (e.g. in pmap) would replace each other's
    # handlers, and the signals would reach R's own handlers. The jmp_bufs are
    # already thread-local, so jump directly and drop the handlers.
    ("CHOLMOD/SuiteSparse_metis/GKlib/error.c",
     "static __thread gksighandler_t old_SIGMEM_handler;  /* Custom signal */\n"
     "static __thread gksighandler_t old_SIGERR_handler;  /* Custom signal */\n"
     "static __thread gksighandler_t old_SIGMEM_handlers[MAX_JBUFS];  /* Custom signal */\n"
     "static __thread gksighandler_t old_SIGERR_handlers[MAX_JBUFS];  /* Custom signal */\n",
     MARK + "no signal handlers, see gk_errexit */\n",
     1),
    ("CHOLMOD/SuiteSparse_metis/GKlib/error.c",
     "  if (gk_exit_on_error)\n    raise(signum);\n",
     "  " + MARK + "jump to this thread's METIS entry point, no raise() */\n"
     "  if (gk_cur_jbufs >= 0)\n    gk_sigthrow(signum);\n",
     1),
    ("CHOLMOD/SuiteSparse_metis/GKlib/error.c",
     "  old_SIGMEM_handlers[gk_cur_jbufs]  = signal(SIGMEM,  gk_sigthrow);\n"
     "  old_SIGERR_handlers[gk_cur_jbufs]  = signal(SIGERR,  gk_sigthrow);\n",
     "",
     1),
    ("CHOLMOD/SuiteSparse_metis/GKlib/error.c",
     "  signal(SIGMEM,  old_SIGMEM_handlers[gk_cur_jbufs]);\n"
     "  signal(SIGERR,  old_SIGERR_handlers[gk_cur_jbufs]);\n",
     "",
     1),
    ("CHOLMOD/SuiteSparse_metis/GKlib/error.c",
     "  old_SIGMEM_handler = signal(SIGMEM,  gk_NonLocalExit_Handler);\n"
     "  old_SIGERR_handler = signal(SIGERR,  gk_NonLocalExit_Handler);\n",
     "",
     1),
    ("CHOLMOD/SuiteSparse_metis/GKlib/error.c",
     "  signal(SIGMEM,  old_SIGMEM_handler);\n"
     "  signal(SIGERR,  old_SIGERR_handler);\n",
     "",
     1),
]


def resolve(path):
    if path.startswith("include/"):
        return os.path.join(include_root, path[len("include/"):])
    return os.path.join(src_root, path)


for path, old, new, expected in PATCHES:
    full = resolve(path)
    text = open(full).read()
    count = text.count(old)
    if count != expected:
        sys.exit(f"patch.py: {path}: anchor found {count} times, "
                 f"expected {expected}:\n{old}")
    open(full, "w").write(text.replace(old, new))

print(f"   {len(PATCHES)} patches applied")
