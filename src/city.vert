#version 330
layout(location = 0) in vec4 vertexPosition;
uniform mat4 mvp;
out vec3 mapPosition;
out vec4 tint;

const vec3 palette[15] = vec3[15](
    vec3(20, 83, 106),
    vec3(32, 73, 65),
    vec3(55, 68, 88),
    vec3(105, 137, 156),
    vec3(129, 155, 179),
    vec3(68, 89, 112),
    vec3(82, 100, 122),
    vec3(61, 82, 107),
    vec3(44, 64, 87),
    vec3(38, 57, 77),
    vec3(135, 127, 120),
    vec3(81, 96, 115),
    vec3(102, 115, 133),
    vec3(23, 60, 54),
    vec3(96, 144, 173)
);

void main() {
    mapPosition = vertexPosition.xyz / 100.0;
    tint = vec4(palette[int(vertexPosition.w)] / 255.0, 1.0);
    gl_Position = mvp * vec4(mapPosition, 1.0);
}
