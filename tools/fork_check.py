#!/usr/bin/env python3
"""Fork pre-push check: catches the mistakes that kept breaking `flutter
analyze` in this fork, without needing Flutter. Run from the repo root:

    python3 tools/fork_check.py

Checks (each one has broken a release before; 4 also catches a field defined twice):
  1. package imports that pubspec.yaml doesn't declare (e.g. the plain
     `cached_network_image` when the project uses `cached_network_image_ce`)
  2. a string getter defined twice in the fork's string classes
  3. two icons in the retrowave glyph map that are the same character
     (Material Symbols has aliases: `theaters` == `local_movies`)
  4. a static and an instance member with the same name in one class
  5. the version in lib/retrowave_version.dart without release notes

Exit code 1 when something was found.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LIB = ROOT / "lib"
problems: list[str] = []


def report(path: pathlib.Path, line: int, text: str) -> None:
    problems.append(f"{path.relative_to(ROOT)}:{line}: {text}")


def dart_files(*dirs: str):
    for d in dirs:
        base = ROOT / d
        if base.exists():
            yield from (p for p in base.rglob("*.dart") if not p.name.endswith((".g.dart", ".freezed.dart")))


# 1. Undeclared packages -----------------------------------------------------
def declared_packages(main_only: bool = False) -> set[str]:
    # Upstream imports these platform packages directly (pulled in by their
    # parent plugins).
    names = {"flutter", "flutter_test", "flutter_localizations", "flutter_driver", "integration_test", "plezy",
             "shared_preferences_foundation"}
    section = None
    for raw in (ROOT / "pubspec.yaml").read_text(encoding="utf-8").splitlines():
        if re.match(r"^\S", raw):
            section = raw.split(":")[0].strip()
            continue
        m = re.match(r"^  ([A-Za-z_][\w]*)\s*:", raw)
        allowed = ("dependencies", "dependency_overrides") if main_only else (
            "dependencies", "dev_dependencies", "dependency_overrides")
        if m and section in allowed:
            names.add(m.group(1))
    return names


def check_imports() -> None:
    declared = declared_packages()
    main = declared_packages(main_only=True)
    for path in dart_files("lib", "test"):
        in_lib = path.relative_to(ROOT).parts[0] == "lib"
        for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            m = re.match(r"""^\s*(?:import|export)\s+['"]package:([\w]+)/""", line)
            if m and m.group(1) not in declared:
                report(path, i, f"package '{m.group(1)}' is not in pubspec.yaml")
            elif m and in_lib and m.group(1) not in main and m.group(1) not in (
                    "flutter_test", "flutter_driver", "integration_test"):
                # A dev dependency can't be used by the app itself.
                report(path, i, f"package '{m.group(1)}' is only a dev dependency")


# 2. Duplicate string getters ------------------------------------------------
STRING_FILES = ["lib/i18n/retro_strings.dart", "lib/screens/youtube/youtube_strings.dart"]


def check_strings() -> None:
    for rel in STRING_FILES:
        path = ROOT / rel
        if not path.exists():
            continue
        seen: dict[str, int] = {}
        for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            m = re.match(r"^  static\s+[\w<>?, ]+?\s+(?:get\s+)?(\w+)\s*(?:=>|\(|=)", line)
            if not m:
                continue
            name = m.group(1)
            if name in seen:
                report(path, i, f"'{name}' is already defined on line {seen[name]}")
            else:
                seen[name] = i


# 3. Glyph map: same character twice ------------------------------------------
def check_glyphs() -> None:
    path = LIB / "widgets" / "retro_glyphs.dart"
    codes_file = ROOT / "tools" / "material_symbols_rounded.codepoints"
    if not path.exists() or not codes_file.exists():
        return
    codes = {}
    for raw in codes_file.read_text(encoding="utf-8").splitlines():
        parts = raw.split()
        if len(parts) == 2:
            codes[parts[0]] = parts[1]
    seen: dict[str, tuple[str, int]] = {}
    for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        m = re.match(r"^\s+Symbols\.(\w+?)(_rounded|_outlined|_sharp)?\s*:", line)
        if not m:
            continue
        name = m.group(1)
        code = codes.get(name)
        if code is None:
            continue
        if code in seen and seen[code][0] != name:
            report(path, i, f"Symbols.{name} is the same character as Symbols.{seen[code][0]} (line {seen[code][1]})")
        elif code in seen:
            report(path, i, f"Symbols.{name} is mapped twice (line {seen[code][1]})")
        else:
            seen[code] = (name, i)


# 4. Static / instance name clashes --------------------------------------------------
MEMBER = re.compile(
    r"^  (?=\S)(static\s+)?(?:(?:const|final|late|external|abstract|override)\s+)*"
    r"(?:[\w<>?,\s\[\]()]+?\s+)?(?:get\s+|set\s+)?(_?[a-zA-Z]\w*)\s*(=>|\(|=|;|\{)"
)
SKIP_NAMES = {"if", "for", "while", "switch", "return", "case", "await", "super", "this", "assert", "build"}


def check_classes() -> None:
    for path in dart_files("lib"):
        text = path.read_text(encoding="utf-8")
        lines = text.splitlines()
        depth = 0
        in_class = False
        statics: dict[str, int] = {}
        instance: dict[str, int] = {}
        setters: set[str] = set()
        for i, line in enumerate(lines, 1):
            stripped = line.strip()
            if depth == 0 and re.match(r"^(abstract\s+|final\s+|base\s+|sealed\s+)*(class|mixin|enum)\s", stripped):
                in_class, statics, instance, setters = True, {}, {}, set()
            if in_class and depth == 1 and not stripped.startswith(("//", "*", "@")):
                m = MEMBER.match(line)
                if m and m.group(2) not in SKIP_NAMES and " set " not in f" {line} ":
                    name = m.group(2)
                    is_getter = " get " in f" {line} "
                    target = statics if m.group(1) else instance
                    other = instance if m.group(1) else statics
                    if name in other and name not in ("Function", "async"):
                        report(path, i, f"'{name}' is both static and instance (line {other[name]})")
                    elif (
                        name in target
                        and not is_getter
                        and re.search(r"\b(const|final)\s", line)
                        and re.search(rf"\b{re.escape(name)}\s*=", line)
                    ):
                        # A field (const/final) declared twice in one class.
                        report(path, i, f"'{name}' is defined twice (line {target[name]})")
                    else:
                        target.setdefault(name, i)
            # Brace depth, ignoring strings and comments roughly.
            code = re.sub(r"'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\"|//.*$", "", line)
            depth += code.count("{") - code.count("}")
            if depth <= 0:
                depth = 0
                in_class = False


# 5. Release notes for the version -------------------------------------------
def check_when_complete() -> None:
    """`whenComplete(() => map.remove(key))` returns the removed value; when
    that is the future itself (an in-flight map), the future waits on itself
    and never completes. Write such callbacks with a block body."""
    pattern = re.compile(r"whenComplete\(\s*\(\)\s*=>\s*[\w.]+\.remove\(")
    for path in dart_files("lib"):
        for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if pattern.search(line):
                report(path, i, "whenComplete(() => x.remove(...)) can wait on itself; use a block body")


def check_if_case_and() -> None:
    """`if (a && b case final x)` puts the pattern on the whole `a && b` (a
    bool), not on `b`. Compute the value first."""
    pattern = re.compile(r"\bif \(\s*!?[\w.]+\s*(&&|\|\|)\s*.*?\bcase\b")
    for path in dart_files("lib"):
        for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if pattern.search(line):
                report(path, i, "if (a && b case ...) matches the whole bool; compute the value first")


# Prefs that stay out of the settings backup on purpose (caches, keys).
BACKUP_EXEMPT = {"cleanedOldImageCache", "supporterEntitlementCached", "mdblistApiKey", "omdbApiKey"}


def check_settings_backup() -> None:
    """Every pref declared in settings_service.dart must be named a second
    time, in the backup list. A new setting that is missing there is lost
    when the user restores a backup."""
    path = LIB / "services" / "settings_service.dart"
    if not path.exists():
        return
    text = path.read_text(encoding="utf-8")
    for m in re.finditer(r"static const (\w+) = \w*Pref(?:<[^>]*>)?\(", text):
        name = m.group(1)
        if name in BACKUP_EXEMPT:
            continue
        if len(re.findall(r"\b" + name + r"\b", text)) < 2:
            line = text.count("\n", 0, m.start()) + 1
            report(path, line, f"pref {name} is not in the settings backup list (or add it to BACKUP_EXEMPT in fork_check.py)")


def check_settings_search_index() -> None:
    """The index of the Settings search box must match the settings screens
    (tools/gen_settings_search.py)."""
    import subprocess
    gen = pathlib.Path(__file__).resolve().parent / "gen_settings_search.py"
    if not gen.exists():
        return
    result = subprocess.run([sys.executable, str(gen), "--check"], capture_output=True, text=True)
    if result.returncode != 0:
        report(gen, 1, result.stdout.strip() or "settings search index check failed")


def check_getter_arrow() -> None:
    """A getter written `get x = ...` instead of `get x => ...` (a replace that
    dropped the arrow) breaks the whole file."""
    pattern = re.compile(r"\bget \w+ = ")
    for path in dart_files("lib"):
        for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if pattern.search(line):
                report(path, i, "getter with '=' instead of '=>'")


def check_conditional_null_index() -> None:
    """`c ? a?['x'] : b` doesn't parse: the `?[` reads as a second `? :`."""
    pattern = re.compile(r" \? [^;:]*\?\[[^;]*\s:\s")
    for path in dart_files("lib"):
        for i, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if pattern.search(line) and not line.lstrip().startswith("//"):
                report(path, i, "null-aware index `?[` inside a `? :`; use a variable")


def check_release_notes() -> None:
    version_file = LIB / "retrowave_version.dart"
    if not version_file.exists():
        return
    m = re.search(r"'(\d+(?:\.\d+)+)'", version_file.read_text(encoding="utf-8"))
    if m and not (ROOT / "release-notes" / f"{m.group(1)}.md").exists():
        report(version_file, 1, f"no release-notes/{m.group(1)}.md for version {m.group(1)}")


def main() -> int:
    check_imports()
    check_strings()
    check_glyphs()
    check_classes()
    check_when_complete()
    check_if_case_and()
    check_settings_backup()
    check_settings_search_index()
    check_getter_arrow()
    check_conditional_null_index()
    check_release_notes()
    if problems:
        print("Fork check found problems:")
        for p in problems:
            print("  " + p)
        return 1
    print("Fork check: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
