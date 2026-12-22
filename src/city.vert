#version 330
layout(location = 0) in vec4 vertexPosition;
uniform mat4 mvp;
out vec3 mapPosition;
flat out int material;

// Indices match the packed materials emitted by scripts/london.py.
void main() {
    mapPosition = vertexPosition.xyz / 100.0;
    material = int(vertexPosition.w);
    gl_Position = mvp * vec4(mapPosition, 1.0);
}
