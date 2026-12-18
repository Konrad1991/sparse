"""Fix -Wall warnings in vendored SuiteSparse that CRAN acts on.

R CMD check counts "unused" and "set but not used" compiler warnings as
significant, and SuiteSparse has a few hundred of them (variables that are
only read in debug builds); CRAN also asks for -Wstrict-prototypes fixes
(old-style `f()` in METIS). Hand-written patches would break on every
SuiteSparse update, so this compiles every source and edits the flagged spot:
`(void) name ;` after an unused declaration, `()` -> `(void)` for prototypes.
Runs gcc and clang if present, as they flag different spots, and repeats until
both are quiet.

Usage: python3 -I tools/fix_warnings.py <package>/src
"""
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys

src = os.path.abspath(sys.argv[1])
makevars = open(os.path.join(src, "Makevars")).read()
cppflags = re.search(r"^PKG_CPPFLAGS = (.*)$", makevars, re.M).group(1)
includes = re.findall(r"^  (-ISuiteSparse/\S+)", makevars, re.M)
cppflags = cppflags.replace("$(SUITESPARSE_INCLUDES)", " ".join(includes)).split()
sources = [o[:-2] + ".c" for o in re.findall(r"^  (SuiteSparse/\S+\.o)", makevars, re.M)]

WARNING = re.compile(
    r"^(?P<file>[^:\s]+):(?P<line>\d+):(?P<col>\d+): warning: "
    r"(?:unused variable '(?P<a>\w+)'|variable '(?P<b>\w+)' set but not used"
    r"|(?P<proto>.*\[-Wstrict-prototypes\]))")

MACRO_NOTE = re.compile(
    r"^(?P<file>[^:\s]+):(?P<line>\d+):(?P<col>\d+): note: expanded from macro")

COMPILERS = {
    "gcc": ["gcc", "-fdiagnostics-column-unit=byte"],
    "clang": ["clang"],
}


def compile_one(compiler, source):
    cmd = COMPILERS[compiler] + ["-std=gnu11", "-Wall", "-Wstrict-prototypes", "-fsyntax-only"] + cppflags + [source]
    env = dict(os.environ, LC_ALL="C")
    res = subprocess.run(cmd, cwd=src, env=env, capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit(f"fix_warnings.py: {compiler} failed on {source}:\n{res.stderr}")
    found = set()
    current = None
    for line in res.stderr.splitlines():
        m = WARNING.match(line)
        if m:
            if current:
                found.add(current)
            name = None if m["proto"] else (m["a"] or m["b"])
            current = (m["file"], int(m["line"]), int(m["col"]), name)
            continue
        # clang reports a variable declared inside a macro at the expansion
        # site; the last "expanded from macro" note is where it is spelled
        n = MACRO_NOTE.match(line)
        if n and current:
            current = (n["file"], int(n["line"]), int(n["col"]), current[3])
        elif not line.startswith(" ") and current:
            found.add(current)
            current = None
    if current:
        found.add(current)
    return {(os.path.normpath(os.path.join(src, f)), l, c, n) for f, l, c, n in found}


def statement_end(text, pos):
    """Index just after the ';' that ends the declaration containing pos."""
    depth = 0
    i = pos
    while i < len(text):
        c = text[i]
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth < 0:
                return None
        elif c == ";" and depth == 0:
            return i + 1
        elif c in "\"'":
            j = i + 1
            while text[j] != c:
                j += 2 if text[j] == "\\" else 1
            i = j
        i += 1
    return None


def fix(warnings):
    by_file = {}
    for path, line, col, name in warnings:
        by_file.setdefault(path, set()).add((line, col, name))
    for path, items in by_file.items():
        lines = open(path).read().split("\n")
        offsets = [0]
        for l in lines:
            offsets.append(offsets[-1] + len(l) + 1)
        text = "\n".join(lines)
        inserts = {}
        for line, col, name in items:
            pos = offsets[line - 1] + col - 1
            if name is None:
                paren = text.find("(", pos)
                if text[paren:paren + 2] != "()":
                    sys.exit(f"fix_warnings.py: {path}:{line}:{col}: no '()'")
                inserts.setdefault(paren + 1, []).append(None)
                continue
            if text[pos:pos + len(name)] != name:
                sys.exit(f"fix_warnings.py: {path}:{line}:{col}: '{name}' not found")
            end = statement_end(text, pos)
            if end is None:
                sys.exit(f"fix_warnings.py: {path}:{line}: no end of declaration")
            inserts.setdefault(end, []).append(name)
        for end in sorted(inserts, reverse=True):
            if None in inserts[end]:
                text = text[:end] + "void" + text[end:]
                continue
            names = sorted(set(inserts[end]))
            text = text[:end] + "".join(f" (void) {n} ;" for n in names) + text[end:]
        open(path, "w").write(text)


compilers = [c for c in COMPILERS if shutil.which(COMPILERS[c][0])]
total = 0
for round_ in range(5):
    warnings = set()
    with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
        for compiler in compilers:
            for found in pool.map(lambda s: compile_one(compiler, s), sources):
                warnings |= found
    if not warnings:
        print(f"   {total} warnings fixed ({', '.join(compilers)})")
        sys.exit(0)
    total += len({(p, l, n) for p, l, _, n in warnings})
    fix(warnings)
sys.exit("fix_warnings.py: warnings remain after 5 rounds")
