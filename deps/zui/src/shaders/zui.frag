// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
#extension GL_GOOGLE_include_directive : require
#include "zui.glsl"
#include "shape.glsl"

layout(location = 0) in vec2 local;
layout(location = 1) flat in uint index;
layout(location = 2) flat in float alpha;
layout(location = 3) in vec2 clip_point[4];
layout(location = 7) flat in vec2 swing;
layout(location = 0) out vec4 result;

float erf(float x) {
    float t = 1.0 / (1.0 + 0.3275911 * abs(x));
    float poly = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t
        + 0.254829592) * t;
    return sign(x) * (1.0 - poly * exp(-x * x));
}

vec4 premultiply(vec4 c) {
    return vec4(c.rgb * c.a, c.a);
}

#define PICK(i) case i: return texture(arrays[i], at);

vec4 fetch(uint texture_index, vec3 at) {
    switch (int(texture_index)) {
        PICK(0) PICK(1) PICK(2) PICK(3) PICK(4) PICK(5) PICK(6) PICK(7)
        PICK(8) PICK(9) PICK(10) PICK(11) PICK(12) PICK(13) PICK(14) PICK(15)
        PICK(16) PICK(17) PICK(18) PICK(19) PICK(20) PICK(21) PICK(22) PICK(23)
        PICK(24) PICK(25) PICK(26) PICK(27) PICK(28) PICK(29) PICK(30) PICK(31)
        PICK(32) PICK(33) PICK(34) PICK(35) PICK(36) PICK(37) PICK(38) PICK(39)
        PICK(40) PICK(41) PICK(42) PICK(43) PICK(44) PICK(45) PICK(46) PICK(47)
        PICK(48) PICK(49) PICK(50) PICK(51) PICK(52) PICK(53) PICK(54) PICK(55)
        PICK(56) PICK(57) PICK(58) PICK(59) PICK(60) PICK(61) PICK(62) PICK(63)
    }
    return vec4(0.0);
}

vec4 stopColor(uint g, uint i) {
    return unpackUnorm4x8(gradient_words[g + 2u + i / 4u][i % 4u]);
}

float stopPosition(uint g, uint i) {
    return uintBitsToFloat(gradient_words[g + 4u + i / 4u][i % 4u]);
}

vec4 paint(Instance o, vec2 size) {
    if ((o.flags & flag_gradient) == 0u) return premultiply(unpackUnorm4x8(o.fill));
    uint g = (gradient_base + o.fill) * 6u;
    uvec4 head = gradient_words[g];
    vec4 params = uintBitsToFloat(gradient_words[g + 1u]);
    float t;
    if (head.x == 0u) {
        float reach = abs(size.x * params.x) + abs(size.y * params.y);
        t = dot(local - size * 0.5, params.xy) / max(reach, 0.000001) + 0.5;
    } else {
        t = length((local / size - params.xy) / max(abs(params.zw), vec2(0.000001)));
    }
    vec4 color = stopColor(g, 0u);
    for (uint i = 1u; i < head.y; i++) {
        float before = stopPosition(g, i - 1u);
        float after = stopPosition(g, i);
        if (t <= before) break;
        float part = clamp((t - before) / max(after - before, 0.000001), 0.0, 1.0);
        color = mix(stopColor(g, i - 1u), stopColor(g, i), part);
    }
    return premultiply(color);
}

void main() {
    Instance o = instance(index);
    vec2 size = o.rect.zw;
    vec2 center = local - size * 0.5;
    float d = rounded(center, size * 0.5, o.radii);
    vec4 color;
    if (o.kind == kind_box) {
        float outer = cover(d);
        float inner = o.edge_width > 0.0 ? cover(d + o.edge_width) : outer;
        vec4 edge = premultiply(unpackUnorm4x8(o.edge_color));
        color = paint(o, size) * inner + edge * (outer - inner);
    } else if (o.kind == kind_shadow) {
        float sigma = max(o.soft * 0.5, 0.0001);
        float spread = 0.5 - 0.5 * erf(d / (sigma * 1.4142136));
        color = premultiply(unpackUnorm4x8(o.fill)) * spread;
    } else {
        vec2 uv = mix(o.source.xy, o.source.zw, clamp(local / size, 0.0, 1.0));
        vec4 texel = fetch(o.texture_index, vec3(uv, float(o.layer)));
        if (o.kind == kind_mask) {
            vec2 inside = step(vec2(0.0), local) * step(local, size);
            bool colored = (o.flags & flag_colored) != 0u;
            vec4 tint = colored ? texel * unpackUnorm4x8(o.fill).a : paint(o, size) * texel.r;
            color = tint * inside.x * inside.y;
        } else {
            color = texel * cover(d);
        }
    }
    uint clip = o.clip;
    for (int k = 0; k < 4 && clip != none; k++) {
        vec4 rect = uintBitsToFloat(clip_words[(clip_base + clip) * 2u]);
        uvec2 record = clipRecord(clip);
        float radius = uintBitsToFloat(record.x);
        vec2 half_size = rect.zw * 0.5;
        color *= cover(rounded(clip_point[k] - rect.xy - half_size, half_size, vec4(radius)));
        clip = record.y >> 16;
    }
    float light = dot(color.rgb, vec3(0.2126, 0.7152, 0.0722));
    vec2 tone = o.tone * swing;
    color.rgb = clamp(mix(vec3(light), color.rgb, tone.x) * tone.y, vec3(0.0), vec3(color.a));
    result = color * alpha;
}
