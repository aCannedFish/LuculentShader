#include "/lib/water/window_medium_grid.glsl"

// A triangle votes only if it uses three different unit-face corners. For
// water, the high edge may be fractional; all high vertices must reach 3/4.
uint wmCornerVote(ivec3 owner, int axis) {
    int horizontal = axis == 0 ? 2 : 0;
    int vertical = axis == 1 ? 2 : 1;
    uint corners = 0u;
    for (int i=0; i<3; ++i) {
        vec3 f = gNativePosition[i] - vec3(owner);
        float x = f[horizontal], y = f[vertical];
        float hi = axis == 1 ? 0.999 : 0.75;
        if ((abs(x)>0.001 && abs(x-1.0)>0.001) ||
            (abs(y)>0.001 && (y<hi || y>1.001))) return 0u;
        corners |= 1u << uint(int(x>0.5) + 2*int(y>0.5));
    }
    return bitCount(corners)==3 ? 15u ^ corners : 0u;
}

// Record native water faces and solid upward sky-lit support from the same
// shadow draw. No fluid column is inferred merely from an empty scene cell.
void captureWindowMedium() {
#if SIMPLE_DIMENSION == 0
    if (isEyeInWater != 1) return;
    bool fluid = abs(gCaster[0]-3.0)<0.1;
    vec3 n = gCasterNormal[0];
    if (!fluid && (gViewOccluder[0]==0 || n.y<0.999 ||
        min(min(gCasterLight[0].y,gCasterLight[1].y),gCasterLight[2].y)<0.997)) return;
    vec3 p = (gNativePosition[0]+gNativePosition[1]+gNativePosition[2])/3.0;
    // Recover the owning block from Iris's native mid-block attribute. A
    // duplicate reverse-wound side must not swap wet and exterior cells.
    ivec3 owner = gWindowMediumOwner[0];
    if (any(notEqual(owner, gWindowMediumOwner[1])) ||
        any(notEqual(owner, gWindowMediumOwner[2]))) return;
    ivec3 c = owner + wmShape/2;
    if (!wmInside(c)) return;
    if (fluid) imageAtomicOr(colorimg5,waterPlantAddress(wmWaterGroup(c.xz>>4)),1u);
    uint flatVote = 0u;
    if (fluid && n.y>0.5) {
        // Keep the owner Y as the primary ordering. The old window test only
        // consumes that integer. Track both extrema of matching flat triangles.
        uint record = uint(c.y + 1) << 11u;
        vec3 height = vec3(gNativePosition[0].y, gNativePosition[1].y, gNativePosition[2].y) - float(owner.y);
        float low = min(height.x, min(height.y, height.z));
        float high = max(height.x, max(height.y, height.z));
        if (n.y > 0.999 && low > 0.0 && high <= 1.001 && high - low < 0.015) {
            flatVote = wmCornerVote(owner, 1);
            if (flatVote != 0u) {
                uint lower = uint(floor(clamp(low, 0.0, 1.0) * float(wmWaterFractionMask)));
                uint upper = uint(ceil(clamp(high, 0.0, 1.0) * float(wmWaterFractionMask)));
                // Reverse the fraction for atomicMax while keeping owner Y first.
                uint minimum = record | wmWaterFlatBit | (wmWaterFractionMask - lower);
                imageAtomicMax(colorimg5, waterPlantAddress(wmWaterTopMinimum(wmColumn(c))), minimum);
                record |= wmWaterFlatBit | upper;
            }
        }
        imageAtomicMax(colorimg5, waterPlantAddress(wmWaterTop(wmColumn(c))), record);
    }
    int axis = abs(n.x)>0.999 ? 0 : (n.y>0.999 ? 1 : (abs(n.z)>0.999 ? 2 : -1));
    if (axis<0) return;
    uint vote = flatVote != 0u && axis == 1 ? flatVote : wmCornerVote(owner,axis);
    if (vote==0u) return;
    if (axis==1) {
        float low=min(gNativePosition[0].y,min(gNativePosition[1].y,gNativePosition[2].y))-float(owner.y);
        uint faces = flatVote << wmWaterFlatVoteShift;
        if (low >= (fluid ? 0.75 : 0.999)) {
            if (!fluid) imageAtomicMax(colorimg5,waterPlantAddress(wmCellCount+wmColumn(c)),uint(c.y+1));
            faces |= fluid ? vote << 4u : vote;
        }
        if (faces != 0u) imageAtomicOr(colorimg5,waterPlantAddress(wmSlot(c)),faces);
    } else if (fluid && abs(p[axis]-round(p[axis]))<0.001) {
        float planeInCell = p[axis] - float(owner[axis]);
        if (abs(planeInCell)>0.001 && abs(planeInCell-1.0)>0.001) return;
        bool positive=planeInCell>0.5;
        int side=(axis==0 ? 0 : 2)+int(positive);
        imageAtomicOr(colorimg5,waterPlantAddress(wmSlot(c)),vote<<uint(8+side*4));
        // Sodium omits a fluid side when the neighbour has the same fluid.
        // An actual cardinal exterior side is positive non-water evidence
        // for that adjacent cell, not a guess based on an unfilled grid.
        ivec3 outside=c;
        outside[axis]+=positive ? 1 : -1;
        if (wmInside(outside))
            imageAtomicOr(colorimg5,waterPlantAddress(wmDryMask(outside)),1u<<uint(outside.y));
    }
#endif
}
