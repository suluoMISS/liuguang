// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
layout(std430, set = 0, binding = 0) readonly buffer Instances { uvec4 instance_words[]; };
layout(std430, set = 0, binding = 1) readonly buffer Transforms { uvec4 transform_words[]; };
layout(std430, set = 0, binding = 2) readonly buffer Clips { uvec4 clip_words[]; };
layout(std430, set = 0, binding = 3) readonly buffer Gradients { uvec4 gradient_words[]; };
layout(std430, set = 0, binding = 4) readonly buffer Motions { uvec4 motion_words[]; };
layout(set = 0, binding = 5) uniform sampler2DArray arrays[64];

layout(push_constant) uniform Frame {
    vec2 view;
    vec2 origin;
    float scale;
    float now;
    uint transform_base;
    uint clip_base;
    uint gradient_base;
    uint motion_base;
};

const uint none = 0xffffu;
const uint kind_box = 0u;
const uint kind_shadow = 1u;
const uint kind_mask = 2u;
const uint flag_gradient = 1u;
const uint flag_colored = 2u;

struct Instance {
    vec4 rect;
    vec4 radii;
    uint fill;
    uint edge_color;
    float edge_width;
    float soft;
    vec4 source;
    uint layer;
    uint kind;
    uint flags;
    uint transform;
    uint clip;
    float opacity;
    vec2 tone;
    uint texture_index;
};

Instance instance(uint index) {
    uvec4 a = instance_words[index * 4u];
    uvec4 b = instance_words[index * 4u + 1u];
    uvec4 c = instance_words[index * 4u + 2u];
    uvec4 d = instance_words[index * 4u + 3u];
    Instance o;
    o.rect = uintBitsToFloat(a);
    o.radii = vec4(unpackHalf2x16(b.x), unpackHalf2x16(b.y));
    o.fill = b.z;
    o.edge_color = b.w;
    vec2 edge = unpackHalf2x16(c.x);
    o.edge_width = edge.x;
    o.soft = edge.y;
    o.source = vec4(unpackUnorm2x16(c.y), unpackUnorm2x16(c.z));
    o.layer = c.w & 0xffffu;
    o.kind = (c.w >> 16) & 0xffu;
    o.flags = c.w >> 24;
    o.transform = d.x & 0xffffu;
    o.clip = d.x >> 16;
    o.opacity = unpackHalf2x16(d.y).x;
    o.tone = vec2((d.y >> 16) & 0xffu, d.y >> 24) / 128.0;
    o.texture_index = d.z & 0xffu;
    return o;
}

uvec2 clipRecord(uint clip) {
    return clip_words[(clip_base + clip) * 2u + 1u].xy;
}
