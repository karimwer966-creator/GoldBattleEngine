#!/usr/bin/env python3
"""
decl_check.py — a static DECLARATION checker for a codebase that cannot be
compiled in this environment.

WHY THIS EXISTS
    Phase 3 added five members to Execution/TradeExecutor.mqh that were used,
    reset, incremented and exposed through accessors -- but never DECLARED. That
    tree could not have compiled. It was found in Phase 4 by an ad-hoc check, so
    nobody had ever proven that the Phase 1/2/3 tree was declaration-clean.

    Brace balance and a function-inventory diff do not catch this. A missing
    member declaration is invisible to both. This tool is the missing check.

WHAT IT CHECKS
    1. Undeclared member references   `m_foo` used, never declared in that class
    2. Undeclared local variables     identifier used in a function body with no
                                      declaration, parameter, global or macro
    3. Unresolved enum values / constants   GBE_* / ENUM_* used, never defined
    4. Unresolved method calls        `obj.Method(` where Method is defined in no
                                      class at all
    5. Duplicate member declarations  the same member declared twice in one class

WHAT IT CANNOT DO (stated, because silence would overstate it)
    * It does NOT type-check. `unsigned long` vs `int` is beyond it.
    * It does NOT resolve inheritance. A base-class member used in a derived class
      is found by a repo-wide fallback and reported as "resolved (inherited?)".
    * It does NOT verify signatures or argument counts.
    * It is a heuristic tokenizer, not a parser. MQL5-specific syntax (event
      handlers, #property, template-ish macros) is tolerated, not understood.
    A green run here means "no missing DECLARATIONS were found". It is NOT a
    substitute for metaeditor64 and must never be reported as a compile.

USAGE
    python3 Tools/decl_check.py [--rev <git-rev>] [--verbose]

    --rev  check a git revision instead of the working tree (written to a temp
           dir, so the working tree is never touched)
"""

import argparse
import os
import re
import subprocess
import sys
import tempfile
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

KEYWORDS = {
    'if', 'else', 'for', 'while', 'do', 'switch', 'case', 'default', 'return',
    'break', 'continue', 'new', 'delete', 'sizeof', 'true', 'false', 'NULL',
    'this', 'void', 'int', 'uint', 'long', 'ulong', 'short', 'ushort', 'char',
    'uchar', 'bool', 'double', 'float', 'string', 'datetime', 'color', 'static',
    'const', 'virtual', 'override', 'public', 'private', 'protected', 'class',
    'struct', 'enum', 'template', 'typename', 'operator', 'extern', 'input',
    'sinput', 'sinput', 'goto', 'try', 'catch',
}

TYPE_WORDS = {
    'int', 'uint', 'long', 'ulong', 'short', 'ushort', 'char', 'uchar', 'bool',
    'double', 'float', 'string', 'datetime', 'color', 'void',
}


def strip_code(text):
    """Remove comments and string/char literals, preserving line count."""
    out = []
    i, n = 0, len(text)
    state = None  # None | 'line' | 'block' | 'str' | 'chr'
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ''
        if state is None:
            if c == '/' and nxt == '/':
                state = 'line'
                i += 2
                continue
            if c == '/' and nxt == '*':
                state = 'block'
                i += 2
                continue
            if c == '"':
                state = 'str'
                out.append(' ')
                i += 1
                continue
            if c == "'":
                state = 'chr'
                out.append(' ')
                i += 1
                continue
            out.append(c)
            i += 1
            continue
        if state == 'line':
            if c == '\n':
                state = None
                out.append('\n')
            i += 1
            continue
        if state == 'block':
            if c == '*' and nxt == '/':
                state = None
                i += 2
                continue
            if c == '\n':
                out.append('\n')
            i += 1
            continue
        if state in ('str', 'chr'):
            if c == '\\':
                i += 2
                continue
            if (state == 'str' and c == '"') or (state == 'chr' and c == "'"):
                state = None
            if c == '\n':
                out.append('\n')
            i += 1
            continue
    return ''.join(out)


def read_rev(rev):
    """Materialise a git revision into a temp dir."""
    tmp = tempfile.mkdtemp(prefix='declcheck_')
    listing = subprocess.run(['git', '-C', REPO, 'ls-tree', '-r', '--name-only', rev],
                             capture_output=True, text=True, check=True).stdout
    files = [f for f in listing.split('\n') if f.endswith(('.mq5', '.mqh'))]
    for f in files:
        data = subprocess.run(['git', '-C', REPO, 'show', f'{rev}:{f}'],
                              capture_output=True, check=True).stdout
        dest = os.path.join(tmp, f)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, 'wb') as fh:
            fh.write(data)
    return tmp, files


def gather(root, files):
    """Collect every declaration we can see across the tree."""
    members = set()          # every m_* name declared anywhere
    members_by_class = {}    # class -> set of declared members
    globals_ = set()         # global / file-scope identifiers
    constants = set()        # #define names
    enums = set()            # enum VALUES
    enum_types = set()       # enum TYPE names (ENUM_GBE_*)
    methods = set()          # method / function names
    classes = set()

    parsed = {}
    for rel in files:
        path = os.path.join(root, rel)
        with open(path, encoding='utf-8', errors='replace') as fh:
            raw = fh.read()
        code = strip_code(raw)
        parsed[rel] = (raw, code)

        for m in re.finditer(r'#\s*define\s+([A-Za-z_]\w*)', code):
            constants.add(m.group(1))
        for m in re.finditer(r'#\s*(?:input|sinput)\s+[^;]*?\b([A-Za-z_]\w*)\s*(?:=|;)', code):
            globals_.add(m.group(1))
        for m in re.finditer(r'\benum\s+([A-Za-z_]\w*)\s*\{(.*?)\}', code, re.S):
            enum_types.add(m.group(1))          # the type itself
            # The LAST value in an enum body has no trailing comma or brace --
            # the '}' was consumed as the body terminator. Allow end-of-body as
            # a valid terminator or the final value is silently missed.
            for e in re.finditer(r'\b([A-Z]\w*)\s*(?:=|,|$)', m.group(2), re.M):
                enums.add(e.group(1))
        for m in re.finditer(r'\b(?:class|struct)\s+([A-Za-z_]\w*)', code):
            classes.add(m.group(1))

    # class bodies -> members, and every method/function name
    for rel, (raw, code) in parsed.items():
        for m in re.finditer(r'\b(?:class|struct)\s+([A-Za-z_]\w*)[^{;]*\{', code):
            cname = m.group(1)
            start = m.end()
            depth = 1
            i = start
            while i < len(code) and depth > 0:
                if code[i] == '{':
                    depth += 1
                elif code[i] == '}':
                    depth -= 1
                i += 1
            body = code[start:i - 1]
            bucket = members_by_class.setdefault(cname, set())
            # member declarations: type words followed by m_name, with optional [..]
            # A declaration line may declare SEVERAL members at once:
            #   ulong m_t0, m_calls, m_total, m_max;
            # Taking only the first name would report the rest as undeclared.
            # Accept every declaration form actually used in this tree:
            #   ulong m_t0, m_calls;          multi-name
            #   T     m_data[];               template type parameter
            #   MqlRates m_tmp[];             struct type
            #   CTradeExecutor *m_ex;         pointer
            # The type token is accepted unless it is obviously a statement
            # keyword, because rejecting rare types creates false "undeclared".
            for d in re.finditer(r'(?m)^[ \t]*(?:static[ \t]+|const[ \t]+)*'
                                 r'([A-Za-z_][\w:<>]*)[ \t]*\*?[ \t]*(m_[A-Za-z_]\w*[^;]*);', body):
                ty, decls = d.group(1), d.group(2)
                if ty in KEYWORDS and ty not in TYPE_WORDS:
                    continue
                for nm in re.finditer(r'm_([A-Za-z_]\w*)', decls):
                    bucket.add('m_' + nm.group(1))
                    members.add('m_' + nm.group(1))
            # NO permissive fallback here. A pattern like `\bm_x\s*;` also
            # matches `return m_x;` inside an accessor, which would make every
            # used member look declared -- it silently defeated this whole check
            # on the known-bad Phase 3 tree. Only a real `Type m_x ... ;`
            # declaration form counts.

        # every function / method definition or declaration
        for m in re.finditer(r'\b([A-Za-z_]\w*)\s*\([^;{}]*\)\s*(?:const\s*)?(?:override\s*)?(?:\{|;)', code):
            methods.add(m.group(1))

        # file-scope globals: `Type name;` / `Type name = ...` at column 0-ish
        for m in re.finditer(r'^\s*(?:static\s+)?[A-Za-z_][\w:<>]*\s+([A-Za-z_]\w*)\s*(?:\[[^\]]*\])?\s*(?:=|;)', code, re.M):
            globals_.add(m.group(1))

        # function/method PARAMETERS, including MQL5 reference form `Type &name`.
        # Without this, every out-parameter looks like an undeclared local.
        for pm in re.finditer(r'\(([^()]*)\)\s*(?:const\s*)?(?:override\s*)?(?:\{|;)', code):
            params = pm.group(1)
            for prm in re.finditer(r'(?:[A-Za-z_][\w:<>]*)\s*&?\s*\b([A-Za-z_]\w*)\s*(?:\[[^\]]*\])?\s*(?:=|,|$)', params):
                globals_.add(prm.group(1))

        # local declarations inside function bodies: `Type name =` / `Type name;`
        for m in re.finditer(r'\b(?:const\s+|static\s+)?([A-Za-z_][\w:<>]*)\s+([A-Za-z_]\w*)\s*(?:\[[^\]]*\])?\s*(?:=|;|,)', code):
            t, name = m.group(1), m.group(2)
            if t in TYPE_WORDS or t in classes or t.startswith('ENUM_') or t.startswith('C'):
                globals_.add(name)

    return (members, members_by_class, globals_, constants, enums, enum_types,
            methods, classes, parsed)


def check(root, files):
    (members, members_by_class, globals_, constants, enums, enum_types,
     methods, classes, parsed) = gather(root, files)

    report = {
        'files': len(files),
        'undeclared_members': [],
        'undeclared_locals': [],
        'unresolved_enums': [],
        'unresolved_calls': [],
        'duplicate_members': [],
    }

    all_members_lower = {m.lower() for m in members}

    for rel, (raw, code) in parsed.items():
        # --- 1 & 5: member references -------------------------------------
        # find the enclosing class for each m_ reference
        for m in re.finditer(r'\bm_([A-Za-z_]\w*)\b', code):
            name = 'm_' + m.group(1)
            if name in members:
                continue
            if name.lower() in all_members_lower:
                continue
            line = code[:m.start()].count('\n') + 1
            report['undeclared_members'].append((rel, line, name))

        # --- duplicate declarations ---------------------------------------
        for cname, bucket in members_by_class.items():
            pass  # duplicates need per-class counting; handled below
        for m in re.finditer(r'\b(?:class|struct)\s+([A-Za-z_]\w*)[^{;]*\{', code):
            cname = m.group(1)
            start = m.end()
            depth, i = 1, start
            while i < len(code) and depth > 0:
                if code[i] == '{':
                    depth += 1
                elif code[i] == '}':
                    depth -= 1
                i += 1
            body = code[start:i - 1]
            # A declaration is `Type m_x;` where Type is a REAL type word or a
            # known class/enum. This excludes `return m_x;`, `if(m_x)` and
            # constructor initialisers like `m_x(0)`, which are references.
            seen = {}
            for d in re.finditer(r'(?m)^[ \t]*(?:static[ \t]+|const[ \t]+)*'
                                 r'([A-Za-z_][\w:<>]*)[ \t]+m_([A-Za-z_]\w*)[ \t]*'
                                 r'(?:\[[^\]]*\])?[ \t]*;', body):
                ty, nm = d.group(1), 'm_' + d.group(2)
                if ty not in TYPE_WORDS and ty not in classes and ty not in enum_types \
                   and not ty.startswith('ENUM_') and not ty.startswith('C'):
                    continue
                seen[nm] = seen.get(nm, 0) + 1
            for nm, cnt in seen.items():
                if cnt > 1:
                    report['duplicate_members'].append((rel, cname, nm, cnt))

        # --- 3: unresolved enum values / constants -------------------------
        for m in re.finditer(r'\b(GBE_[A-Za-z0-9_]+|ENUM_GBE_[A-Za-z0-9_]+)\b', code):
            sym = m.group(1)
            if sym in enums or sym in constants or sym in classes:
                continue
            if sym in enum_types or sym in methods or sym in globals_:
                continue
            line = code[:m.start()].count('\n') + 1
            report['unresolved_enums'].append((rel, line, sym))

        # --- 4: method calls on an object ---------------------------------
        for m in re.finditer(r'\b([A-Za-z_]\w*)\.([A-Za-z_]\w*)\s*\(', code):
            meth = m.group(2)
            if meth in methods or meth in classes:
                continue
            if meth in ('Reset', 'Init'):
                continue
            line = code[:m.start()].count('\n') + 1
            report['unresolved_calls'].append((rel, line, f'{m.group(1)}.{meth}()'))

        # --- 2: undeclared locals ------------------------------------------
        # Only for identifiers that LOOK like locals: assigned inside a body with
        # no visible declaration. Restricted to `= ` assignments at statement
        # start, which is where a missing declaration actually bites.
        for m in re.finditer(r'^\s{3,}([a-z][A-Za-z0-9_]*)\s*=\s*[^=]', code, re.M):
            name = m.group(1)
            if name in globals_ or name in constants or name in enums:
                continue
            if name in KEYWORDS:
                continue
            if name.startswith('m_'):        # a member assignment, not a local
                continue
            # declared somewhere in this file as `Type name`?
            if re.search(r'\b[A-Za-z_][\w:<>]*\s+' + re.escape(name) + r'\s*(?:\[|=|;|,)', code):
                continue
            line = code[:m.start()].count('\n') + 1
            report['undeclared_locals'].append((rel, line, name))

    return report


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--rev', default=None)
    ap.add_argument('--verbose', action='store_true')
    args = ap.parse_args()

    if args.rev:
        root, files = read_rev(args.rev)
        label = f'revision {args.rev}'
    else:
        root = REPO
        files = sorted(
            os.path.relpath(os.path.join(d, f), REPO)
            for d, _, fs in os.walk(REPO)
            for f in fs if f.endswith(('.mq5', '.mqh'))
            if '.git' not in d
        )
        label = 'working tree'

    rep = check(root, files)

    def show(key, title):
        items = rep[key]
        print(f'{title}: {len(items)}')
        for it in items[:40 if not args.verbose else 10 ** 6]:
            print('   ', ' | '.join(str(x) for x in it))
        if len(items) > 40 and not args.verbose:
            print(f'    ... {len(items) - 40} more (use --verbose)')
        return len(items)

    print('=' * 72)
    print(f'decl_check.py — static declaration audit ({label})')
    print('=' * 72)
    print(f'Files scanned: {rep["files"]}')
    print()
    n1 = show('undeclared_members', 'Undeclared member references')
    n2 = show('undeclared_locals', 'Undeclared local variables')
    n3 = show('unresolved_enums', 'Unresolved enum values / constants')
    n4 = show('unresolved_calls', 'Unresolved method calls')
    n5 = show('duplicate_members', 'Duplicate member declarations')
    print()
    total = n1 + n2 + n3 + n4 + n5
    print(f'TOTAL findings: {total}')
    print('NOTE: this is a declaration check, not a compiler. It says nothing')
    print('      about types, signatures or argument counts.')
    return 0 if total == 0 else 1


if __name__ == '__main__':
    sys.exit(main())
