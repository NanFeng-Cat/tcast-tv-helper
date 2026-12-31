# -*- coding: utf-8 -*-
import os, sys, glob, subprocess, zipfile, shutil

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, "app")
RES = os.path.join(APP, "res")
SRC = os.path.join(APP, "src")
BUILD = os.path.join(HERE, "build")
DEPS = os.path.join(HERE, "deps")

SDK = r"D:\Android SDK"
BT = os.path.join(SDK, "build-tools", "36.0.0")
ANDROID_JAR = os.path.join(SDK, "platforms", "android-36", "android.jar")
JBR = r"D:\Android Studio\jbr"
JAVA = os.path.join(JBR, "bin", "java.exe")
JAVAC = os.path.join(JBR, "bin", "javac.exe")
JAR = os.path.join(JBR, "bin", "jar.exe")
KEYTOOL = os.path.join(JBR, "bin", "keytool.exe")
AAPT2 = os.path.join(BT, "aapt2.exe")
ZIPALIGN = os.path.join(BT, "zipalign.exe")
D8_JAR = os.path.join(BT, "lib", "d8.jar")
APKSIGNER_JAR = os.path.join(BT, "lib", "apksigner.jar")

CF = 0x08000000
KEYSTORE = os.environ.get("TCAST_KEYSTORE", os.path.join(BUILD, "tcast-sign.keystore"))
KS_PASS = os.environ.get("TCAST_KS_PASS", "")
_pass_file = KEYSTORE + ".pass.txt"
if not KS_PASS and os.path.isfile(_pass_file):
    KS_PASS = open(_pass_file, encoding="utf-8").read().strip()
if not KS_PASS:
    import secrets as _secrets
    KS_PASS = _secrets.token_hex(16)
    os.makedirs(BUILD, exist_ok=True)
    with open(_pass_file, "w", encoding="utf-8") as _f:
        _f.write(KS_PASS)
ALIAS = "tcast"


def run(cmd, timeout=180):
    print("RUN:", " ".join(os.path.basename(c) if os.path.isfile(c) and c.endswith(".exe") else (os.path.basename(c) if len(c) < 40 else c[:40] + "...") for c in cmd[:4]), "...")
    r = subprocess.run(cmd, capture_output=True, timeout=timeout, creationflags=CF)
    out = r.stdout.decode("utf-8", errors="replace")
    err = r.stderr.decode("utf-8", errors="replace")
    # javac sometimes emits locale-charset messages; try gbk fallback if mojibake
    if "\ufffd" in out or "?" in out and err:
        pass
    if r.returncode != 0:
        print("FAILED rc=", r.returncode)
        print("STDOUT:\n", out)
        print("STDERR:\n", err)
        # retry decode stderr as gbk in case javac localized output
        try:
            err_g = r.stderr.decode("gbk")
            if err_g != err:
                print("STDERR(gbk):\n", err_g)
        except Exception:
            pass
        raise RuntimeError("command failed")
    if err.strip():
        # suppress javac source 8 obsolete notes if only warning
        pass
    return out, err


def gen_icons():
    from PIL import Image, ImageDraw
    for dpi, sz in [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)]:
        d = os.path.join(RES, "mipmap-" + dpi)
        os.makedirs(d, exist_ok=True)
        S = sz * 4
        im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
        dr = ImageDraw.Draw(im)
        # rounded square blue-violet glass gradient background
        for y in range(S):
            t = y / S
            r = int(12 + (40 - 12) * t)
            g = int(96 + (120 - 96) * t)
            b = int(225 + (255 - 225) * t)
            dr.line([(0, y), (S, y)], fill=(r, g, b, 255))
        # round mask
        mask = Image.new("L", (S, S), 0)
        md = ImageDraw.Draw(mask)
        md.rounded_rectangle([0, 0, S - 1, S - 1], radius=int(S * 0.24), fill=255)
        im.putalpha(mask)
        dr = ImageDraw.Draw(im)
        # TV screen outline
        x0, y0, x1, y1 = int(S * 0.20), int(S * 0.27), int(S * 0.80), int(S * 0.68)
        dr.rounded_rectangle([x0, y0, x1, y1], radius=int(S * 0.08), outline=(255, 255, 255, 245), width=max(3, int(S * 0.045)))
        # stand
        dr.line([(int(S * 0.5), y1), (int(S * 0.5), int(S * 0.78))], fill=(255, 255, 255, 235), width=max(3, int(S * 0.04)))
        dr.line([(int(S * 0.37), int(S * 0.78)), (int(S * 0.63), int(S * 0.78))], fill=(255, 255, 255, 235), width=max(3, int(S * 0.04)))
        # signal arcs on top right of screen
        cx, cy = int(S * 0.63), int(S * 0.45)
        for rad, a in [(0.09, 255), (0.16, 190)]:
            rr = S * rad
            dr.arc([cx - rr, cy - rr, cx + rr, cy + rr], start=-135, end=-45, fill=(180, 240, 255, a), width=max(3, int(S * 0.035)))
        im = im.resize((sz, sz), Image.Resampling.LANCZOS)
        im.save(os.path.join(d, "ic_launcher.png"), "PNG")
    print("icons generated")


def make_out_dir_clean(p):
    if os.path.exists(p):
        shutil.rmtree(p)
    os.makedirs(p, exist_ok=True)


def main():
    os.makedirs(BUILD, exist_ok=True)
    gen_icons()

    # 1. aapt2 compile resources
    compiled_zip = os.path.join(BUILD, "compiled_res.zip")
    if os.path.exists(compiled_zip):
        os.remove(compiled_zip)
    run([AAPT2, "compile", "--dir", RES, "-o", compiled_zip])

    # 2. aapt2 link
    r_src = os.path.join(BUILD, "r_src")
    make_out_dir_clean(r_src)
    base_apk = os.path.join(BUILD, "base.apk")
    if os.path.exists(base_apk):
        os.remove(base_apk)
    run([
        AAPT2, "link",
        "-o", base_apk,
        "-I", ANDROID_JAR,
        "--manifest", os.path.join(APP, "AndroidManifest.xml"),
        "--java", r_src,
        "--min-sdk-version", "26",
        "--target-sdk-version", "34",
        "--auto-add-overlay",
        compiled_zip,
    ])

    # 3. javac compile app sources + generated R.java + dependency R.java
    classes_dir = os.path.join(BUILD, "classes")
    make_out_dir_clean(classes_dir)

    java_files = []
    for root, _, files in os.walk(SRC):
        for fn in files:
            if fn.endswith(".java") and fn not in ("ProtocolSelfTestMain.java", "GoldenVectors.java"):
                java_files.append(os.path.join(root, fn))
    for root, _, files in os.walk(r_src):
        for fn in files:
            if fn.endswith(".java"):
                java_files.append(os.path.join(root, fn))
    rgen = os.path.join(DEPS, "rgen")
    for root, _, files in os.walk(rgen):
        for fn in files:
            if fn.endswith(".java"):
                java_files.append(os.path.join(root, fn))

    dep_jars = open(os.path.join(DEPS, "classpath.txt"), encoding="utf-8").read().splitlines()
    cp = ";".join([ANDROID_JAR, classes_dir] + dep_jars)

    javac_cmd = [JAVAC, "-J-Duser.language=en", "-Xlint:-options", "-Xlint:-unchecked", "-encoding", "UTF-8",
                 "--release", "8", "-cp", cp, "-d", classes_dir] + java_files
    r = subprocess.run(javac_cmd, capture_output=True, timeout=180, creationflags=CF)
    if r.returncode != 0:
        print("JAVAC FAILED:")
        print(r.stdout.decode("utf-8", errors="replace"))
        print(r.stderr.decode("utf-8", errors="replace"))
        print(r.stderr.decode("gbk", errors="replace"))
        sys.exit(1)
    print("javac OK, compiled %d sources" % len(java_files))

    # 4. package app classes into jar, then run D8 with all dependency jars
    app_classes_jar = os.path.join(BUILD, "app-classes.jar")
    if os.path.exists(app_classes_jar):
        os.remove(app_classes_jar)
    run([JAR, "cf", app_classes_jar, "-C", classes_dir, "."])

    dex_dir = os.path.join(BUILD, "dex")
    make_out_dir_clean(dex_dir)
    inputs = [app_classes_jar] + [j for j in dep_jars if os.path.isfile(j)]
    d8_cmd = [JAVA, "-Xmx2048m", "-cp", D8_JAR, "com.android.tools.r8.D8", "--release", "--min-api", "26",
              "--lib", ANDROID_JAR, "--output", dex_dir] + inputs
    r = subprocess.run(d8_cmd, capture_output=True, timeout=300, creationflags=CF)
    if r.returncode != 0:
        print("D8 FAILED:")
        print(r.stdout.decode("utf-8", errors="replace")[-5000:])
        print(r.stderr.decode("utf-8", errors="replace")[-5000:])
        sys.exit(1)
    dex_out = os.path.join(dex_dir, "classes.dex")
    print("D8 OK, classes.dex bytes =", os.path.getsize(dex_out))
    d8_warnings = r.stderr.decode("utf-8", errors="replace").strip()
    if d8_warnings:
        print("D8 messages (non-fatal):\n", d8_warnings[:2000])

    # 5. inject classes.dex into base.apk
    with_dex = os.path.join(BUILD, "with_dex.apk")
    if os.path.exists(with_dex):
        os.remove(with_dex)
    with zipfile.ZipFile(base_apk, "r") as zin, zipfile.ZipFile(with_dex, "w", compression=zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            zout.writestr(item, zin.read(item.filename))
        zout.writestr("classes.dex", open(dex_out, "rb").read())

    # 6. zipalign
    aligned = os.path.join(BUILD, "aligned.apk")
    if os.path.exists(aligned):
        os.remove(aligned)
    run([ZIPALIGN, "-f", "4", with_dex, aligned])

    # 7. keystore (create if missing)
    if not os.path.isfile(KEYSTORE):
        run([KEYTOOL, "-genkeypair", "-v", "-keystore", KEYSTORE, "-storepass", KS_PASS, "-keypass", KS_PASS,
             "-alias", ALIAS, "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000",
             "-dname", "CN=YufengLab, OU=Dev, O=YufengLab, C=CN"])
        print("keystore generated")

    out_dir = os.path.join(HERE, "out")
    os.makedirs(out_dir, exist_ok=True)
    final_apk = os.path.join(out_dir, "T-Cast-Glass-v1.2.0.apk")
    if os.path.exists(final_apk):
        os.remove(final_apk)

    sign_cmd = [JAVA, "-jar", APKSIGNER_JAR, "sign", "--ks", KEYSTORE, "--ks-key-alias", ALIAS,
                "--ks-pass", "pass:" + KS_PASS, "--key-pass", "pass:" + KS_PASS,
                "--min-sdk-version", "26", "--out", final_apk, aligned]
    run(sign_cmd)

    vout, _ = run([JAVA, "-jar", APKSIGNER_JAR, "verify", "--verbose", final_apk])
    print("=== apksigner verify ===")
    print(vout)

    bout, _ = run([AAPT2, "dump", "badging", final_apk])
    print("=== aapt2 badging (head) ===")
    print("\n".join(bout.splitlines()[:14]))

    sz = os.path.getsize(final_apk)
    print("APK BUILD SUCCESS:", final_apk, sz, "bytes (%.2f MB)" % (sz / 1048576.0))


if __name__ == "__main__":
    main()
