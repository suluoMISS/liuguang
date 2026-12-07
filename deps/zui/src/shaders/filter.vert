// Copyright (c) 2026 Bintis@Xiryn
// SPDX-License-Identifier: MIT
#version 450
layout(push_constant) uniform Filter {
    vec4 destination;
};
layout(location = 0) out vec2 uv;
void main() {
    vec2 p = vec2(float(gl_VertexIndex & 1), float(gl_VertexIndex >> 1));
    uv = p;
    gl_Position = vec4(destination.xy + p * destination.zw, 0.0, 1.0);
}
