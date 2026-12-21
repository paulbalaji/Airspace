#version 330
layout(location=0) in vec2 centre;
layout(location=1) in vec4 colour;
uniform mat4 projection;
out vec4 tint;
const vec2 corners[6] = vec2[6](
    vec2(1,0), vec2(0.5,-0.8660254), vec2(-0.5,-0.8660254),
    vec2(-1,0), vec2(-0.5,0.8660254), vec2(0.5,0.8660254)
);
const int indices[12] = int[12](0,1,2, 0,2,3, 0,3,4, 0,4,5);
// Vertices 0..11 fill the aircraft hexagon. Each subsequent group of
// six vertices spans one segment of a destination or avoidance ring.
vec2 offset(int id) {
    if (id < 12) return 2.2 * corners[indices[id]];
    int v = id - 12;
    int corner = v % 6;
    int edge = v / 6 + int(corner == 1 || corner == 2 || corner == 4);
    float radius = (corner == 2 || corner == 4 || corner == 5) ? 4.0 : 5.0;
    // Expand the second ring as its opacity falls.
    if (v >= 84) radius += 6.0 * (1.0 - colour.a);
    float angle = -6.28318530718 * float(edge % 14) / 14.0;
    return radius * vec2(cos(angle), sin(angle));
}
void main() {
    gl_Position = projection * vec4(centre + offset(gl_VertexID), 0, 1);
    tint = colour;
}
