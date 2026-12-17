"""Static validation, independent of Xcode. Requires openstep-parser, tree-sitter and tree-sitter-swift."""
import json
from pathlib import Path
import plistlib
import re
import struct
import xml.etree.ElementTree as ET
import tree_sitter_swift
from tree_sitter import Parser, Language
from openstep_parser import OpenStepDecoder

root = Path(__file__).resolve().parents[1]
proj = root / "Luno.xcodeproj"
raw = (proj / "project.pbxproj").read_text(encoding="utf-8")
data = OpenStepDecoder.ParseFromString(raw)
objects = data["objects"]
assert data["rootObject"] in objects
assert set(re.findall(r"\b[A-F0-9]{24}\b", raw)) == set(objects)
groups = {v["path"] for v in objects.values() if v["isa"] == "PBXFileSystemSynchronizedRootGroup"}
assert groups == {"Luno", "LunoTests"}
scheme = ET.parse(proj / "xcshareddata/xcschemes/Luno.xcscheme")
for buildable in scheme.iter("BuildableReference"):
    target = objects[buildable.attrib["BlueprintIdentifier"]]
    assert target["name"] == buildable.attrib["BlueprintName"]
    assert objects[target["fileSystemSynchronizedGroups"][0]]["path"] == target["name"]
    assert objects[target["productReference"]]["path"] == buildable.attrib["BuildableName"]
settings = [v["buildSettings"] for v in objects.values() if v["isa"] == "XCBuildConfiguration"]
assert len([s for s in settings if s.get("SWIFT_OBJC_BRIDGING_HEADER") == "Luno/Core/QueueCore.h"]) == 2
assert len([s for s in settings if s.get("INFOPLIST_FILE") == "Config/Info.plist"]) == 2
assert (root / "Luno/Core/QueueCore.h").exists() and (root / "Luno/Core/QueueCore.c").exists()
info = plistlib.loads((root / "Config/Info.plist").read_bytes())
assert info["UIBackgroundModes"] == ["audio"] and info["CFBundleDevelopmentRegion"] == "uk"
assert "NSAppleMusicUsageDescription" in info and "NSLocalNetworkUsageDescription" in info
assert "NSAppTransportSecurity" not in info
asset = root / "Luno/Assets.xcassets/AppIcon.appiconset"
icon = json.loads((asset / "Contents.json").read_text(encoding="utf-8"))["images"][0]
png = (asset / icon["filename"]).read_bytes()
assert struct.unpack(">IIBB", png[16:26]) == (1024, 1024, 8, 2)
for name in ("Pulse.flac", "Coast.m4a", "Lossy.m4a", "Control.mp3", "Tide.flac", "Orbit.m4a"):
    assert (root / "LunoTests" / name).stat().st_size > 10000
print(f"PASS Xcode project ({len(objects)} objects), targets, scheme, plist, audio fixtures, RGB icon")

parser = Parser(Language(tree_sitter_swift.language()))
files = sorted(root.glob("Luno*/**/*.swift"))
tests = 0
for f in files:
    text = f.read_text(encoding="utf-8")
    tests += len(re.findall(r"func test[A-Z]", text))
    for enabled in [True, False]:
        code = re.sub(r"(?ms)^[ \t]*#if MUSIC_KIT\s*\n(.*?)^[ \t]*#endif\b", r"\1" if enabled else "", text)
        tree = parser.parse(code.encode("utf-8"))
        if tree.root_node.has_error:
            print("Syntax error:", f, "MUSIC_KIT", enabled)
            stack = [tree.root_node]
            while stack:
                node = stack.pop()
                if node.is_error or node.is_missing:
                    print(node.start_point, node.end_point, node.text[:100])
                stack.extend(node.children)
            raise SystemExit(1)
print(f"PASS Swift syntax only: {len(files)} files, MUSIC_KIT off/on, {tests} XCTest methods found (not run)")
for doc in list((root / "Docs").glob("*.md")) + list(root.glob("README.md")):
    for dest in re.findall(r"\]\(([^)]+)\)", doc.read_text(encoding="utf-8")):
        if dest.startswith(("https://", "#")):
            continue
        assert (doc.parent / dest.split("#")[0]).exists(), (doc, dest)
print("PASS relative Markdown links")
