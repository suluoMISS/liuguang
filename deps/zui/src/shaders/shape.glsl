// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
float rounded(vec2 p, vec2 half_size, vec4 radii) {
    vec2 side = p.x > 0.0 ? radii.yz : radii.xw;
    float r = min(p.y > 0.0 ? side.y : side.x, min(half_size.x, half_size.y));
    vec2 q = abs(p) - half_size + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float cover(float d) {
    return clamp(0.5 - d / max(fwidth(d), 0.0001), 0.0, 1.0);
}
