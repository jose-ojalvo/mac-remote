#!/usr/bin/env python3
"""Code graph of Mac Remote for people and AI agents.

Writes docs/architecture/graph.json (machine-readable) and docs/architecture/graph.md
(Mermaid diagrams): modules, the types each file declares, which types each type uses,
sizes, and the layer every file belongs to. With --check it also fails when a dependency
crosses a layer boundary the wrong way (see docs/architecture/ARCHITECTURE.md).

It reads the Swift sources directly (declarations and references by name), so it needs no
build and runs in a second. It's a structural map, not a compiler: names shared by two
types (rare here) count as both.

  scripts/graph/generate.py            # regenerate
  scripts/graph/generate.py --check    # also enforce the layer rules (CI)
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "docs", "architecture")

# Module = deployable unit; folder → module.
MODULES = {
    "Packages/RemoteKit/Sources/RemoteKit": "RemoteKit",
    "Packages/RemoteKit/Sources/RemoteKitRTC": "RemoteKitRTC",
    "Packages/RemoteKit/Sources/AgentCore": "AgentCore",
    "Packages/RemoteKit/Sources/PhoneCore": "PhoneCore",
    "MacAgent/Sources": "MacAgent",
    "iOSApp/Sources": "iOSApp",
    "iOSBroadcast/Sources": "iOSBroadcast",
}
# Allowed module dependencies (the compiler enforces these too, through Package.swift and project.yml).
MODULE_DEPS = {
    "RemoteKit": [],
    "RemoteKitRTC": ["RemoteKit"],
    "AgentCore": ["RemoteKit"],
    "PhoneCore": ["RemoteKit"],
    "MacAgent": ["RemoteKit", "RemoteKitRTC", "AgentCore"],
    "iOSApp": ["RemoteKit", "RemoteKitRTC", "PhoneCore"],
    "iOSBroadcast": ["RemoteKit", "RemoteKitRTC"],
}

# Layers inside each module, innermost first. A file may only depend on its own layer or
# inner ones. Files are assigned by path prefix (folder) — see ARCHITECTURE.md.
LAYERS = ["Domain", "Application", "Adapters", "Presentation", "App"]
LAYER_RULES = json.load(open(os.path.join(os.path.dirname(__file__), "layers.json"), encoding="utf-8")) \
    if os.path.exists(os.path.join(os.path.dirname(__file__), "layers.json")) else {}

DECL = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|private|fileprivate|internal|open|final|nonisolated|indirect)\s+)*"
                  r"(class|struct|enum|protocol|actor|extension)\s+([A-Z]\w*)", re.M)
IDENT = re.compile(r"\b[A-Z]\w*\b")
STRINGS_AND_COMMENTS = re.compile(r'"""[\s\S]*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/')


def layer_of(module, path):
    for prefix, layer in sorted(LAYER_RULES.get(module, {}).items(), key=lambda item: -len(item[0])):
        if path.startswith(prefix):
            return layer
    return LAYER_RULES.get(module, {}).get("*", "Unassigned")


def scan():
    files = []
    for folder, module in MODULES.items():
        base = os.path.join(ROOT, folder)
        for dirpath, _, names in os.walk(base):
            for name in sorted(names):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(dirpath, name)
                rel = os.path.relpath(path, ROOT)
                source = open(path, encoding="utf-8").read()
                code = STRINGS_AND_COMMENTS.sub("", source)
                decls = [(kind, n) for kind, n in DECL.findall(code)]
                files.append({
                    "path": rel,
                    "module": module,
                    "layer": layer_of(module, os.path.relpath(path, base)),
                    "lines": source.count("\n") + 1,
                    "codeLines": sum(1 for line in code.splitlines() if line.strip()),
                    "declares": [{"kind": k, "name": n} for k, n in decls if k != "extension"],
                    "extends": sorted({n for k, n in decls if k == "extension"}),
                    "_idents": set(IDENT.findall(code)),
                })
    return files


def build(files):
    owner = {}
    for f in files:
        for d in f["declares"]:
            owner.setdefault(d["name"], f)
    types, edges = [], []
    for f in files:
        own = {d["name"] for d in f["declares"]}
        used = sorted(n for n in f["_idents"] if n in owner and n not in own)
        f["uses"] = used
        for d in f["declares"]:
            types.append({"name": d["name"], "kind": d["kind"], "file": f["path"], "module": f["module"], "layer": f["layer"]})
        for n in used:
            target = owner[n]
            edges.append({"from": f["path"], "to": target["path"], "type": n,
                          "fromModule": f["module"], "toModule": target["module"],
                          "fromLayer": f["layer"], "toLayer": target["layer"]})
        del f["_idents"]
    return types, edges


def violations(files, edges):
    problems = []
    for e in edges:
        if e["fromModule"] != e["toModule"] and e["toModule"] not in MODULE_DEPS[e["fromModule"]]:
            problems.append(f"{e['from']} → {e['to']} ({e['type']}): module {e['fromModule']} can't use {e['toModule']}")
        if e["fromModule"] == e["toModule"] and e["fromLayer"] in LAYERS and e["toLayer"] in LAYERS:
            if LAYERS.index(e["toLayer"]) > LAYERS.index(e["fromLayer"]):
                problems.append(f"{e['from']} → {e['to']} ({e['type']}): {e['fromLayer']} can't depend on {e['toLayer']}")
    return problems


def mermaid(files, edges):
    lines = ["# Code graph", "", "Generated by `scripts/graph/generate.py` — don't edit. Machine-readable version: `graph.json`.", ""]
    lines += ["## Modules", "", "```mermaid", "graph LR"]
    for module, deps in MODULE_DEPS.items():
        for dep in deps:
            lines.append(f"  {module} --> {dep}")
    lines += ["```", ""]
    lines += ["## Largest files", "", "| File | Layer | Code lines | Types |", "|---|---|---:|---|"]
    for f in sorted(files, key=lambda f: -f["codeLines"])[:15]:
        lines.append(f"| `{f['path']}` | {f['layer']} | {f['codeLines']} | {', '.join(d['name'] for d in f['declares'][:6])} |")
    lines.append("")
    for module in MODULES.values():
        mod_files = [f for f in files if f["module"] == module]
        lines += [f"## {module}", "", "```mermaid", "graph LR"]
        ids = {f["path"]: f"f{i}" for i, f in enumerate(mod_files)}
        by_layer = {}
        for f in mod_files:
            by_layer.setdefault(f["layer"], []).append(f)
        for layer, members in by_layer.items():
            lines.append(f"  subgraph {layer}")
            for f in members:
                lines.append(f"    {ids[f['path']]}[\"{os.path.basename(f['path'])}\"]")
            lines.append("  end")
        seen = set()
        for e in edges:
            if e["fromModule"] == module and e["toModule"] == module:
                key = (e["from"], e["to"])
                if key not in seen:
                    seen.add(key)
                    lines.append(f"  {ids[e['from']]} --> {ids[e['to']]}")
        lines += ["```", ""]
    return "\n".join(lines)


def main():
    files = scan()
    types, edges = build(files)
    problems = violations(files, edges)
    os.makedirs(OUT, exist_ok=True)
    graph = {"modules": MODULE_DEPS, "layers": LAYERS, "files": files, "types": types, "edges": edges, "violations": problems}
    with open(os.path.join(OUT, "graph.json"), "w", encoding="utf-8") as f:
        json.dump(graph, f, ensure_ascii=False, indent=1)
        f.write("\n")
    with open(os.path.join(OUT, "graph.md"), "w", encoding="utf-8") as f:
        f.write(mermaid(files, edges))
    print(f"{len(files)} files, {len(types)} types, {len(edges)} dependencies, {len(problems)} layer violations.")
    if "--check" in sys.argv and problems:
        print("\n".join(problems))
        sys.exit(1)


if __name__ == "__main__":
    main()
