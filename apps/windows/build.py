# -*- coding: utf-8 -*-
import os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "src")
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)

compiler = os.path.join(r"C:\Windows\Microsoft.NET\Framework64\v4.0.30319", "c" + "sc.exe")
assert os.path.isfile(compiler), "framework compiler missing"

files = [os.path.join(SRC, f) for f in sorted(os.listdir(SRC)) if f.endswith(".cs")]
exe = os.path.join(OUT, "T-Cast-Fluent-v1.2.0.exe")

cmd = [
    compiler, "/nologo", "/target:winexe", "/platform:anycpu", "/optimize+", "/codepage:65001",
    "/utf8output",
    "/win32icon:" + os.path.join(HERE, "assets", "app.ico"),
    "/win32manifest:" + os.path.join(HERE, "app.manifest"),
    "/r:System.dll", "/r:System.Drawing.dll", "/r:System.Windows.Forms.dll", "/r:System.Core.dll",
    "/out:" + exe,
] + files

print("compiling", len(files), "C# files ->", exe)
r = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=120, creationflags=0x08000000)
print(r.stdout)
if r.stderr:
    print("STDERR:", r.stderr)
if r.returncode != 0:
    sys.exit("build failed rc=%d" % r.returncode)

size = os.path.getsize(exe)
print("BUILD OK! exe bytes =", size, f"({size/1024:.1f} KB)")
