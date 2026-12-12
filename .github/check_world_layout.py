"""Verify geometry and lighting SSBO projections against their authoritative std430 writers."""
import argparse
from functools import lru_cache
from pathlib import Path
import re

# Scalar/vector entries in these arrays have their natural std430 alignment.
width = {"uint":1,"int":1,"uvec2":2,"uvec4":4,"ivec4":4,"RtTriangle":16,"RtProbe":40}
alignment = width | {"RtTriangle":4,"RtProbe":4}


def layout(text,name):
    declaration = re.search(r"\bbuffer "+name+r" \{([^}]+)\};",text,re.S)[1]
    members = re.sub(r"//[^\n]*","",declaration)
    info={}
    start=0
    size=0
    for definition in members.split(";"):
        if not definition.strip(): continue
        shape,field,count = re.fullmatch(r"\s*(\w+)\s+(\w+)(?:\[(\d*)\])?\s*",definition).groups()
        length = 1 if count is None else int(count or 0)
        align=alignment[shape]
        start=(start+align-1)//align*align
        info[field]=(shape,start,width[shape],length)
        size=start+width[shape]*length
        start=size
    return info,size


def verify_reads(source,words,fields):
    kinds="|".join(width)
    pairs=re.findall(r"(?m)^#define (wlRead\w+)\(index\) (\w+)\[index\]$",source)
    assert len(pairs)>=3
    assert len({name for name, field in pairs})==len(pairs)
    for name,field in pairs:
        shape,offset,stride,_=fields[field]
        body=re.search(r"\b("+kinds+r")\s+"+name+r"\(uint index\)\s*\{([^}]+)\}",source)
        assert body[1]==shape, name
        at=(f"{offset}u + " if offset else "")+("index" if stride==1 else f"{stride}u * index")
        if stride==1:
            value=f"{words}[{at}]"
            value=f"int({value})" if shape=="int" else value
            target=f"return {value};"
        else:
            vector=", ".join(f"{words}[first{(' + '+str(i)+'u') if i else ''}]" for i in range(stride))
            target=f"uint first = {at}; return {shape}({vector});"
        assert re.sub(r"\s","",target)==re.sub(r"\s","",body[2]), name


def verify_shadow(source,geometry,fields,bins):
    a=source.index("#ifdef WL_RAW_SHADOW_WRITE\n#define")
    b=source.index("#endif",a)
    raw,typed=source[a:b].split("#else")
    outputs=re.findall(r"(?m)^#define (wl\w+Word)\(([^)]*)\) (wl\w+)\[\(i\)\](?:\[\(c\)\])?$",typed)
    assert len(outputs) == (14 if 'wlEmitterAnchor' in fields else 13)
    for accessor,arguments,target in outputs:
        _,offset,stride,_=fields[target]
        index=f"{offset}u + uint(i)" if stride==1 else f"{offset}u + {stride}u * uint(i) + uint(c)"
        assert f"#define {accessor}({arguments}) wlIndexWords[{index}]" in raw, accessor
    offset=fields["wlReceiverHeight"][1]
    assert f"#define wlStoreHeight(i, y) wlIndexWords[{offset}u + uint(i)] = uint(y)" in raw
    assert f"layout(offset = {bins['wlTriangles'][1]*4}) RtTriangle wlTriangles[];" in geometry


def verify_programs(root):
    """World-light writers use typed storage and shading readers use raw views."""
    @lru_cache(maxsize=None)
    def read(path):
        return path.read_text(encoding="utf8")
    stages=("WL_RAW_RASTER_READ","WL_RAW_SHADOW_WRITE")
    directories=[root,root/"world1",root/"world-1"]
    for folder in directories:
        for entry in folder.iterdir():
            if entry.suffix not in (".fsh",".vsh",".gsh",".csh"): continue
            work=[entry]
            seen=set()
            markers=set()
            while work:
                name=work.pop()
                if name in seen: continue
                seen.add(name)
                text=read(name)
                markers.update(s for s in stages if f"#define {s}\n" in text)
                for include in re.findall(r'^\s*#include\s+"([^"]+)"',text,re.M):
                    work.append(root/include[1:] if include.startswith("/") else name.parent/include)
            if entry.suffix==".csh":
                reads_visible_gi = entry.name in ("deferred2.csh", "deferred2_a.csh") and root/"program/rt_surface_gi.csh.glsl" in seen
                reads_water_mirror = (
                    entry == root / "composite10.csh"
                    and root / "program/bsl_near_water_mirror.csh.glsl" in seen
                )
                reads_hand_lights = entry.name == "prepare8.csh" and root/"program/rt_hand.csh.glsl" in seen
                assert markers == ({stages[0]} if reads_visible_gi or reads_water_mirror or reads_hand_lights else set()), entry
            elif entry.name in ("shadow.vsh","shadow.gsh"):
                assert markers=={stages[1]},entry
            elif root/"lib/rt/world_lights.glsl" in seen and entry.stem!="shadow":
                assert markers=={stages[0]},entry


def verify(root):
    # Camera-relative actor bounds are appended to the existing light buffer.
    # Validate the full allocation, including the scalar counters before them.
    _,light_words=layout((root/"lib/rt/lights.glsl").read_text(encoding="utf8"),"RtLights")
    declared=re.search(r"(?m)^bufferObject\.2=(\d+)$",(root/"shaders.properties").read_text(encoding="utf8"))
    assert declared and int(declared[1])==light_words*4
    rt=root/"lib/rt"
    index=(rt/"world_lights.glsl").read_text(encoding="utf8")
    cache=(rt/"world_cache.glsl").read_text(encoding="utf8")
    geometry=(rt/"world_geometry.glsl").read_text(encoding="utf8")
    properties=(root/"shaders.properties").read_text(encoding="utf8")
    # The runtime-sized tail needs one two-word support mask per group link,
    # in addition to the shadow bounds and colour history at the front.
    ranges = (rt / "dense_group_range.glsl").read_text(encoding="utf8")
    fields, prefix_words = layout(ranges, "WlDenseGroupRange")
    link_count = int(re.search(r"const uint wlGroupLinkCount = (\d+)u;", index)[1])
    source_count = int(re.search(r"const uint wlSourceCount = (\d+)u;", index)[1])
    tile_count = int(re.search(r"const uint wlTileCount = (\d+)u;", index)[1])
    assert fields["wlShadowBounds"][3] == tile_count
    assert fields["wlPriorShadow"][3] == tile_count
    assert fields["wlChangedLevels"][3] == tile_count
    assert fields["wlPreviousSource"][3] == source_count
    receiver_count = int(re.search(r"const uint wlReceiverCount = (\d+)u;", index)[1])
    assert fields["wlReceiverReach"][3] == receiver_count
    assert fields["wlDenseGroupSupport"] == ("uvec2", prefix_words, 2, 0)
    allocation = int(re.search(r"(?m)^bufferObject\.3=(\d+)$", properties)[1])
    assert allocation == (prefix_words + 2 * link_count) * 4
    lava_storage = rt / "lava_light_storage.glsl"
    if lava_storage.is_file():
        lava = lava_storage.read_text(encoding="utf8")
        cells = int(re.search(r"const int rtLavaCellCount = (\d+);", lava)[1])
        settings = (root / "settings.glsl").read_text(encoding="utf8")
        width = int(re.search(r"(?m)^#define COLOURED_VOLUME_SIZE (\d+)$", settings)[1])
        assert cells == width * (width // 2) * width
        assert "uint rtLavaLevels[2 * rtLavaCellCount];" in lava
        assert "const int rtLavaFinalBank = 0;" in lava
        allocation = re.search(r"(?m)^bufferObject\.10=(\d+)$", properties)
        assert allocation and int(allocation[1]) == 4 * (1 + 2 * cells)
        for dimension in (root, root / "world-1"):
            for step, suffix in enumerate("abcdefghijklmn"):
                stage = (dimension / f"prepare7_{suffix}.csh").read_text(encoding="utf8")
                assert f"#define RT_LAVA_FIELD_STEP {step}\n" in stage
    demand_storage = rt / "dense_demand_storage.glsl"
    if demand_storage.is_file():
        demand = demand_storage.read_text(encoding="utf8")
        assert re.search(r"layout\(std430, binding = 11\) buffer DenseDemand", demand)
        fields, demand_words = layout(demand, "DenseDemand")
        capacity = int(re.search(r"const uint wlDenseCapacity = (\d+)u;", demand)[1])
        assert fields["wlDensePending"][3] == capacity
        assert fields["wlDenseProbeFrame"][3] == 2048
        assert fields["wlDemandReceiverFrame"][3] == 1048576
        assert int(re.search(r"(?m)^bufferObject\.11=(\d+)$", properties)[1]) == demand_words * 4
    probes = (rt / "probes.glsl").read_text(encoding="utf8")
    # A probe is one ivec4 key, six vec4 energy lobes and three vec4 moments.
    # Keep the element stride as well as the appended colour banks in the check.
    assert re.search(r"struct RtProbe\s*\{\s*ivec4 key;\s*vec4 energy\[6\];\s*vec4 moments\[3\];\s*\};", probes)
    _, probe_words = layout(probes, "RtIrradiance")
    assert int(re.search(r"(?m)^bufferObject\.1=(\d+)$", properties)[1]) == probe_words * 4
    lookup,index_words=layout(index,"WorldLightIndex")
    result,cache_words=layout(cache,"WorldLightCache")
    bins,geometry_words=layout(geometry,"WorldLightGeometry")
    # Packed list heads sit strictly above the highest one-based link.
    # They must fit below the compact-face bits in the same uint.
    link_limit = int(re.search(r"wlBinLinkLimit = (\d+)u;", geometry)[1])
    head_bits = int(re.search(r"wlBinNodeMask = \(1u << (\d+)u\)", geometry)[1])
    assert bins["wlBinLinks"][3] == link_limit == 1 << (head_bits - 1)
    packets = (rt / "bin_packets.glsl").read_text(encoding="utf8")
    packet_width = int(re.search(r"wlPacketWidth = (\d+)u;", packets)[1])
    packet_words = int(re.search(r"wlPacketWords = (\d+)u;", packets)[1])
    packet_ids = int(re.search(r"wlPacketIds = (\d+)u;", packets)[1])
    assert packet_width == 32 and packet_ids == 3 * 16
    assert packet_words == packet_ids + packet_width // 2
    assert result["wlLobes"][2]==2 and bins["wlTriangles"][2]==16
    for binding,expected in ((4,index_words*4),(6,cache_words*4)):
        if binding==6 and "wlContributions" in result:
            limit=int(re.search(r"wlContributionLimit = (\d+)u;",cache)[1])
            expected+=limit*2*16
        assert int(re.search(r"(?m)^bufferObject\."+str(binding)+r"=(\d+)$",properties)[1])==expected
    if "buffer WorldLightVisibility" in cache:
        limit=int(re.search(r"wlContributionLimit = (\d+)u;",cache)[1])
        assert int(re.search(r"(?m)^bufferObject\.8=(\d+)$",properties)[1])==limit*2*8
        # Area descriptors share a source link. Only the root of a receiver
        # list can reference a moment header, never an ordinary next pointer.
        area = (rt / "area_lights.glsl").read_text(encoding="utf8")
        link_mask = int(re.search(r"wlLightLinkMask = (0x[\da-f]+)u", area)[1], 16)
        field_bit = int(re.search(r"wlFieldSourceBit = 1u << (\d+)u", area)[1])
        face_bit = int(re.search(r"wlFaceSourceBit = 1u << (\d+)u", area)[1])
        root_flag = int(re.search(r"wlFieldRoot = (0x[\da-f]+)u", cache)[1], 16)
        next_mask = int(re.search(r"wlVisibilityNextMask = (0x[\da-f]+)u", cache)[1], 16)
        assert source_count <= link_mask == (1 << 19) - 1 and field_bit == 19 + 7
        assert face_bit == field_bit + 1 and face_bit < 32
        assert 2 * limit < 1 << 24 and root_flag == 1 << 29 and not root_flag & next_mask
        for dimension in (root, root / "world-1", root / "world1"):
            construction = (dimension / "shadowcomp2_a.csh").read_text(encoding="utf8")
            assert '#include "/program/wl_areas.csh.glsl"' in construction
            for base, panel in (("prepare6", "prepare6_a"), ("deferred_b", "deferred_c")):
                for entry in (base, panel):
                    stage = (dimension / (entry + ".csh")).read_text(encoding="utf8")
                    assert '#include "/program/wl_shade.csh.glsl"' in stage
                    assert ("#define WL_AREA_DISPATCH" in stage) == (entry == panel)
                    assert ("#define WL_LATE_RECEIVER_DISPATCH" in stage) == (base == "deferred_b")
    triangle_limit=int(re.search(r"wlTriangleLimit = (\d+)u;",geometry)[1])
    assert int(re.search(r"(?m)^bufferObject\.5=(\d+)$",properties)[1])==geometry_words*4+triangle_limit*64
    verify_reads(index,"wlIndexWords",lookup)
    verify_reads(cache,"wlCacheWords",result)
    verify_shadow(index,geometry,lookup,bins)
    verify_programs(root)
    print("Verified compute, raster and shadow views of the world-light buffers.")


if __name__=="__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("shaders",nargs="?",type=Path,default=Path(__file__).resolve().parents[1]/"shaders")
    verify(parser.parse_args().shaders.resolve())
