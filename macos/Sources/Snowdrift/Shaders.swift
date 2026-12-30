// Metal shaders, compiled once at startup from this string (no Xcode / metal toolchain needed).
// Coordinates arrive in points, screen-local, y down.

let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Flake { float y0, size, alpha, soft, fall, swayAmp, swayFreq, phase, lands; };  // static
struct Uniforms { float2 viewSize; float time; float wind; float dt; float fade; float tintR, tintG, tintB, flakeScale, shading, birthCount, epoch, pad; };
static float3 tint(constant Uniforms &u) { return float3(u.tintR, u.tintG, u.tintB); }   // the snow's colour
struct VOut { float4 pos [[position]]; float2 uv; float alpha; float soft; };

static float4 toNDC(float2 p, float2 viewSize) {          // points, y down -> clip space
    return float4(p.x / viewSize.x * 2.0 - 1.0, 1.0 - p.y / viewSize.y * 2.0, 0, 1);
}

// Integer hash -> [0,1). Gives each flake a new x every time it re-enters at the top.
static float hash01(uint a, uint b) {
    uint h = a * 747796405u + b * 2891336453u;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15;
    return float(h & 0xffffu) / 65535.0;
}

// Closed-form flake position at time t. `cycle` = which trip down the screen this is.
static float2 flakePos(Flake f, uint iid, float t, constant Uniforms &u, thread uint &cycle, thread float &birth) {
    float span = u.viewSize.y + 20.0;
    float prior = f.fall * u.epoch;
    float trips = floor(prior / span);
    float initial = f.y0 + (prior - trips * span);
    float d    = initial + f.fall * t;
    float c    = floor(d / span);
    cycle = uint(trips + c);
    birth = (c * span - initial) / f.fall;
    float y    = d - c * span - 10.0;
    // Start further left by however far the wind carries this flake during its trip, so a strong
    // wind doesn't leave the left of the screen bare.
    float windSpan = max(u.wind, 0.0) * span / f.fall;
    float x    = hash01(iid, cycle) * (u.viewSize.x + 40.0 + windSpan) - 20.0 - windSpan
               + u.wind * (y + 10.0) / f.fall                         // drift during this trip
               + f.swayAmp * sin(t * f.swayFreq + (u.epoch * f.swayFreq + f.phase));
    return float2(x, y);
}

static int mapIndex(float x, float width) { return clamp(int(x / width * 512.0), 0, 511); }

// maps[0..511]: top of the first surface below (landing flakes stop there)
// maps[512..1023]: ground top (every flake stops there)
vertex VOut flakeVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                        const device Flake *flakes [[buffer(0)]],
                        constant Uniforms &u [[buffer(1)]],
                        constant float *maps [[buffer(2)]],
                        device uint *state [[buffer(3)]],
                        constant float *history [[buffer(4)]]) {
    Flake f = flakes[iid];
    uint cycle;
    float birth;
    float2 p = flakePos(f, iid, u.time, u, cycle, birth);
    int ix = mapIndex(p.x, u.viewSize.x);
    float land = maps[ix], ground = maps[512 + ix];
    // The only per-flake state: state[i] = trip number + 1 if the flake landed on that trip.
    // Set only when a flake *crosses* a surface line this frame, so a window that appears or
    // rises over flakes doesn't swallow them: they were already past, in front of its face.
    // Vertices can run in any order. All four decide this crossing from geometry;
    // only vertex 0 records it, and no vertex reads that record until a later frame.
    bool landed = false;
    if (f.lands > 0.5) {
        if (p.y >= land && p.y - f.fall * u.dt < land) {
            landed = true;
            if (vid == 0) state[iid] = cycle + 1;
        } else {
            landed = state[iid] == cycle + 1;
        }
    }
    // Fade over the last few points above a line, so a flake melts into the pile instead of popping.
    float fade = clamp((ground + 1.0 - p.y) / 3.0, 0.0, 1.0);
    if (f.lands > 0.5 && p.y <= land) fade *= clamp((land + 1.0 - p.y) / 3.0, 0.0, 1.0);
    if (landed) fade = 0.0;
    if (u.birthCount > 0.0) {
        // This timestamp is constant for the entire trip. The last flakes can land
        // naturally, and a fresh flurry can only enter from the top of the screen.
        float count = u.birthCount * history[int(floor(birth)) & 255];
        if (float(iid) + 0.5 > count) fade = 0.0;
    }
    VOut o;
    float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0;            // triangle-strip quad
    // Collapse hidden flakes at their own centre. A distant clip-space sentinel
    // could stretch a single mismatched corner into a screen-length white streak.
    float radius = fade > 0.0 ? f.size * u.flakeScale * 0.5 : 0.0;
    o.pos = toNDC(p + corner * radius, u.viewSize);
    o.uv = corner; o.alpha = f.alpha * fade * u.fade; o.soft = f.soft;
    return o;
}

fragment float4 flakeFragment(VOut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    float a = (1.0 - smoothstep(1.0 - in.soft, 1.0, length(in.uv))) * in.alpha;
    return float4(tint(u) * a, a);                      // premultiplied, in the snow's colour
}

// Clumps: CPU particles (x, y, size, alpha), screen-local.
vertex VOut clumpVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                        constant float4 *c [[buffer(0)]], constant Uniforms &u [[buffer(1)]]) {
    float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
    VOut o;
    o.pos = toNDC(c[iid].xy + corner * c[iid].z * 0.5, u.viewSize);
    o.uv = corner; o.alpha = c[iid].w; o.soft = 0.35;
    return o;
}

// Occluders: window / Dock / menu bar rects, depth only.
struct Occ { float4 r; float depth; float radius; float pad1, pad2; };
struct OOut { float4 pos [[position]]; float2 local; float2 size [[flat]]; float radius [[flat]]; };
vertex OOut occVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                      constant Occ *o [[buffer(0)]], constant Uniforms &u [[buffer(1)]]) {
    float2 c = float2(vid & 1, vid >> 1);
    OOut out;
    out.pos = toNDC(o[iid].r.xy + c * o[iid].r.zw, u.viewSize);
    out.pos.z = o[iid].depth;
    out.local = c * o[iid].r.zw;
    out.size = o[iid].r.zw;
    out.radius = o[iid].radius;
    return out;
}
// A window hides what's behind it in its own rounded shape (its corners let the snow behind show).
fragment float4 occFragment(OOut in [[stage_in]]) {
    float r = in.radius;
    if (r > 0.0) {
        float2 q = min(in.local, in.size - in.local);           // distance to the nearest sides
        if (q.x < r && q.y < r && length(float2(r) - q) > r) discard_fragment();
    }
    return float4(0);                                        // color writes are masked off
}

// Piles: one quad per column. The top is the heights smoothed over 7 columns (binomial weights), so
// single-column spikes read as soft mounds; the physics keeps the raw heights. The quad reaches 2 pt
// above the top so the edge can fade over one pixel, and the fragment shades the snow: a faint cool
// line on the very edge (so it reads on white windows), a bright rim, light from the upper left on
// the slopes, bluer deeper down, and a soft contact shadow at the base. Premultiplied output.
// origin = this chunk's left x and the surface's top y; startX = chunk start within the surface
struct PileParams { float2 origin; float colW; float depth; float radius; float startX; float width; uint count; float lean; float squash; float continuous; uint profileCount; };
// Apple's continuous window corner (Physics.continuousCorner): drop / radius at d = (i + 0.5)/16 radii.
constant float cornerTable[25] = { 0.9988, 0.6312, 0.4950, 0.4050, 0.3325, 0.2719, 0.2175, 0.1713, 0.1363, 0.1094, 0.0850, 0.0625, 0.0563, 0.0462, 0.0369, 0.0294, 0.0219, 0.0175, 0.0138, 0.0106, 0.0081, 0.0056, 0.0031, 0.0013, 0.0000 };
struct POut { float4 pos [[position]]; float up; float top; float slope; };
static float smoothH(constant float *h, int i, uint count) {
    const float w[7] = {1, 6, 15, 20, 15, 6, 1};
    float s = 0;
    for (int k = 0; k < 7; k++) s += w[k] * h[clamp(i + k - 3, 0, int(count) - 1)];
    return s / 64.0;
}
static float cornerBase(constant PileParams &p, constant float *profile, float lx) {
    float d = min(lx, p.width - lx), base = 0.0;
    if (p.profileCount > 0) {                                   // the window's measured corner (Surface.drop)
        float t = max(0.0, d - 0.5);
        uint i = uint(t);
        if (i >= p.profileCount) return 0.0;
        float b = i + 1 < p.profileCount ? profile[i + 1] : 0.0;
        return mix(profile[i], b, t - float(i));
    }
    if (p.continuous > 0.5 && p.radius > 0.0) {
        float t = max(0.0, d / p.radius * 16.0 - 0.5);
        int i = int(t);
        return i >= 24 ? 0.0 : p.radius * mix(cornerTable[i], cornerTable[i + 1], t - float(i));
    }
    if (d < p.radius) { float e = p.radius - max(d, 0.0); base = p.radius - sqrt(p.radius * p.radius - e * e); }
    return base;
}
vertex POut pileVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                       constant float *h [[buffer(0)]], constant Uniforms &u [[buffer(1)]],
                       constant PileParams &p [[buffer(2)]], constant float *profile [[buffer(3)]]) {
    uint right = vid & 1, top = vid >> 1;
    int c = int(iid + right);
    float hs = smoothH(h, c, p.count) * (1.0 + p.squash);
    // Rounded window corners: the base follows the curve (same formula as Surface.drop on the CPU).
    float base = cornerBase(p, profile, p.startX + float(c) * p.colW);
    float up = top == 1 ? hs + 2.0 : 0.0;
    // The wobble leans the snow's top sideways, more the deeper the snow (its base stays put).
    float2 pos = float2(p.origin.x + float(c) * p.colW + p.lean * min(up, 10.0) / 10.0, p.origin.y + base - up);
    POut o;
    o.pos = toNDC(pos, u.viewSize);
    o.pos.z = p.depth;
    o.up = up;
    o.top = hs;
    o.slope = (smoothH(h, c + 1, p.count) - smoothH(h, c - 1, p.count)) * (1.0 + p.squash) / (2.0 * p.colW);   // smooth across columns
    return o;
}
fragment float4 pileFragment(POut in [[stage_in]], constant Uniforms &u [[buffer(1)]]) {
    float d = in.top - in.up;                                   // depth below the snow's surface, pt
    float alpha = saturate(d / max(fwidth(d), 0.35) + 0.5);     // one-pixel soft edge
    if (alpha <= 0.0) discard_fragment();
    float3 deep = float3(0.80, 0.85, 0.93), white = float3(0.995, 0.997, 1.0);
    float3 col = mix(white, deep, saturate((d - 1.5) / 7.0));   // bluer deeper down
    float3 n = normalize(float3(-in.slope, 1.0, 0.0));         // x, up
    float light = dot(n, normalize(float3(-0.6, 1.0, 0.0)));   // from the upper left
    col *= 0.93 + 0.07 * light;
    col = mix(col, float3(0.86, 0.90, 0.96), saturate(1.0 - d) * 0.8);       // faint cool line on the edge
    col = mix(col, float3(0.70, 0.76, 0.86), saturate(1.0 - in.up / 1.6) * 0.6 * saturate(in.top / 2.0));   // contact shadow
    if (u.shading < 0.5) col = mix(float3(0.97, 0.98, 1.0), float3(0.86, 0.90, 0.96), saturate(1.0 - d) * 0.8);   // flat: edge line only
    col *= tint(u);
    return float4(col * alpha, alpha);
}

// --debug: outlines. Top edge (the snow surface) in cyan, the rest in red.
struct ROut { float4 pos [[position]]; float2 local; float2 size; };
vertex ROut rectVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                       constant float4 *rects [[buffer(0)]], constant Uniforms &u [[buffer(1)]]) {
    float4 r = rects[iid];                              // x, y, w, h
    float2 c = float2(vid & 1, vid >> 1);
    ROut o;
    o.pos = toNDC(r.xy + c * r.zw, u.viewSize);
    o.local = c * r.zw; o.size = r.zw;
    return o;
}
fragment float4 rectFragment(ROut in [[stage_in]]) {
    if (in.local.y < 3.0) return float4(0.0, 0.75, 0.9, 0.9);
    float edge = min(min(in.local.x, in.size.x - in.local.x), in.size.y - in.local.y);
    if (edge > 1.5) discard_fragment();
    return float4(0.8, 0.2, 0.2, 0.8);
}
"""
