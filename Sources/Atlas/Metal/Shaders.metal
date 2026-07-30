// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

#include <metal_stdlib>
using namespace metal;

struct NodeInstance {
    float2 position;
    float  radius;
    float  alpha;
    float  colorTier;
};

struct EdgeInstance {
    float2 from;
    float2 to;
    float  alpha;
    float  isFocusEdge;
};

struct ViewportUniforms {
    float2 origin;
    float  scale;
    float2 viewportSize;
    float  revealProgress;
    float  edgesOpacity;
};

// Convert layout-space point → clip space [-1, 1].
inline float2 toClip(float2 layoutPos, constant ViewportUniforms& vp) {
    // Reveal: nodes fly out from viewport centre (origin point in screen
    // space) → final layout point. For edges we use the same vertex math
    // on each endpoint independently.
    // origin = viewport-centre-pixel + offset-pixel. Centre is origin
    // when offset is zero, which is what we want at reveal=0.
    float2 final = layoutPos * vp.scale + vp.origin;
    float2 centre = vp.origin;     // collapse to origin during reveal
    float2 screen = mix(centre, final, vp.revealProgress);
    // viewportSize is in points (= bounds.size). NDC origin is bottom-left,
    // screen origin is top-left → flip Y.
    float2 ndc = (screen / vp.viewportSize) * 2.0 - 1.0;
    ndc.y = -ndc.y;
    return ndc;
}

// ---------- EDGES (line list) ----------

struct EdgeVertexOut {
    float4 position [[position]];
    float  alpha;
    float  isFocusEdge;
};

vertex EdgeVertexOut vertex_edge(uint vid [[vertex_id]],
                                 uint iid [[instance_id]],
                                 constant EdgeInstance* edges [[buffer(0)]],
                                 constant ViewportUniforms& vp [[buffer(1)]]) {
    EdgeInstance e = edges[iid];
    float2 layoutPos = (vid == 0) ? e.from : e.to;
    EdgeVertexOut out;
    out.position = float4(toClip(layoutPos, vp), 0, 1);
    out.alpha = e.alpha * vp.edgesOpacity;
    out.isFocusEdge = e.isFocusEdge;
    return out;
}

fragment float4 fragment_edge(EdgeVertexOut in [[stage_in]]) {
    // Idle: foreground (#c0caf5) at low alpha. Focus: purpleClaude (#bb9af7).
    const float3 idle  = float3(0xc0/255.0, 0xca/255.0, 0xf5/255.0);
    const float3 focus = float3(0xbb/255.0, 0x9a/255.0, 0xf7/255.0);
    float3 rgb = mix(idle, focus, in.isFocusEdge);
    return float4(rgb, in.alpha);
}

// ---------- NODES (instanced quads with SDF) ----------

struct NodeVertexOut {
    float4 position [[position]];
    float2 uv;             // [-1, 1]² inside the quad
    float  radiusPx;       // screen-space radius in pixels (post-clamp)
    float  alpha;
    float  colorTier;
};

vertex NodeVertexOut vertex_node(uint vid [[vertex_id]],
                                 uint iid [[instance_id]],
                                 constant NodeInstance* nodes [[buffer(0)]],
                                 constant ViewportUniforms& vp [[buffer(1)]]) {
    // Quad corners in [-1, 1].
    const float2 corners[4] = {
        float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1)
    };
    float2 uv = corners[vid];
    NodeInstance n = nodes[iid];

    // Screen-space pixel radius, clamped to avoid sub-pixel aliasing
    // (< 1.2pt) and overrun (> 60pt).
    float pixelRadius = clamp(n.radius * vp.scale, 1.2, 60.0);

    // Centre in clip space.
    float2 centreClip = toClip(n.position, vp);
    // Convert pixel radius to clip-space delta on both axes.
    float2 clipRadius = (pixelRadius / vp.viewportSize) * 2.0;
    float2 clip = centreClip + uv * clipRadius * float2(1.0, -1.0);

    NodeVertexOut out;
    out.position = float4(clip, 0, 1);
    out.uv = uv;
    out.radiusPx = pixelRadius;
    out.alpha = n.alpha;
    out.colorTier = n.colorTier;
    return out;
}

fragment float4 fragment_node(NodeVertexOut in [[stage_in]]) {
    // SDF circle: signed distance to unit circle = length(uv) - 1.
    float d = length(in.uv) - 1.0;
    // 1-pixel-wide antialiased edge; thickness scaled by inverse pixel
    // radius so larger circles still antialias by ~1 px.
    float aa = max(1e-3, 1.0 / in.radiusPx);
    float coverage = smoothstep(0.0, -aa, d);
    if (coverage < 0.01) discard_fragment();

    // Tier colour table: matches AtlasPalette + spec.
    //   0 idle leaf      → foreground 70%
    //   1 idle hub       → foreground 90%
    //   2 focus          → purpleClaude 100%
    //   3 neighbour      → foreground 95%
    //   4 dimmed         → foreground 12%
    const float3 fg     = float3(0xc0/255.0, 0xca/255.0, 0xf5/255.0);
    const float3 purple = float3(0xbb/255.0, 0x9a/255.0, 0xf7/255.0);
    float3 rgb;
    float a = in.alpha;
    int tier = int(in.colorTier);
    switch (tier) {
        case 0: rgb = fg;     a *= 0.70; break;
        case 1: rgb = fg;     a *= 0.90; break;
        case 2: rgb = purple; a *= 1.00; break;
        case 3: rgb = fg;     a *= 0.95; break;
        default: rgb = fg;    a *= 0.12; break;
    }
    return float4(rgb, a * coverage);
}
