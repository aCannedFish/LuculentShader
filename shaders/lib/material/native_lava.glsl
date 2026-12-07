#ifndef LUCULENT_NATIVE_LAVA_MATERIAL
#define LUCULENT_NATIVE_LAVA_MATERIAL

const int rtNativeLavaBlockId = 6011;

// Keep the same visible warm material after identifying lava independently
// of other vanilla and authored emissive blocks.
float rtLegacyEmissiveAlias(float alias) {
    if (!(alias >= 6000.0 && alias <= float(rtNativeLavaBlockId))) return alias;
    bool warm = alias == 6000.0 || alias == 6003.0 || alias == 6010.0
        || alias == float(rtNativeLavaBlockId);
    return warm ? 101.0 : 102.0;
}

bool rtSimpleLavaBlock(int id) {
#if SIMPLE_DIMENSION == 0 || SIMPLE_DIMENSION == -1
    return id == rtNativeLavaBlockId;
#else
    return false;
#endif
}
#endif
