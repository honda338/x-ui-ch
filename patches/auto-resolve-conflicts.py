#!/usr/bin/env python3
"""自动解决 x-ui-ch 补丁跨版本升级时已知的冲突模式，不认识的冲突留给人工。

用法: auto-resolve-conflicts.py [repo_dir]
退出码: 0 = 全部冲突已解（文件已写回，调用方需 git add）；2 = 仍有未解冲突。

已知模式（冲突标记里 ours = 新官方代码，theirs = 旧补丁）：
  1. go.mod              —— 两侧 require 行取并集（同一模块路径版本冲突时用 ours）
  2. internal/web/controller/dist.go
                         —— serveDistPage 签名取官方（ours，参数个数以官方为准），
                            读取行取补丁的 readDistPage(name)（外置 dist 热更新）
"""
import os
import re
import subprocess
import sys

BLOCK_RE = re.compile(
    r"^<<<<<<< [^\n]*\n(.*?)^=======\n(.*?)^>>>>>>> [^\n]*\n", re.S | re.M
)


def conflicted_files(repo):
    out = subprocess.run(
        ["git", "-C", repo, "diff", "--name-only", "--diff-filter=U"],
        capture_output=True, text=True, check=True,
    ).stdout
    return [l for l in out.splitlines() if l.strip()]


def gomod_key(line):
    s = line.strip()
    if not s or s.startswith("//") or s.startswith("require") or s in ("(", ")"):
        return None
    parts = s.split()
    if len(parts) < 2:
        return None
    return parts[0]


def resolve_gomod(ours, theirs):
    seen, out = set(), []
    for ln in ours:
        k = gomod_key(ln)
        if k:
            seen.add(k)
        out.append(ln)
    for ln in theirs:
        k = gomod_key(ln)
        if not k or k in seen:
            continue
        seen.add(k)
        out.append(ln)
    return out


def resolve_dist_go(ours, theirs):
    """签名取官方（ours），读文件的 body 行取补丁（theirs 里的 readDistPage）。"""
    sig = next((l for l in ours if re.search(r"func\s+\w+\(", l)), None)
    body = next((l for l in theirs if "readDistPage(" in l), None)
    if sig and body:
        return [sig, body]
    return None


def resolve_file(path, text):
    known = os.path.basename(path)
    remaining = [0]

    def repl(m):
        ours, theirs = m.group(1).splitlines(True), m.group(2).splitlines(True)
        if known == "go.mod":
            return "".join(resolve_gomod(ours, theirs))
        if known == "dist.go":
            r = resolve_dist_go(ours, theirs)
            if r is not None:
                return "".join(r)
        remaining[0] += 1
        return m.group(0)

    new_text = BLOCK_RE.sub(repl, text)
    return new_text, remaining[0]


def main():
    repo = sys.argv[1] if len(sys.argv) > 1 else "."
    files = conflicted_files(repo)
    if not files:
        print("   没有冲突文件")
        return 0
    unresolved = []
    for rel in files:
        p = os.path.join(repo, rel)
        with open(p, encoding="utf-8", newline="") as f:
            text = f.read()
        new_text, left = resolve_file(rel, text)
        if left:
            unresolved.append(rel)
            continue
        with open(p, "w", encoding="utf-8", newline="") as f:
            f.write(new_text)
        print(f"   自动解决: {rel}")
    if unresolved:
        print("!! 以下冲突不在已知模式内，需要人工：" + " ".join(unresolved))
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
