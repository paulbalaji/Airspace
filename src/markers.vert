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
void main() {
    gl_Position = projection * vec4(centre + 2.2 * corners[indices[gl_VertexID]], 0, 1);
    tint = colour;
}
