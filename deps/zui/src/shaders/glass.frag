// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
#extension GL_GOOGLE_include_directive : require
#include "shape.glsl"

struct GlassParams {
    vec4 layer_box;
    vec4 edge_box;
    vec4 tex_limit;
    vec4 tint;
    vec4 optics_a;
    vec4 optics_b;
    vec4 optics_c;
    uvec4 meta;
    vec4 pane_rects[8];
    vec4 pane_radii[8];
};

layout(push_constant) uniform GlassPush {
    vec4 destination;
    uint param_index;
    uint pad0;
    uint pad1;
    uint pad2;
};

layout(set = 0, binding = 0) uniform sampler2D sharp_tex;
layout(set = 0, binding = 1) uniform sampler2D blur_tex;
layout(std430, set = 0, binding = 2) readonly buffer ParamsBuf {
    GlassParams items[];
};

layout(location = 0) in vec2 uv;
layout(location = 0) out vec4 result;

float smin(float a, float b, float k) {
    if (k <= 0.0001) return min(a, b);
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

float paneDist(vec2 p, vec4 rect, vec4 radii, float expand) {
    vec2 half_size = rect.zw * 0.5;
    vec2 center = p - rect.xy - half_size;
    vec4 r = min(radii * expand, vec4(min(half_size.x, half_size.y)));
    return rounded(center, half_size, r);
}

float sceneDist(vec2 p, GlassParams g, float expand) {
    uint count = max(g.meta.y, 1u);
    float d = paneDist(p, g.pane_rects[0], g.pane_radii[0], expand);
    float merge = g.optics_c.z;
    for (uint i = 1u; i < count; i++) {
        d = smin(d, paneDist(p, g.pane_rects[i], g.pane_radii[i], expand), merge);
    }
    return d;
}

vec2 glassNormal(vec2 p, GlassParams g) {
    float e = 0.5;
    float dx = sceneDist(p + vec2(e, 0.0), g, 1.5) - sceneDist(p - vec2(e, 0.0), g, 1.5);
    float dy = sceneDist(p + vec2(0.0, e), g, 1.5) - sceneDist(p - vec2(0.0, e), g, 1.5);
    vec2 grad = vec2(dx, dy);
    float len = length(grad);
    return len > 0.0001 ? grad / len : vec2(0.0);
}

float snellLens(float t, float bezel) {
    if (t >= bezel || bezel <= 0.0001) return 0.0;
    float u = 1.0 - max(t, 0.0) / bezel;
    float u2 = u * u;
    float v = max(1.0 - u2 * u2, 0.0);
    float a = sqrt(v * sqrt(v));
    float b = u2 * u;
    float n = length(vec2(a, b));
    if (n <= 0.0001) return 0.0;
    float s = b / n;
    float c = a / n;
    float st = s / 1.5;
    float ct = sqrt(max(1.0 - st * st, 0.0));
    float denom = max(c * ct + s * st, 0.0001);
    return (s * ct - c * st) / denom / 1.1180340;
}

vec3 glassTone(vec3 c, float low, float high, float curve, float sat) {
    float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
    float t = low + (high - low) * (1.0 - pow(max(1.0 - l, 0.0), curve));
    float k = (high - low) * sat;
    return clamp(vec3(t) + (c - vec3(l)) * k, vec3(0.0), vec3(1.0));
}

void main() {
    GlassParams g = items[param_index];
    vec2 p = g.layer_box.xy + uv * g.layer_box.zw;
    uint mode = g.meta.x;
    float alpha = g.optics_c.w;

    if (mode == 0u) {
        float d = sceneDist(p, g, 1.0);
        float mask = cover(d);
        if (mask <= 0.0001) {
            result = vec4(0.0);
            return;
        }
        float t = max(-d, 0.0);
        float bezel = g.optics_a.x;
        float refr = g.optics_a.y;
        vec2 n = glassNormal(p, g);
        float shift = refr * snellLens(t, bezel);
        vec2 q = p - n * shift;
        vec2 quv = clamp((q - g.layer_box.xy) / max(g.layer_box.zw, vec2(0.0001)), vec2(0.0), g.tex_limit.zw);
        vec4 sample_c = texture(blur_tex, quv);
        vec3 rgb = sample_c.a > 0.0001 ? sample_c.rgb / sample_c.a : sample_c.rgb;
        rgb = glassTone(rgb, g.optics_a.z, g.optics_a.w, g.optics_b.x, g.optics_b.y);
        rgb += (g.tint.rgb - rgb) * g.tint.a;
        vec2 light_dir = g.optics_c.xy;
        float rim_w = g.optics_b.w;
        float rim_a = g.optics_b.z * exp(-(t * t) / (rim_w * rim_w)) * abs(dot(n, light_dir));
        rgb = clamp(rgb + vec3(rim_a), vec3(0.0), vec3(1.0));
        float out_a = mask * alpha;
        result = vec4(rgb * out_a, out_a);
        return;
    }

    if (mode == 1u) {
        vec2 half_size = g.edge_box.zw * 0.5;
        float d = rounded(p - g.edge_box.xy - half_size, half_size, g.pane_radii[0]);
        float mask = cover(d);
        vec2 local = (p - g.edge_box.xy) / max(g.edge_box.zw, vec2(0.0001));
        vec2 s0 = g.optics_a.xy;
        vec2 s1 = g.optics_a.zw;
        vec2 dir = s1 - s0;
        float denom = max(dot(dir, dir), 0.0001);
        float frac = clamp(dot(local - s0, dir) / denom, 0.0, 1.0);
        vec2 suv = min(uv, g.tex_limit.xy);
        vec2 buv = min(uv, g.tex_limit.zw);
        vec4 sharp_c = texture(sharp_tex, suv);
        vec4 blur_c = texture(blur_tex, buv);
        vec4 mixed = mix(sharp_c, blur_c, frac);
        mixed.rgb = mix(mixed.rgb, g.tint.rgb * mixed.a, g.tint.a * frac);
        result = mixed * (mask * alpha);
        return;
    }

    vec2 half_size = g.edge_box.zw * 0.5;
    float d = rounded(p - g.edge_box.xy - half_size, half_size, g.pane_radii[0]);
    float mask = cover(d);
    float dist = length(p - g.optics_a.xy);
    float rad = g.optics_a.z;
    float feather = g.optics_a.w;
    float w = smoothstep(rad - feather, rad + feather, dist);
    if (g.optics_c.x > 0.5) w = 1.0 - w;
    vec4 old_c = texture(sharp_tex, min(uv, g.tex_limit.xy));
    vec4 new_c = texture(blur_tex, min(uv, g.tex_limit.zw));
    vec4 blended = mix(new_c, old_c, w);
    result = blended * (mask * alpha);
}
