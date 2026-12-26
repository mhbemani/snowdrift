//! HLSL shaders, compiled once at startup by d3dcompiler_47.dll (part of Windows).
//! A port of the macOS Metal shaders: same math, same coordinates (DIPs, screen-local, y down).

pub const HLSL: &str = r#"
cbuffer Uniforms : register(b0) { float2 viewSize; float time; float wind; float dt; float uFade; float2 pad0; };
// maps[0..511]: top of the first surface below (landing flakes stop); maps[512..1023]: ground top.
cbuffer Maps : register(b1) { float4 maps4[256]; };
cbuffer Pile : register(b2) { float2 pOrigin; float pColW; float pDepth; float pRadius; float pStartX; float pWidth; uint pCount; uint pOffset; float pLean; float pSquash; float pad1; };

struct Flake { float y0, size, alpha, soft, fall, swayAmp, swayFreq, phase, lands; };
struct Occ { float4 r; float depth; float radius; float2 pad; };
StructuredBuffer<Flake> flakes : register(t0);
StructuredBuffer<float> heights : register(t1);
StructuredBuffer<Occ> occs : register(t2);
StructuredBuffer<float4> clumps : register(t3);
// The only per-flake state: trip number + 1 if the flake landed on that trip (written by the VS).
RWStructuredBuffer<uint> landed : register(u1);

float mapAt(int i) { return maps4[i >> 2][i & 3]; }
float4 toNDC(float2 p) { return float4(p.x / viewSize.x * 2.0 - 1.0, 1.0 - p.y / viewSize.y * 2.0, 0, 1); }
float hash01(uint a, uint b) {
    uint h = a * 747796405u + b * 2891336453u;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15;
    return float(h & 0xffffu) / 65535.0;
}

struct VOut { float4 pos : SV_Position; float2 uv : UV; float alpha : ALPHA; float soft : SOFT; };

// Stateless flakes: the position is a closed-form function of time (terminal velocity).
VOut flakeVS(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    Flake f = flakes[iid];
    float span = viewSize.y + 20.0;
    float d = f.y0 + f.fall * time;
    float c = floor(d / span);
    uint cycle = (uint)c;
    float y = d - c * span - 10.0;
    float windSpan = max(wind, 0.0) * span / f.fall;
    float x = hash01(iid, cycle) * (viewSize.x + 40.0 + windSpan) - 20.0 - windSpan
            + wind * (y + 10.0) / f.fall + f.swayAmp * sin(time * f.swayFreq + f.phase);
    int ix = clamp((int)(x / viewSize.x * 512.0), 0, 511);
    float land = mapAt(ix), ground = mapAt(512 + ix);
    // Landing is recorded only when a flake crosses a surface line this frame, so a window that
    // opens or rises over flakes doesn't swallow them.
    if (vid == 0 && f.lands > 0.5 && y >= land && y - f.fall * dt < land) landed[iid] = cycle + 1;
    bool isLanded = f.lands > 0.5 && landed[iid] == cycle + 1;
    float fade = saturate((ground + 1.0 - y) / 3.0);
    if (f.lands > 0.5 && y <= land) fade *= saturate((land + 1.0 - y) / 3.0);
    if (isLanded) fade = 0.0;
    float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
    VOut o;
    o.pos = fade > 0.0 ? toNDC(float2(x, y) + corner * f.size * 0.5) : float4(2, 2, 2, 1);
    o.uv = corner; o.alpha = f.alpha * fade * uFade; o.soft = f.soft;
    return o;
}

float4 flakePS(VOut i) : SV_Target {
    float a = (1.0 - smoothstep(1.0 - i.soft, 1.0, length(i.uv))) * i.alpha;
    return float4(a, a, a, a);                       // premultiplied white
}

// Lumps: CPU particles (x, y, size, alpha), screen-local.
VOut clumpVS(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    float4 c = clumps[iid];
    float2 corner = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
    VOut o;
    o.pos = toNDC(c.xy + corner * c.z * 0.5);
    o.uv = corner; o.alpha = c.w; o.soft = 0.35;
    return o;
}

// Depth only. Leave the cutouts at the top corners open to the snow behind them.
struct OccOut { float4 pos : SV_Position; float2 local : LOCAL; nointerpolation float2 shape : SHAPE; };
OccOut occVS(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    Occ o = occs[iid];
    OccOut result;
    result.local = float2(vid & 1, vid >> 1) * o.r.zw;
    result.shape = float2(o.r.z, o.radius);
    result.pos = toNDC(o.r.xy + result.local);
    result.pos.z = o.depth;
    return result;
}
float4 occPS(OccOut i) : SV_Target {
    float r = i.shape.y;
    if (i.local.y < r) {
        float2 delta = float2(r - min(i.local.x, i.shape.x - i.local.x), r - i.local.y);
        if (delta.x > 0 && dot(delta, delta) > r * r) discard;
    }
    return float4(0, 0, 0, 0);
}

// Piles (see macOS Shaders.swift): one quad per column; the top is the heights smoothed over 7
// columns, reaching 2 pt above so the edge fades over one pixel; shaded like soft snow (cool edge
// line, bright rim, light from the upper left, bluer deeper down, a contact shadow); the wobble leans
// the top sideways and squashes it. Premultiplied output.
struct POut { float4 pos : SV_Position; float up : UP; float top : TOP; float slope : SLOPE; };
float smoothH(int i) {
    static const float w[7] = { 1, 6, 15, 20, 15, 6, 1 };
    float s = 0;
    for (int k = 0; k < 7; k++) s += w[k] * heights[pOffset + clamp(i + k - 3, 0, (int)pCount - 1)];
    return s / 64.0;
}
POut pileVS(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    uint right = vid & 1, top = vid >> 1;
    int c = (int)(iid + right);
    float hs = smoothH(c) * (1.0 + pSquash);
    float lx = (uint)c == pCount ? pWidth : pStartX + (float)c * pColW;
    float d = min(lx, pWidth - lx), base = 0.0;
    if (d < pRadius) { float e = pRadius - max(d, 0.0); base = pRadius - sqrt(pRadius * pRadius - e * e); }
    float up = top == 1 ? hs + 2.0 : 0.0;
    float2 p = float2(pOrigin.x + lx - pStartX + pLean * min(up, 10.0) / 10.0, pOrigin.y + base - up);
    POut o;
    o.pos = toNDC(p);
    o.pos.z = pDepth;
    o.up = up;
    o.top = hs;
    o.slope = (smoothH(c + 1) - smoothH(c - 1)) * (1.0 + pSquash) / (2.0 * pColW);
    return o;
}
float4 pilePS(POut i) : SV_Target {
    float d = i.top - i.up;
    float alpha = saturate(d / max(fwidth(d), 0.35) + 0.5);
    if (i.top <= 0.0 || alpha <= 0.0) discard;
    float3 col = lerp(float3(0.995, 0.997, 1.0), float3(0.80, 0.85, 0.93), saturate((d - 1.5) / 7.0));
    float3 n = normalize(float3(-i.slope, 1.0, 0.0));
    col *= 0.93 + 0.07 * dot(n, normalize(float3(-0.6, 1.0, 0.0)));
    col = lerp(col, float3(0.86, 0.90, 0.96), saturate(1.0 - d) * 0.8);
    col = lerp(col, float3(0.70, 0.76, 0.86), saturate(1.0 - i.up / 1.6) * 0.6 * saturate(i.top / 2.0));
    return float4(col * alpha, alpha);
}

// Santa's visit: textured quads from the sprite atlas (premultiplied), each with a centre, half
// size (negative x = mirrored), rotation, depth and a premultiplied tint. Ropes are thin quads
// sampling the atlas's white block.
struct Sprite { float2 c; float2 halfSize; float4 uv; float2 rot; float depth; float pad; float4 tint; };
StructuredBuffer<Sprite> sprites : register(t4);
Texture2D atlas : register(t5);
SamplerState linearClamp : register(s0);
struct SOut { float4 pos : SV_Position; float2 uv : UV; float4 tint : TINT; };
SOut spriteVS(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
    Sprite s = sprites[iid];
    float2 corner = float2(vid & 1, vid >> 1);
    float2 l = (corner * 2.0 - 1.0) * s.halfSize;
    SOut o;
    o.pos = toNDC(s.c + float2(l.x * s.rot.x - l.y * s.rot.y, l.x * s.rot.y + l.y * s.rot.x));
    o.pos.z = s.depth;
    o.uv = lerp(s.uv.xy, s.uv.zw, corner);
    o.tint = s.tint;
    return o;
}
float4 spritePS(SOut i) : SV_Target { return atlas.Sample(linearClamp, i.uv) * i.tint; }
"#;
