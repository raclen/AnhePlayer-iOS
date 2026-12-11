#!/usr/bin/env python3
"""校验实际发布的 AnhePlayer 未签名 IPA；不替代设备签名和安装验收。"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import stat
import struct
import zipfile


APP = "Payload/AnhePlayer.app"
ASSETS = ("Info.plist", "AnhePlayer", "Assets.car", "lx-bridge.js", "dawn.m4a", "dusk.m4a")
WMA = ("WMA-Licenses/NOTICE.md", "WMA-Licenses/LICENSE.LGPL-3.0", "WMA-Licenses/LICENSE.GPL-3.0")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify_executable(binary):
    require(len(binary) >= 32, "主程序 Mach-O 截断")
    magic, cpu, subtype, kind, count, length, _, _ = struct.unpack_from("<8I", binary)
    require((magic, cpu, subtype & 0xffffff, kind) == (0xfeedfacf, 0x100000c, 0, 2), "主程序不是通用 arm64 设备可执行文件")
    pos, end = 32, 32 + length
    require(end <= len(binary) and 0 < count <= length // 8, "主程序 Mach-O 加载命令无效")
    platform = entry = None
    for _ in range(count):
        require(pos + 8 <= end, "主程序 Mach-O 加载命令截断")
        command, size = struct.unpack_from("<2I", binary, pos)
        require(size >= 8 and size % 8 == 0 and pos + size <= end, "主程序 Mach-O 加载命令长度无效")
        if command == 0x32:  # LC_BUILD_VERSION
            require(size >= 24 and platform is None, "主程序构建平台无效")
            platform = struct.unpack_from("<2I", binary, pos + 8)
        elif command == 0x80000028:  # LC_MAIN
            require(size == 24 and entry is None, "主程序入口无效")
            entry = struct.unpack_from("<Q", binary, pos + 8)[0]
        elif command & 0x7fffffff in (0xc, 0x18, 0x1f, 0x20, 0x23):  # LC_LOAD_*_DYLIB
            require(size >= 24, "主程序动态依赖损坏")
            offset = struct.unpack_from("<I", binary, pos + 8)[0]
            require(24 <= offset < size, "主程序动态依赖路径无效")
            raw = binary[pos + offset:pos + size]
            name, terminator, _ = raw.partition(b"\0")
            # 当前 App 不依赖外置框架；WMA/音效在主程序中静态链接。
            require(terminator and name.startswith((b"/usr/lib/", b"/System/Library/")), "主程序含未打包的外置动态依赖")
        pos += size
    require(pos == end and entry is not None and end <= entry < len(binary), "主程序缺少可执行入口")
    require(platform == (2, 16 << 16), "主程序必须是最低 iOS 16.0 的 iPhone 真机程序，不接受模拟器包")


def verify_ipa(path, version=None, build=None, require_wma=False):
    path = Path(path)
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        require(0 < len(entries) <= 4096 and sum(row.file_size for row in entries) <= 256 * 1024**2, "IPA 项目数量或解压大小无效")
        seen = set()
        files = {}
        for row in entries:
            name = row.filename.rstrip("/")
            parts = name.split("/")
            require(row.orig_filename == row.filename and "\\" not in name and all(part not in ("", ".", "..") for part in parts), "IPA 存在无效路径")
            require(name.casefold() not in seen, "IPA 存在重复路径")
            seen.add(name.casefold())
            require((name in ("Payload", APP) and row.is_dir()) or name.startswith(APP + "/"), "IPA 必须只包含 Payload/AnhePlayer.app（不要选择 Actions 外层 ZIP 或源码包）")
            require(row.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED) and not row.flag_bits & 1 and not stat.S_ISLNK(row.external_attr >> 16), "IPA 存在不支持的压缩、加密或链接")
            require(all(part.casefold() not in ("embedded.mobileprovision", "_codesignature", "coderesources") for part in parts), "发布包不得包含描述文件或包签名资源")
            if not row.is_dir():
                files[name] = row
        for file in ASSETS + (WMA if require_wma else ()):
            require(APP + "/" + file in files and files[APP + "/" + file].file_size > 0, f"IPA 缺少 {file}")
        require(archive.testzip() is None, "IPA 文件 CRC 校验失败")

        info = plistlib.loads(archive.read(APP + "/Info.plist"))
        require(isinstance(info, dict), "IPA Info.plist 无效")
        require(info.get("CFBundleIdentifier") == "cc.loc.anheplayer.ios" and info.get("CFBundleDisplayName") == "AnhePlayer", "IPA 应用标识不匹配")
        require(info.get("CFBundleExecutable") == "AnhePlayer" and info.get("CFBundlePackageType") == "APPL", "IPA 主程序或包类型不匹配")
        require(info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"] and info.get("DTPlatformName") == "iphoneos" and info.get("MinimumOSVersion") == "16.0", "IPA 平台或最低系统不匹配")
        actual_version, actual_build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
        require(isinstance(actual_version, str) and re.fullmatch(r"\d+\.\d+\.\d+", actual_version), "IPA 版本无效")
        require(isinstance(actual_build, str) and re.fullmatch(r"[1-9]\d*", actual_build), "IPA 构建号无效")
        require((version is None or actual_version == version) and (build is None or actual_build == build), "IPA 版本或构建号与预期不符")
        exe = files[APP + "/AnhePlayer"]
        mode = exe.external_attr >> 16
        require(exe.create_system == 3 and stat.S_ISREG(mode) and mode & stat.S_IXUSR, "IPA 缺少主程序的 Unix 可执行权限")
        verify_executable(archive.read(exe))

    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024**2), b""):
            digest.update(chunk)
    return {"version": actual_version, "build": actual_build, "platform": "iphoneos", "arch": "arm64",
            "minimum_os": "16.0", "unsigned": True, "size_bytes": path.stat().st_size, "sha256": digest.hexdigest()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--version")
    parser.add_argument("--build")
    parser.add_argument("--require-wma", action="store_true")
    args = parser.parse_args()
    try:
        print(json.dumps(verify_ipa(args.ipa, args.version, args.build, args.require_wma), sort_keys=True))
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        parser.exit(1, f"IPA 验证失败：{error}\n")


if __name__ == "__main__":
    main()
