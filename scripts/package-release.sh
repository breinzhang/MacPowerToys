#!/bin/bash
set -euo pipefail
[[ $# == 1 ]] || { echo "用法: $0 <空输出目录>" >&2; exit 2; }
mkdir -p "$1"
output=$(cd "$1" && pwd -P)
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export HOMEBREW_NO_AUTO_UPDATE=1
exec /usr/bin/python3 -u - "$output" <<'PY'
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile


def require(ok, detail):
    if not ok:
        raise SystemExit(f"校验失败：{detail}")


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


out = Path(sys.argv[1])
require(not any(out.iterdir()), "需要空输出目录")
require(not run("git", "status", "--porcelain"), "请先提交工作树改动")
brew = run("brew", "--version")
manifest = dict(
    date=datetime.datetime.now(datetime.timezone.utc).isoformat(),
    revision=run("git", "rev-parse", "HEAD"),
    developerDir=os.environ["DEVELOPER_DIR"],
    xcode=run("xcodebuild", "-version"),
    sdk=run("xcrun", "--sdk", "macosx", "--show-sdk-version"),
    swift=run("xcrun", "swiftc", "--version"),
    python=sys.version, host=run("sw_vers"), homebrew=brew,
    brewRevision=run("git", "-C", run("brew", "--repository"), "rev-parse", "HEAD"),
    sources=["https://developer.apple.com/news/releases/", "https://support.apple.com/en-us/100100",
             "https://github.com/Homebrew/brew/releases/latest", "https://www.swift.org/install/macos/"],
    frozen=False, compatibility="packaging/COMPATIBILITY.md", thirdPartyLicenses=[],
    inputs={str(p): sha(p) for p in map(Path, ["Package.swift", "Info.plist", "App.xcconfig",
                                             "MacPowerToys.xcodeproj/project.pbxproj"])},
    dependencyLocks={str(p): sha(p) for p in map(Path, run("git", "ls-files", "*Package.resolved").splitlines())},
)
manifest["B2"] = ("待核对最新正式版本和验收结果" if re.fullmatch(r"Homebrew \d+\.\d+\.\d+", brew)
                  else "Homebrew 含开发后缀或版本未知，不符合 B2 正式冻结要求")
print(brew, manifest["B2"])
expected = plistlib.loads(Path("Info.plist").read_bytes())
version = expected["CFBundleShortVersionString"]
require(re.fullmatch(r"\d+\.\d+\.\d+", version), version)
manifest.update(version=version, build=expected["CFBundleVersion"], bundleID="com.breinzhang.MacPowerToys")
template = Path("packaging/homebrew/Casks/macpowertoys.rb").read_text()
require(f'  version "{version}"\n' in template and template.count("SHA256_PENDING_FREEZE") == 1, "Cask 版本或摘要占位符")


def inspect(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    for key, value in dict(CFBundleIdentifier=manifest["bundleID"], CFBundleExecutable="MacPowerToys",
                           CFBundleShortVersionString=version, CFBundleVersion=manifest["build"],
                           LSMinimumSystemVersion="26.0").items():
        require(info.get(key) == value, key)
        print(key, value)
    require(info.get("NSMicrophoneUsageDescription", "").strip(), "麦克风用途")
    require("NSAppTransportSecurity" not in info, "ATS")
    print(info["NSMicrophoneUsageDescription"], "ATS 默认")
    main = app / "Contents/MacOS/MacPowerToys"
    binaries = {}
    for path in sorted(app.rglob("*")):
        if path.is_symlink():
            require(path.resolve(strict=True).is_relative_to(app), path)
            continue
        if not path.is_file():
            continue
        kind = run("file", "-b", path)
        if "Mach-O" not in kind:
            continue
        print(path, kind)
        arch = run("xcrun", "lipo", "-archs", path)
        build = run("xcrun", "vtool", "-show-build", path)
        print("lipo -archs", arch, build, sep="\n")
        require(arch == "arm64" and "LC_BUILD_VERSION" in build and
                re.findall(r"\bminos\s+(\S+)", build) == ["26.0"] and
                re.findall(r"\bplatform\s+(\S+)", build) == ["MACOS"], path)
        deps = run("xcrun", "otool", "-L", path)
        commands = run("xcrun", "otool", "-l", path)
        print(deps)
        paths = re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset", commands)
        require(len(paths) == commands.count("cmd LC_RPATH"), path)
        print("LC_RPATH", paths)
        loads = [line.strip().split(" (compatibility version")[0] for line in deps.splitlines()[1:]]
        if "cmd LC_ID_DYLIB" in commands:
            loads = loads[1:]
        binaries[path] = (loads, paths, "executable" in kind)
    require(main in binaries and binaries[main][2] and os.access(main, os.X_OK), main)

    def local(name, loader, executable):
        for prefix, base in [("@loader_path/", loader.parent), ("@executable_path/", executable.parent)]:
            if name.startswith(prefix):
                dest = (base / name[len(prefix):]).resolve()
                require(dest.is_relative_to(app), name)
                return dest
        raise SystemExit(f"不支持的路径：{name}")

    checked = set()

    def walk(path, executable, inherited, visited):
        if path in visited:
            return
        visited.add(path)
        checked.add(path)
        loads, paths, _ = binaries[path]
        roots = [local(p, path, executable) for p in paths] + inherited
        for name in loads:
            require(not re.search("rosetta|x86_64|i386", name, re.I), name)
            if name.startswith(("/System/Library/", "/usr/lib/")) and ".." not in Path(name).parts:
                continue
            if name.startswith("@rpath/"):
                targets = [(root / name[7:]).resolve() for root in roots]
                target = next((p for p in targets if p.exists()), None)
            else:
                target = local(name, path, executable)
            require(target in binaries, name)
            walk(target, executable, roots, visited)

    for path, (_, _, executable) in binaries.items():
        if executable:
            walk(path, path, [], set())
    for path in binaries.keys() - checked:
        walk(path, main, [], set())
    return set(binaries) - {main}


def verify(app):
    subprocess.check_call(["codesign", "--verify", "--deep", "--strict", "--verbose=2", app])
    display = subprocess.check_output(["codesign", "--display", "--verbose=4", app],
                                      stderr=subprocess.STDOUT, text=True)
    print(display)
    require("Signature=adhoc" in display, app)
    print(run(app / "Contents/MacOS/MacPowerToys", "--self-check"))


with tempfile.TemporaryDirectory(dir=out) as tmp:
    work = Path(tmp)
    flags = ["-configuration", "Release", "-sdk", "macosx", "-destination", "generic/platform=macOS",
             "ARCHS=arm64", "MACOSX_DEPLOYMENT_TARGET=26.0", "CODE_SIGNING_ALLOWED=NO"]
    manifest["flags"] = flags
    subprocess.check_call(["xcodebuild", "-quiet", "-project", "MacPowerToys.xcodeproj",
                           "-scheme", "MacPowerToys", "-derivedDataPath", work, "-disableAutomaticPackageResolution",
                           *flags, "build"])
    app = work / "Build/Products/Release/MacPowerToys.app"
    print("签名前")
    nested = inspect(app)
    bundles = {p for binary in nested for p in binary.parents if p.is_relative_to(app)
               and p.suffix in {".framework", ".app", ".xpc", ".appex", ".bundle", ".plugin"}}
    for code in sorted(nested | bundles | {app}, key=lambda p: -len(p.parts)):
        subprocess.check_call(["codesign", "--force", "--sign", "-", code])
    verify(app)
    assessment = subprocess.run(["spctl", "--assess", "--type", "execute", "--verbose=4", app],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    manifest["spctl"] = dict(exit=assessment.returncode, output=assessment.stdout.strip())
    print("Gatekeeper 独立评估，未经公证", manifest["spctl"])
    archive = out / f"MacPowerToys-{version}-arm64.zip"
    subprocess.check_call(["ditto", "-c", "-k", "--keepParent", app, archive])
    unpack = work / "unpack"
    unpack.mkdir()
    subprocess.check_call(["ditto", "-x", "-k", archive, unpack])
    restored = unpack / app.name
    print("ZIP 解包后")
    inspect(restored)
    verify(restored)
    digest = sha(archive)
    manifest.update(archive=archive.name, sha256=digest)
    checksum = archive.name + ".sha256"
    (out / checksum).write_text(f"{digest}  {archive.name}\n")
    subprocess.check_call(["shasum", "-a", "256", "-c", checksum], cwd=out)
    cask = out / "Casks/macpowertoys.rb"
    cask.parent.mkdir()
    cask.write_text(template.replace("SHA256_PENDING_FREEZE", digest))
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    print(digest, archive.name)
PY
