// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
#extension GL_GOOGLE_include_directive : require
#include "zui.glsl"

layout(location = 0) out vec2 local;
layout(location = 1) flat out uint index;
layout(location = 2) flat out float alpha;
layout(location = 3) out vec2 clip_point[4];
layout(location = 7) flat out vec2 swing;

const vec2 corners[6] = vec2[](
    vec2(0.0, 0.0), vec2(1.0, 0.0), vec2(0.0, 1.0),
    vec2(0.0, 1.0), vec2(1.0, 0.0), vec2(1.0, 1.0)
);

float bezier(vec4 c, float x) {
    float lower = 0.0;
    float upper = 1.0;
    float t = clamp(x, 0.0, 1.0);
    for (int pass = 0; pass < 12; pass++) {
        float i = 1.0 - t;
        float sx = 3.0 * i * i * t * c.x + 3.0 * i * t * t * c.z + t * t * t;
        float slope = 3.0 * i * i * c.x + 6.0 * i * t * (c.z - c.x) + 3.0 * t * t * (1.0 - c.z);
        if (abs(sx - x) <= 0.000001) break;
        if (sx < x) lower = t; else upper = t;
        float next = abs(slope) > 0.000001 ? t - (sx - x) / slope : lower;
        t = next > lower && next < upper ? next : (lower + upper) * 0.5;
    }
    float i = 1.0 - t;
    return 3.0 * i * i * t * c.y + 3.0 * i * t * t * c.w + t * t * t;
}

float spring(vec4 p, float seconds, float gap, float velocity) {
    float omega = sqrt(p.x / p.z);
    float decay = p.y / (2.0 * p.z);
    float disc = omega * omega - decay * decay;
    if (abs(disc) <= 0.000001 * omega * omega) {
        return exp(-omega * seconds) * (gap + (velocity + omega * gap) * seconds);
    }
    if (disc > 0.0) {
        float freq = sqrt(disc);
        float b = (velocity + decay * gap) / freq;
        float turn = freq * seconds;
        return exp(-decay * seconds) * (gap * cos(turn) + b * sin(turn));
    }
    float spread = sqrt(-disc);
    float slow = -decay + spread;
    float fast = -decay - spread;
    float a = (velocity - fast * gap) / (slow - fast);
    return a * exp(slow * seconds) + (gap - a) * exp(fast * seconds);
}

float curve(uint kind, vec4 p, float span, float elapsed, float from, float to, float velocity) {
    if (from == to && velocity == 0.0) return to;
    if (elapsed < 0.0) return from;
    if (kind == 1u) return to + spring(p, elapsed / 1000.0, from - to, velocity);
    if (elapsed >= max(span, 0.0)) return to;
    if (kind == 2u) return p.x > 0.0 ? to + (from - to) * exp(-elapsed / p.x) : to;
    return from + (to - from) * bezier(p, clamp(elapsed / span, 0.0, 1.0));
}

mat3 affine(vec2 column0, vec2 column1, vec2 move) {
    return mat3(vec3(column0, 0.0), vec3(column1, 0.0), vec3(move, 1.0));
}

mat3 world(uint transform, out float shade, out vec2 hue) {
    mat3 m = mat3(1.0);
    shade = 1.0;
    hue = vec2(1.0);
    uint t = transform;
    for (int depth = 0; depth < 8 && t != none; depth++) {
        uvec4 a = transform_words[(transform_base + t) * 2u];
        uvec4 b = transform_words[(transform_base + t) * 2u + 1u];
        vec2 move = vec2(0.0);
        vec2 grow = vec2(1.0);
        uint motion = b.z >> 16;
        for (int k = 0; k < 4 && motion != none; k++) {
            uint at = (motion_base + motion) * 4u;
            uvec4 m0 = motion_words[at];
            uvec4 m2 = motion_words[at + 2u];
            vec4 params = uintBitsToFloat(motion_words[at + 3u]);
            vec2 from = uintBitsToFloat(m0.xy);
            vec2 speed = uintBitsToFloat(m0.zw);
            vec2 to = uintBitsToFloat(motion_words[at + 1u].xy);
            float elapsed = (now - uintBitsToFloat(m2.x)) * 1000.0;
            float span = uintBitsToFloat(m2.y);
            uint loops = m2.w & 0xffffu;
            if (loops != 1u && span > 0.0 && elapsed > 0.0) {
                float cycle = floor(elapsed / span);
                bool looping = loops == 0u || cycle < float(loops);
                float turn = looping ? cycle : float(loops) - 1.0;
                elapsed = looping ? elapsed - cycle * span : span;
                if ((m2.w >> 16) != 0u && mod(turn, 2.0) == 1.0) {
                    vec2 swap = from;
                    from = to;
                    to = swap;
                }
                if (turn > 0.0) speed = vec2(0.0);
            }
            uint kind = (m2.z >> 8) & 0xffu;
            vec2 value = vec2(
                curve(kind, params, span, elapsed, from.x, to.x, speed.x),
                curve(kind, params, span, elapsed, from.y, to.y, speed.y)
            );
            uint property = m2.z & 0xffu;
            if (property == 0u) move = value;
            if (property == 1u) grow = value;
            if (property == 2u) shade *= value.x;
            if (property == 3u) hue *= value;
            motion = m2.z >> 16;
        }
        vec4 linear = uintBitsToFloat(a);
        mat3 placed = affine(linear.xy, linear.zw, uintBitsToFloat(b.xy));
        mat3 local = affine(vec2(1.0, 0.0), vec2(0.0, 1.0), move) * placed;
        m = local * affine(vec2(grow.x, 0.0), vec2(0.0, grow.y), vec2(0.0)) * m;
        t = b.z & 0xffffu;
    }
    return m;
}

void main() {
    index = uint(gl_InstanceIndex);
    Instance o = instance(index);
    float shade;
    mat3 m = world(o.transform, shade, swing);
    float reach = scale * min(length(m[0].xy), length(m[1].xy));
    float pad = 1.0 / max(reach, 0.0001) + (o.kind == kind_shadow ? o.soft * 1.5 : 0.0);
    vec2 at = o.rect.xy - pad + corners[gl_VertexIndex] * (o.rect.zw + 2.0 * pad);
    local = at - o.rect.xy;
    vec3 point = m * vec3(at, 1.0);
    gl_Position = vec4((point.xy * scale - origin) / view * 2.0 - 1.0, 0.0, 1.0);
    alpha = o.opacity * shade;
    uint clip = o.clip;
    for (int k = 0; k < 4; k++) {
        clip_point[k] = vec2(0.0);
        if (clip == none) continue;
        uvec2 record = clipRecord(clip);
        uint owner = record.y & 0xffffu;
        float unused;
        vec2 unhued;
        mat3 frame = owner == o.transform ? m : world(owner, unused, unhued);
        clip_point[k] = (inverse(frame) * point).xy;
        clip = record.y >> 16;
    }
}
