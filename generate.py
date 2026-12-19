"""Adapt pinned upstream safety rules, coordinate mapping and RPC types."""
from pathlib import Path
import re, shutil, subprocess

root = Path("upstream")
out = Path("Notices")
out.mkdir(exist_ok=True)
sources = []
for repo in sorted(root.iterdir()):
    sha = subprocess.check_output(["git", "-C", repo, "rev-parse", "HEAD"], text=True).strip()
    url = subprocess.check_output(["git", "-C", repo, "remote", "get-url", "origin"], text=True).strip()
    sources.append(f"{repo.name} {url} {sha}")
    for name in ["LICENSE", "LICENSE-MIT", "NOTICE", "THIRD_PARTY_NOTICES.md"]:
        if (repo/name).is_file():
            shutil.copy(repo/name, out/(repo.name+"-"+name))
(out/"sources.txt").write_text("\n".join(sources)+"\nLocal Dive 0.1.0 Apache-2.0. See README for modifications.\n")
safety = (root/"openskydive/apps/desktop/src-tauri/src/agent/safety.rs").read_text()
rules = []
for name in ["DENY_TEXT_RE","RISKY_WORDS_RE","MILD_WORDS_RE"]:
    pattern = re.search(r'r"([^"]+)"',safety.split("static "+name)[1])[1]
    rules.append(f'{name} = re.compile({pattern!r})')
Path("rules.py").write_text("# Adapted from OpenSkydive safety.rs\nimport re\n"+"\n".join(rules)+"\n")
rpc = (root/"icode-dive/desktop/src/shared/rpc.ts").read_text()
swift = "// Generated from iCode Dive shared/rpc.ts and DeskDive desktop/geometry.rs\nimport Foundation\n"
for name in ["RpcRequest","RpcError","RpcResponse"]:
    fields = rpc.split("export interface "+name+" {")[1].split("}")[0]
    swift += "struct "+name+": Codable {\n"
    for field,optional,kind in re.findall(r'(\w+)(\??): ([^;]+);',fields):
        if field == "data": continue
        typ = dict(jsonrpc="String",id="Int",params="[String:String]",result="[String:String]",error="RpcError",code="Int",message="String",method="String")[field]
        swift += "    var "+field+": "+typ+("?" if optional else "")+"\n"
    swift += "}\n"
geo = (root/"DeskDive/src/desktop/geometry.rs").read_text()
assert "(v * f64::from(size - 1)).round()" in geo
swift += """
// DeskDive NormPoint::to_pixel, inclusive bounds translated to Swift.
func axis(_ v: Double, _ size: Int) -> CGFloat {
    precondition((0...1).contains(v) && size > 0)
    return CGFloat((v * Double(size - 1)).rounded())
}
"""
Path("Bridge.swift").write_text(swift)
