"""Print the zones declaration in src/airspace.zig from LondonSnapshot_SMALL.unity."""
import re
import sys
from pathlib import Path

scene = Path(sys.argv[1]).read_text()
prefabs = {}
links = {}
for block in scene.split("--- !u!1001 &")[1:]:
    props = dict(re.findall(r"propertyPath: (.*)\n      value: (.*)", block))
    prefabs[block.splitlines()[0]] = props
    for link in re.finditer(r"--- !u!1 &(\d+) stripped\nGameObject:.*?m_PrefabInternal: \{fileID: (\d+)", block, re.S):
        links[link[1]] = link[2]

print("pub const zones = [_][]const Point{")
count = 0
for block in sorted(scene.split("--- !u!1001 &")[1:], key=lambda b: int(prefabs[b.splitlines()[0]]["m_RootOrder"])):
    if "nfzNodes.Array.size" not in block:
        continue
    props = prefabs[block.splitlines()[0]]
    print("    //", props["m_Name"])
    # Only use the active prefix. Barbican has obsolete overrides past its length.
    size = int(props["nfzNodes.Array.size"])
    refs = re.findall(r"nfzNodes.Array.data\[\d+\]\s+value:\s+objectReference: \{fileID: (\d+)", block)
    assert len(refs) >= size
    points = []
    for ref in refs[:size]:
        node = prefabs[links[ref]]
        x = int(node["m_LocalPosition.x"]) + 680
        z = -int(node["m_LocalPosition.z"]) - 400
        points.append(f"p({x}, {z})")
    print("    &.{ " + ", ".join(points) + " },")
    count += 1
assert count == 5
print("};")
