#ifndef LUCULENT_LIGHT_DEPTH_BLOCKS
#define LUCULENT_LIGHT_DEPTH_BLOCKS

// A group publishes the furthest opaque depth among its 8x8 output pixels.
// Missing or sky fragments publish clear depth, which cannot hide a cell.
layout(std430, binding=9) buffer LightDepthBlocks {
    uint wlSceneDepth[262144];
};
uint wlDepthBlockIndex(ivec2 tile) {
    return uint(tile.x + 512 * tile.y);
}
bool wlDepthExtentSupported() {
    return viewWidth <= 4096.0 && viewHeight <= 4096.0;
}

#endif
